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

# An earlier release tag can trail the version under development.
RAW_VERSION="${SHOTSNAP_VERSION:-$(git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null || echo "1.2.1")}"
APP_VERSION="${RAW_VERSION#v}"
BUILD_NUMBER="${SHOTSNAP_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo "1")}"

if ! [[ "${APP_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: invalid version '${APP_VERSION}' (expected MAJOR.MINOR.PATCH, e.g. 1.0.0)" >&2
    exit 1
fi
if ! [[ "${BUILD_NUMBER}" =~ ^[0-9]+$ ]]; then
    echo "error: invalid build number '${BUILD_NUMBER}' (expected digits only)" >&2
    exit 1
fi

# Some SwiftPM toolchains pass the deployment target as the linked SDK.
# Keep macOS 14 compatibility while adopting the controls of the installed SDK.
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
swift build -c release --disable-sandbox --sdk "$SDK_PATH" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION" \
    -Xswiftc -debug-prefix-map -Xswiftc "${PWD}=." \
    -Xswiftc -file-prefix-map -Xswiftc "${PWD}=."

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BUILD_DIR}/${APP_NAME}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
strip "${MACOS_DIR}/${APP_NAME}"

if strings "${MACOS_DIR}/${APP_NAME}" | grep -E '(/Users/|/home/)' >/dev/null; then
    echo "error: build paths leaked into ${MACOS_DIR}/${APP_NAME}" >&2
    strings "${MACOS_DIR}/${APP_NAME}" | grep -E '(/Users/|/home/)' | head -n 20 >&2
    exit 1
fi

# Generate native Retina AppIcon.icns with zero external dependencies.
TMP_ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/generate_icon.swift "${TMP_ICONSET}"
iconutil -c icns "${TMP_ICONSET}" -o "${RESOURCES_DIR}/AppIcon.icns"
rm -rf "$(dirname "${TMP_ICONSET}")"

cat > "${CONTENTS}/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>ShotSnap</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>local.shotsnap.app</string>
    <key>CFBundleName</key>
    <string>ShotSnap</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ru</string>
    </array>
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
    <string>0.0.0</string>
    <key>CFBundleVersion</key>
    <string>0</string>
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

plutil -replace CFBundleShortVersionString -string "${APP_VERSION}" "${CONTENTS}/Info.plist"
plutil -replace CFBundleVersion -string "${BUILD_NUMBER}" "${CONTENTS}/Info.plist"
plutil -lint "${CONTENTS}/Info.plist"

# Prefer a real Developer ID identity, then Apple Development, so TCC permissions survive rebuilds.
IS_DEVELOPER_ID=0
if [ -n "${SHOTSNAP_CODESIGN_ID:-}" ]; then
    SIGN_ID="${SHOTSNAP_CODESIGN_ID}"
    if [[ "${SHOTSNAP_CODESIGN_ID}" == *"Developer ID Application"* ]]; then
        IS_DEVELOPER_ID=1
    elif [ "${SIGN_ID}" != "-" ] && security find-identity -v -p codesigning 2>/dev/null | grep -qE -- "${SHOTSNAP_CODESIGN_ID}.*Developer ID Application:"; then
        IS_DEVELOPER_ID=1
    fi
else
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^[[:space:]]*[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application:.*/\1/p' | head -n 1 || true)"
    if [ -n "${SIGN_ID}" ]; then
        IS_DEVELOPER_ID=1
    else
        SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/^[[:space:]]*[0-9]*) \([0-9A-F]\{40\}\) "Apple Development:.*/\1/p' | head -n 1 || true)"
    fi
fi

if [ -z "${SIGN_ID}" ]; then
    SIGN_ID="-"
    echo "Signing ad-hoc (no Developer ID Application or Apple Development identity found; TCC grants may reset on rebuild)"
else
    echo "Signing with identity ${SIGN_ID}"
fi

if [ "${SIGN_ID}" = "-" ]; then
    codesign --force --deep --options runtime --sign "-" "${APP_BUNDLE}"
elif [ "${IS_DEVELOPER_ID}" = "1" ]; then
    codesign --force --deep --options runtime --timestamp --sign "${SIGN_ID}" "${APP_BUNDLE}"
else
    if ! codesign --force --deep --options runtime --timestamp --sign "${SIGN_ID}" "${APP_BUNDLE}"; then
        echo "warning: timestamped signing failed; retrying without --timestamp" >&2
        codesign --force --deep --options runtime --sign "${SIGN_ID}" "${APP_BUNDLE}"
    fi
fi

if LC_ALL=C grep -aE '(/Users/|/home/)' "${MACOS_DIR}/${APP_NAME}" >/dev/null; then
    echo "error: build paths leaked into signed ${MACOS_DIR}/${APP_NAME}" >&2
    LC_ALL=C grep -aE '(/Users/|/home/)' "${MACOS_DIR}/${APP_NAME}" | head -n 20 >&2 || true
    exit 1
fi

CODESIGN_INFO="$(codesign -dv --verbose=2 "${APP_BUNDLE}" 2>&1)"
if ! grep -q 'flags=.*runtime' <<< "${CODESIGN_INFO}"; then
    echo "error: codesign did not enable hardened runtime" >&2
    exit 1
fi

echo "Built ${APP_BUNDLE}"
du -sh "${APP_BUNDLE}"
