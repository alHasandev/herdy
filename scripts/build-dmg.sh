#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

HERDY_SIGN_IDENTITY="${HERDY_SIGN_IDENTITY:--}"
SKIP_BUILD=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        -h|--help)
            cat << 'EOF'
Create a distributable macOS .dmg for Herdy

USAGE:
  ./scripts/build-dmg.sh [OPTIONS]

OPTIONS:
  --skip-build   Package existing dist/Herdy.app without rebuilding
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    HERDY_SIGN_IDENTITY="$HERDY_SIGN_IDENTITY" \
    "$ROOT_DIR/scripts/bundle-app.sh"
fi

APP_DIR="$ROOT_DIR/dist/Herdy.app"
if [[ ! -d "$APP_DIR" ]]; then
    echo "ERROR: $APP_DIR not found. Run ./scripts/bundle-app.sh first." >&2
    exit 1
fi

RELEASE_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP_DIR/Contents/Info.plist")"
BUILD_NUMBER="$(plutil -extract CFBundleVersion raw "$APP_DIR/Contents/Info.plist")"
SOURCE_COMMIT="$(plutil -extract HerdySourceCommit raw "$APP_DIR/Contents/Info.plist" 2>/dev/null || true)"
ARCH="$(uname -m)"
DMG_NAME="Herdy-${RELEASE_VERSION}.dmg"
DMG_PATH="$ROOT_DIR/dist/$DMG_NAME"
MANIFEST_PATH="$ROOT_DIR/dist/herdy-release.json"
STAGE_DIR="$ROOT_DIR/dist/dmg-stage"

rm -rf "$STAGE_DIR" "$DMG_PATH" "${DMG_PATH}.sha256" "$MANIFEST_PATH"
mkdir -p "$STAGE_DIR"

cp -R "$APP_DIR" "$STAGE_DIR/Herdy.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/INSTALL.txt" << 'EOF'
Herdy — Zero-Config Local Web Dev for PHP, Node/Bun, Python, Rust & Static
===========================================================================

1. Drag Herdy.app into the Applications folder.
2. Open Herdy from Applications.
   - If macOS shows an "unidentified developer" warning (ad-hoc signed build),
     right-click Herdy.app -> Open, or run in Terminal:
       xattr -dr com.apple.quarantine /Applications/Herdy.app
3. On first launch, Herdy Setup Assistant will check Caddy & PHP:
   - Missing dependencies (like Caddy) can be installed in 1 click via Homebrew.
   - Already installed tools (like PHP) are automatically skipped.
4. Optional — link the `herdy` CLI globally:
     sudo ln -sf "/Applications/Herdy.app/Contents/Resources/herdy" /usr/local/bin/herdy
EOF

echo "Creating compressed DMG at $DMG_PATH..."
hdiutil create \
    -volname "Herdy" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [[ "$HERDY_SIGN_IDENTITY" != "-" ]]; then
    echo "Signing DMG with identity: $HERDY_SIGN_IDENTITY"
    codesign --force --sign "$HERDY_SIGN_IDENTITY" --timestamp "$DMG_PATH"
fi

echo "Verifying DMG..."
hdiutil verify "$DMG_PATH"

(
    cd "$ROOT_DIR/dist"
    shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256"
)

DMG_SHA256="$(awk '{print $1}' "${DMG_PATH}.sha256")"
cat > "$MANIFEST_PATH" << EOF
{
  "version": "${RELEASE_VERSION}",
  "build": ${BUILD_NUMBER},
  "commit": "${SOURCE_COMMIT}",
  "arch": "${ARCH}",
  "asset": "${DMG_NAME}",
  "sha256": "${DMG_SHA256}"
}
EOF

rm -rf "$STAGE_DIR"

echo ""
echo "DMG ready: $DMG_PATH"
ls -lh "$DMG_PATH"
cat "${DMG_PATH}.sha256"
cat "$MANIFEST_PATH"
