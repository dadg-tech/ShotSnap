#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="ShotSnap"
BUNDLE_ID="local.shotsnap.app"
BUILD_DIR=".build/release"
APP_BUNDLE="${APP_NAME}.app"
CONTENTS="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RESOURCES_DIR="${CONTENTS}/Resources"

RAW_VERSION="${SHOTSNAP_VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo "1.0.0")}"
APP_VERSION="${RAW_VERSION#v}"
BUILD_NUMBER="${SHOTSNAP_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo "1")}"

swift build -c release --disable-sandbox

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BUILD_DIR}/${APP_NAME}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

# Generate native Retina AppIcon.icns with zero external dependencies.
TMP_ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/generate_icon.swift "${TMP_ICONSET}"
iconutil -c icns "${TMP_ICONSET}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "$(dirname "${TMP_ICONSET}")"

cat > "${CONTENTS}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>local.shotsnap.app.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>shotsnap</string>
            </array>
        </dict>
    </array>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>ShotSnap captures the selected region or window to style and paste it into your chat.</string>
</dict>
</plist>
EOF

# Prefer a real Apple Development identity so macOS TCC permissions survive rebuilds.
SIGN_ID="${SHOTSNAP_CODESIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^[[:space:]]*[0-9]*) \([0-9A-F]\{40\}\) "Apple Development:.*/\1/p' | head -n 1 || true)}"
if [ -z "${SIGN_ID}" ]; then
    SIGN_ID="-"
    echo "Signing ad-hoc (no Apple Development identity found; TCC grants may reset on rebuild)"
else
    echo "Signing with Apple Development identity ${SIGN_ID} (TCC grants persist across rebuilds)"
fi
codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"

echo "Built ${APP_BUNDLE}"
du -sh "${APP_BUNDLE}"
