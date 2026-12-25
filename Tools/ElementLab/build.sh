#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build -c release
app="$PWD/.build/ShotSnap Lab.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 .build/release/ElementLab "$app/Contents/MacOS/ElementLab"
cp Info.plist "$app/Contents/Info.plist"
if [[ ! -e "$app/Contents/Resources/AppIcon.icns" || ../../assets/app-icon.svg -nt "$app/Contents/Resources/AppIcon.icns" ]]; then
    swift ../../scripts/generate_icon.swift "$PWD/.build/AppIcon.iconset"
    iconutil -c icns "$PWD/.build/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
fi
codesign --force --sign - "$app"
printf '%s\n' "$app"
