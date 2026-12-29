#!/usr/bin/env bash
set -euo pipefail

app_lifecycle() {
    osascript -l JavaScript - "$1" "$2" "${3:-}" <<'JXA'
ObjC.import('AppKit');

function run(argv) {
    const [action, path, previousPIDs] = argv;
    const target = ObjC.unwrap($.NSURL.fileURLWithPath(path).URLByResolvingSymlinksInPath.path);

    function runningHerdy() {
        const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('dev.herdy.app');
        const matches = [];
        for (let index = 0; index < apps.count; index++) {
            const app = apps.objectAtIndex(index);
            if (app.isTerminated) {
                continue;
            }
            const location = ObjC.unwrap(app.bundleURL.URLByResolvingSymlinksInPath.path);
            if (location !== target) {
                throw new Error('Quit the Herdy instance at ' + location + ' before continuing.');
            }
            matches.push(app);
        }
        return matches;
    }

    if (action === 'wait-for-quit') {
        const attempts = 240;
        for (let attempt = 0; attempt < attempts; attempt++) {
            const running = runningHerdy();
            const pids = running.map(app => app.processIdentifier).join(',');
            if (pids && pids !== previousPIDs) {
                throw new Error('The running Herdy process changed during the update.');
            }
            if (running.length === 0) {
                return pids;
            }
            $.NSThread.sleepForTimeInterval(0.25);
        }
        throw new Error('Herdy did not quit in time.');
    }

    for (let attempt = 0; attempt < 60; attempt++) {
        const apps = runningHerdy();
        if (apps.length === 1 && apps[0].isFinishedLaunching) {
            const app = apps[0];
            const executable = ObjC.unwrap(app.executableURL.URLByResolvingSymlinksInPath.path);
            const pid = String(app.processIdentifier);
            if (executable === target + '/Contents/MacOS/HerdyApp' && !previousPIDs.split(',').includes(pid)) {
                return pid;
            }
        }
        $.NSThread.sleepForTimeInterval(0.25);
    }
    throw new Error('A new Herdy process did not finish launching from the updated bundle.');
}
JXA
}

LOCK_DIR=""

main() {
    if [[ $# -ne 5 ]]; then
        echo "Usage: $0 <target_app> <staged_app> <requester_pid> <staging_dir> <lock_dir>" >&2
        exit 2
    fi

    local TARGET_APP="$1"
    local STAGED_APP="$2"
    local REQUESTER_PID="$3"
    local STAGING_DIR="$4"
    LOCK_DIR="$5"

    # Keep the app's stdout pipe reserved for the ready handshake.
    exec 3>&1 1>&2

    trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if [[ ! -d "$TARGET_APP" || -L "$TARGET_APP" || "${TARGET_APP##*/}" != "Herdy.app" ]]; then
        echo "ERROR: Invalid target bundle path: $TARGET_APP" >&2
        exit 1
    fi
    if [[ ! -d "$STAGED_APP" || -L "$STAGED_APP" || "${STAGED_APP##*/}" != "Herdy.app" ]]; then
        echo "ERROR: Invalid staged bundle path: $STAGED_APP" >&2
        exit 1
    fi
    if [[ ! "$REQUESTER_PID" =~ ^[1-9][0-9]*$ ]]; then
        echo "ERROR: Invalid requester PID: $REQUESTER_PID" >&2
        exit 1
    fi
    if [[ ! -d "$STAGING_DIR" || -L "$STAGING_DIR" ]]; then
        echo "ERROR: Invalid staging directory: $STAGING_DIR" >&2
        exit 1
    fi

    echo "Signaling Herdy (PID $REQUESTER_PID) to quit for update..."
    (trap '' PIPE; printf 'ready\n' >&3) || true
    exec 3>&-

    app_lifecycle wait-for-quit "$TARGET_APP" "$REQUESTER_PID" >/dev/null
    for _ in $(seq 1 40); do
        if ! kill -0 "$REQUESTER_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done

    local BACKUP_DIR="$STAGING_DIR/backup"
    local BACKUP_APP="$BACKUP_DIR/Herdy.app"
    mkdir -p "$BACKUP_DIR"

    echo "Replacing $TARGET_APP with staged update..."
    if ! mv "$TARGET_APP" "$BACKUP_APP"; then
        echo "ERROR: Could not move existing Herdy.app to backup." >&2
        open "$TARGET_APP" || true
        exit 1
    fi

    local RUNNING_PID=""
    if mv "$STAGED_APP" "$TARGET_APP" && open -n "$TARGET_APP" && RUNNING_PID="$(app_lifecycle launch "$TARGET_APP" "$REQUESTER_PID")"; then
        local VERSION BUILD COMMIT
        VERSION="$(plutil -extract CFBundleShortVersionString raw "$TARGET_APP/Contents/Info.plist" 2>/dev/null || echo "unknown")"
        BUILD="$(plutil -extract CFBundleVersion raw "$TARGET_APP/Contents/Info.plist" 2>/dev/null || echo "?")"
        COMMIT="$(plutil -extract HerdySourceCommit raw "$TARGET_APP/Contents/Info.plist" 2>/dev/null || echo "")"
        echo "Herdy $VERSION (build $BUILD) is running${COMMIT:+ commit $COMMIT} (PID $RUNNING_PID)."
        echo "Sites marked Auto-start in Herdy start automatically. Use Start Services for manual startup."
        rm -rf "$STAGING_DIR"
        exit 0
    fi

    echo "ERROR: Could not start the updated bundle. Restoring previous bundle from $BACKUP_APP." >&2
    if [[ -d "$TARGET_APP" ]]; then
        osascript -e 'tell application id "dev.herdy.app" to quit' >/dev/null 2>&1 || true
        sleep 1
        mv "$TARGET_APP" "$STAGING_DIR/failed-Herdy.app" || true
    fi
    mv "$BACKUP_APP" "$TARGET_APP"
    open "$TARGET_APP" || true
    exit 1
}

main "$@"
