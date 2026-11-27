#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$DIST_DIR/Herdy.app"
ORIGIN="$(git -C "$ROOT_DIR" remote get-url origin)"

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
git clone --depth 1 --single-branch -- "$ORIGIN" "$SOURCE_DIR"
echo "Building Herdy from commit $(git -C "$SOURCE_DIR" rev-parse --short HEAD)..."
"$SOURCE_DIR/scripts/bundle-app.sh"
NEW_APP="$SOURCE_DIR/dist/Herdy.app"
codesign --verify --deep --strict "$NEW_APP"
if [[ "$(plutil -extract CFBundleIdentifier raw "$NEW_APP/Contents/Info.plist")" != "dev.herdy.app" ]]; then
    echo "ERROR: The build did not produce a dev.herdy.app bundle." >&2
    exit 1
fi

app_lifecycle() {
    osascript -l JavaScript - "$1" "$APP_PATH" <<'JXA'
ObjC.import('AppKit');

function run(argv) {
    const [action, path] = argv;
    const target = ObjC.unwrap($.NSURL.fileURLWithPath(path).URLByResolvingSymlinksInPath.path);

    function runningHerdy() {
        const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('dev.herdy.app');
        const matches = [];
        for (let index = 0; index < apps.count; index++) {
            const app = apps.objectAtIndex(index);
            const location = ObjC.unwrap(app.bundleURL.URLByResolvingSymlinksInPath.path);
            if (location !== target) {
                throw new Error('Quit the Herdy instance at ' + location + ' before continuing.');
            }
            if (!app.isTerminated) {
                matches.push(app);
            }
        }
        return matches;
    }

    if (action === 'quit') {
        for (const app of runningHerdy()) {
            if (!app.terminate) {
                throw new Error('macOS declined the quit request for Herdy.');
            }
        }
    }

    for (let attempt = 0; attempt < 60; attempt++) {
        const apps = runningHerdy();
        if (action === 'quit' ? apps.length === 0 : apps.some(app => app.isFinishedLaunching)) {
            return;
        }
        $.NSThread.sleepForTimeInterval(0.25);
    }
    throw new Error(action === 'quit' ? 'Herdy did not quit in time.' : 'Herdy did not finish launching.');
}
JXA
}

BACKUP_DIR="$(mktemp -d "$DIST_DIR/herdy-backup.XXXXXX")"
BACKUP_APP="$BACKUP_DIR/Herdy.app"

echo "Stopping Herdy and its services..."
if ! app_lifecycle quit; then
    rmdir "$BACKUP_DIR"
    exit 1
fi

if ! mv "$APP_PATH" "$BACKUP_APP"; then
    rmdir "$BACKUP_DIR"
    open "$APP_PATH"
    exit 1
fi

if mv "$NEW_APP" "$APP_PATH" && open "$APP_PATH" && app_lifecycle launch; then
    echo "Herdy updated. Previous bundle: $BACKUP_APP"
    echo "Use Start Services in Herdy to bring your local sites back online."
    exit 0
fi

echo "ERROR: Could not start the update. Restoring the previous bundle from $BACKUP_APP." >&2
if [[ -d "$APP_PATH" ]]; then
    app_lifecycle quit
    mv "$APP_PATH" "$WORK_DIR/failed-Herdy.app"
fi
mv "$BACKUP_APP" "$APP_PATH"
rmdir "$BACKUP_DIR"
open "$APP_PATH"
exit 1
