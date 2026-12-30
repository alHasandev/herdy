#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

HERDY_SIGN_IDENTITY="${HERDY_SIGN_IDENTITY:--}"
HERDY_PROVISIONING_PROFILE="${HERDY_PROVISIONING_PROFILE:-}"
ENTITLEMENTS="$ROOT_DIR/scripts/HerdyApp.entitlements"
if [[ -n "$HERDY_PROVISIONING_PROFILE" ]]; then
    if [[ "$HERDY_SIGN_IDENTITY" == "-" ]]; then
        echo "A Developer ID signing identity is required with HERDY_PROVISIONING_PROFILE." >&2
        exit 1
    fi
    PROFILE_WORK_DIR="$(mktemp -d)"
    trap 'rm -rf "$PROFILE_WORK_DIR"' EXIT
    security cms -D -i "$HERDY_PROVISIONING_PROFILE" -o "$PROFILE_WORK_DIR/profile.plist"
    APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$PROFILE_WORK_DIR/profile.plist")"
    if [[ ! "$APP_ID" =~ ^[A-Z0-9]{10}\.dev\.herdy\.app$ ]]; then
        echo "Use a provisioning profile for the explicit app identifier dev.herdy.app." >&2
        exit 1
    fi
    PROFILE_TEAM="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$PROFILE_WORK_DIR/profile.plist")"
    if [[ ! "$PROFILE_TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "Invalid provisioning profile team." >&2
        exit 1
    fi
    cp "$ENTITLEMENTS" "$PROFILE_WORK_DIR/HerdyApp.entitlements"
    ENTITLEMENTS="$PROFILE_WORK_DIR/HerdyApp.entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $APP_ID" "$ENTITLEMENTS"
fi
BUILD_INFO="$("$ROOT_DIR/scripts/build-info.sh" "$ROOT_DIR")"
IFS=$'\t' read -r RELEASE_VERSION BUILD_NUMBER SOURCE_COMMIT <<< "$BUILD_INFO"

derive_release_repo() {
    if [[ -n "${HERDY_RELEASE_REPO:-}" ]]; then
        echo "$HERDY_RELEASE_REPO"
        return 0
    fi
    local remote_url=""
    remote_url="$(git -C "$ROOT_DIR" remote get-url origin 2>/dev/null || true)"
    case "$remote_url" in
        https://github.com/*)
            remote_url="${remote_url#https://github.com/}"
            ;;
        http://github.com/*)
            remote_url="${remote_url#http://github.com/}"
            ;;
        ssh://git@github.com/*)
            remote_url="${remote_url#ssh://git@github.com/}"
            ;;
        git@github.com:*)
            remote_url="${remote_url#git@github.com:}"
            ;;
        *)
            remote_url=""
            ;;
    esac
    remote_url="${remote_url%.git}"
    remote_url="${remote_url%/}"
    if [[ "$remote_url" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        echo "$remote_url"
    else
        echo "alHasandev/herdy"
    fi
}

RELEASE_REPO="$(derive_release_repo)"

set --
if [[ "${HERDY_NO_SANDBOX:-0}" == "1" ]]; then
    set -- --disable-sandbox
fi

APP_DIR="$ROOT_DIR/dist/Herdy.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

echo "Building release binaries (HerdyApp + herdy)..."
swift build -c release "$@"

BIN_DIR="$(swift build -c release "$@" --show-bin-path)"
cp "$BIN_DIR/HerdyApp" "$APP_DIR/Contents/MacOS/HerdyApp"
cp -R "$BIN_DIR/Herdy_HerdyApp.bundle" "$APP_DIR/Contents/Resources/"
cp -R "$BIN_DIR/A2UISwiftCore_BasicCatalog.bundle" "$APP_DIR/Contents/Resources/"
cp -R "$BIN_DIR/swift-json-schema_JSONSchema.bundle" "$APP_DIR/Contents/Resources/"
cp "$BIN_DIR/herdy" "$APP_DIR/Contents/Resources/herdy"
cp "$ROOT_DIR/Sources/HerdyApp/Resources/Branding/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/.build/checkouts/libwebp-Xcode/libwebp/COPYING" "$APP_DIR/Contents/Resources/libwebp-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/libwebp-Xcode/libwebp/PATENTS" "$APP_DIR/Contents/Resources/libwebp-PATENTS.txt"
cp "$ROOT_DIR/.build/checkouts/a2ui/LICENSE" "$APP_DIR/Contents/Resources/a2ui-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-sdk/LICENSE" "$APP_DIR/Contents/Resources/mcp-swift-sdk-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-json-schema/LICENSE" "$APP_DIR/Contents/Resources/swift-json-schema-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-collections/LICENSE.txt" "$APP_DIR/Contents/Resources/swift-collections-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-system/LICENSE.txt" "$APP_DIR/Contents/Resources/swift-system-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-log/LICENSE.txt" "$APP_DIR/Contents/Resources/swift-log-LICENSE.txt"
cp "$ROOT_DIR/.build/checkouts/swift-log/NOTICE.txt" "$APP_DIR/Contents/Resources/swift-log-NOTICE.txt"
cp "$ROOT_DIR/.build/checkouts/eventsource/LICENSE.md" "$APP_DIR/Contents/Resources/eventsource-LICENSE.md"
cp "$ROOT_DIR/.build/checkouts/SwiftTerm/LICENSE" "$APP_DIR/Contents/Resources/SwiftTerm-LICENSE.txt"
cp "$ROOT_DIR/scripts/apply-release-update.sh" "$APP_DIR/Contents/Resources/apply-release-update.sh"
chmod +x "$APP_DIR/Contents/MacOS/HerdyApp" "$APP_DIR/Contents/Resources/herdy" "$APP_DIR/Contents/Resources/apply-release-update.sh"

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Herdy</string>
    <key>CFBundleExecutable</key>
    <string>HerdyApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.herdy.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Herdy</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${RELEASE_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>HerdyReleaseRepository</key>
    <string>${RELEASE_REPO}</string>
    <key>HerdySourceCommit</key>
    <string>${SOURCE_COMMIT}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Herdy uses Terminal to run project scripts and CLI commands you choose.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

SIGN_ARGS=(--force --deep --sign "$HERDY_SIGN_IDENTITY")
if [[ "$HERDY_SIGN_IDENTITY" != "-" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp --entitlements "$ENTITLEMENTS")
    if [[ -n "$HERDY_PROVISIONING_PROFILE" ]]; then
        cp "$HERDY_PROVISIONING_PROFILE" "$APP_DIR/Contents/embedded.provisionprofile"
        plutil -insert HerdyUsesDataProtectionKeychain -bool true "$APP_DIR/Contents/Info.plist"
    fi
    echo "Code-signing bundle with identity: $HERDY_SIGN_IDENTITY"
else
    echo "Code-signing bundle (ad-hoc)..."
fi

# Ad-hoc releases on an enrolled publisher Mac use an independently signed
# approval for the exact app/helper pair. Never silently rotate the signing key.
HELPER_MARKER="$HOME/Library/Application Support/HerdyBuild/helper.json"
if [[ "$HERDY_SIGN_IDENTITY" == "-" && ( -f "$HELPER_MARKER" || "${HERDY_INIT_CREDENTIAL_HELPER:-0}" == 1 ) ]]; then
    if [[ -f "$HELPER_MARKER" ]]; then
        "$ROOT_DIR/scripts/credential-helper.sh" --sign "$APP_DIR"
    else
        "$ROOT_DIR/scripts/credential-helper.sh" --init "$APP_DIR"
    fi
else
    codesign "${SIGN_ARGS[@]}" "$APP_DIR"
fi
codesign --verify --verbose=2 "$APP_DIR"
if [[ -n "$HERDY_PROVISIONING_PROFILE" ]]; then
    codesign --verify -R="anchor apple generic and certificate leaf[subject.OU] = \"$PROFILE_TEAM\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$APP_DIR"
fi

echo "Bundled successfully at: $APP_DIR"
