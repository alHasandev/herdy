#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$DIST_DIR/Herdy.app"
ORIGIN="$(git -C "$ROOT_DIR" remote get-url origin)"
EXPECTED_COMMIT=""
REQUESTER_PID=""

remote_commit() {
    git -C "$ROOT_DIR" ls-remote --exit-code origin HEAD | cut -f 1
}

remote_build_info() (
    CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/herdy-update-check.XXXXXX")"
    trap 'rm -rf "$CHECK_DIR"' EXIT
    git clone --quiet --single-branch --no-checkout --filter=blob:none -- "$ORIGIN" "$CHECK_DIR/source"
    COMMIT="$(git -C "$CHECK_DIR/source" rev-parse HEAD)"
    "$ROOT_DIR/scripts/build-info.sh" "$CHECK_DIR/source" "$COMMIT"
)

if [[ $# -ne 0 ]]; then
    case "$1" in
        --check)
            if [[ $# -eq 1 ]]; then
                remote_commit
                exit
            fi
            ;;
        --check-details)
            if [[ $# -eq 1 ]]; then
                remote_build_info
                exit
            fi
            ;;
        --install)
            if [[ $# -eq 2 && "$2" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
                EXPECTED_COMMIT="$2"
            fi
            ;;
        --install-from-app)
            if [[ $# -eq 3 && "$2" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && "$3" =~ ^[1-9][0-9]*$ ]]; then
                EXPECTED_COMMIT="$2"
                REQUESTER_PID="$3"
            fi
            ;;
    esac
    if [[ -z "$EXPECTED_COMMIT" ]]; then
        echo "Usage: $0 [--check | --check-details | --install <commit>]" >&2
        exit 2
    fi
fi

if [[ -n "$REQUESTER_PID" ]]; then
    # Keep the app's stdout pipe reserved for the restart request.
    exec 3>&1 1>&2
fi

if [[ ! -d "$APP_PATH" || -L "$APP_PATH" ]]; then
    echo "ERROR: Quick update requires an existing dist/Herdy.app bundle." >&2
    exit 1
fi

LOCK_DIR="$DIST_DIR/.quick-update.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "ERROR: Cannot acquire the update lock at $LOCK_DIR." >&2
    exit 1
fi
trap 'rmdir "$LOCK_DIR"' EXIT
WORK_DIR="$(mktemp -d "$DIST_DIR/.quick-update.XXXXXX")"
trap 'rm -rf "$WORK_DIR"; rmdir "$LOCK_DIR"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

SOURCE_DIR="$WORK_DIR/source"
git clone --single-branch -- "$ORIGIN" "$SOURCE_DIR" 3>&-
SOURCE_COMMIT="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
if [[ -n "$EXPECTED_COMMIT" && "$SOURCE_COMMIT" != "$EXPECTED_COMMIT" ]]; then
    echo "ERROR: The remote commit changed. Check for updates again." >&2
    exit 1
fi
BUILD_INFO="$("$ROOT_DIR/scripts/build-info.sh" "$SOURCE_DIR" "$SOURCE_COMMIT")"
IFS=$'\t' read -r RELEASE_VERSION BUILD_NUMBER _ <<< "$BUILD_INFO"
echo "Building Herdy $RELEASE_VERSION (build $BUILD_NUMBER) from commit $SOURCE_COMMIT..."
HERDY_VERSION="$RELEASE_VERSION" "$SOURCE_DIR/scripts/bundle-app.sh" 3>&-
NEW_APP="$SOURCE_DIR/dist/Herdy.app"
codesign --verify --deep --strict "$NEW_APP"
if [[ "$(plutil -extract CFBundleIdentifier raw "$NEW_APP/Contents/Info.plist")" != "dev.herdy.app" ]]; then
    echo "ERROR: The build did not produce a dev.herdy.app bundle." >&2
    exit 1
fi
BUILT_COMMIT="$(plutil -extract HerdySourceCommit raw "$NEW_APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ ( -n "$EXPECTED_COMMIT" || -n "$BUILT_COMMIT" ) && "$BUILT_COMMIT" != "$SOURCE_COMMIT" ]]; then
    echo "ERROR: The built bundle does not identify commit $SOURCE_COMMIT." >&2
    exit 1
fi
BUILT_RELEASE="$(plutil -extract CFBundleShortVersionString raw "$NEW_APP/Contents/Info.plist")"
BUILT_NUMBER="$(plutil -extract CFBundleVersion raw "$NEW_APP/Contents/Info.plist")"
if [[ "$BUILT_RELEASE" != "$RELEASE_VERSION" || "$BUILT_NUMBER" != "$BUILD_NUMBER" ]]; then
    echo "ERROR: The built bundle version does not match $RELEASE_VERSION (build $BUILD_NUMBER)." >&2
    exit 1
fi
LATEST_COMMIT="$(remote_commit 3>&-)"
if [[ "$LATEST_COMMIT" != "$SOURCE_COMMIT" ]]; then
    echo "ERROR: A newer source commit is available. Check for updates again." >&2
    exit 1
fi

app_lifecycle() {
    osascript -l JavaScript - "$1" "$APP_PATH" "${2:-}" <<'JXA'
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

    if (action === 'quit' || action === 'wait-for-quit') {
        const previous = runningHerdy();
        const pids = previous.map(app => app.processIdentifier).join(',');
        if (action === 'quit') {
            for (const app of previous) {
                if (!app.terminate) {
                    throw new Error('macOS declined the quit request for Herdy.');
                }
            }
        } else if (pids && pids !== previousPIDs) {
            throw new Error('The running Herdy process changed during the update.');
        }
        const attempts = action === 'wait-for-quit' ? 240 : 60;
        for (let attempt = 0; attempt < attempts; attempt++) {
            if (runningHerdy().length === 0) {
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

BACKUP_DIR="$(mktemp -d "$DIST_DIR/herdy-backup.XXXXXX")"
BACKUP_APP="$BACKUP_DIR/Herdy.app"

echo "Stopping Herdy and its services..."
if [[ -n "$REQUESTER_PID" ]]; then
    # If Herdy was manually quit while building, the pipe may already be closed.
    (trap '' PIPE; printf 'ready\n' >&3) || true
    exec 3>&-
    QUIT_ACTION=wait-for-quit
else
    QUIT_ACTION=quit
fi
if ! PREVIOUS_PIDS="$(app_lifecycle "$QUIT_ACTION" "$REQUESTER_PID")"; then
    rmdir "$BACKUP_DIR"
    exit 1
fi
PREVIOUS_PIDS="${REQUESTER_PID:-$PREVIOUS_PIDS}"

if ! mv "$APP_PATH" "$BACKUP_APP"; then
    rmdir "$BACKUP_DIR"
    open "$APP_PATH"
    exit 1
fi

if mv "$NEW_APP" "$APP_PATH" && open -n "$APP_PATH" && RUNNING_PID="$(app_lifecycle launch "$PREVIOUS_PIDS")"; then
    echo "Herdy $RELEASE_VERSION (build $BUILD_NUMBER) is running commit $SOURCE_COMMIT (PID $RUNNING_PID)."
    echo "Previous bundle: $BACKUP_APP"
    echo "Sites marked Auto-start in Herdy start automatically. Use Start Services for manual startup."
    exit 0
fi

echo "ERROR: Could not start the update. Restoring the previous bundle from $BACKUP_APP." >&2
if [[ -d "$APP_PATH" ]]; then
    app_lifecycle quit >/dev/null
    mv "$APP_PATH" "$WORK_DIR/failed-Herdy.app"
fi
mv "$BACKUP_APP" "$APP_PATH"
rmdir "$BACKUP_DIR"
open "$APP_PATH"
exit 1
