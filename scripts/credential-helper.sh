#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
protocol=Sources/HerdyApp/Assistant/HelperProtocol.swift
swiftc "$protocol" Tools/HelperSigner/main.swift -o "$tmp/approve"
case "$1" in
    --init|--sign)
        "$tmp/approve" "$1" "$tmp" "$(uname -m)" "$2"
        ;;
    --test)
        swiftc "$protocol" Sources/HerdyApp/Assistant/CredentialHelper.swift Tools/HelperProbe/main.swift -o "$tmp/probe"
        for build in 1 2; do
            contents="$tmp/$build/Herdy.app/Contents"
            mkdir -p "$contents/MacOS"
            cp "$tmp/probe" "$contents/MacOS/HerdyApp"
            cat > "$contents/Info.plist" <<EOF
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>HerdyApp</string>
<key>CFBundleIdentifier</key><string>dev.herdy.app</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
        done
        "$tmp/approve" --test "$tmp" "$(uname -m)" "$tmp/1/Herdy.app" "$tmp/2/Herdy.app"
        token=$(uuidgen)
        "$tmp/1/Herdy.app/Contents/MacOS/HerdyApp" create "$token"
        "$tmp/2/Herdy.app/Contents/MacOS/HerdyApp" remove "$token"
        plutil -replace CFBundleVersion -string 3 "$contents/Info.plist"
        codesign --force --sign - --options runtime "$tmp/2/Herdy.app"
        "$contents/MacOS/HerdyApp" deny "$token"
        echo "Unapproved caller denied"
        ;;
    *) exit 2 ;;
esac
