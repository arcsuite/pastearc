#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PasteArc"
OUT_DIR="${ROOT_DIR}/dist/MacAppStore"
APP_BUNDLE="${OUT_DIR}/${APP_NAME}.app"

echo "Building ${APP_NAME} Mac App Store Sandboxed Edition (arm64 release, App Sandbox)..."
cd "${ROOT_DIR}"
swift build -c release --disable-sandbox --arch arm64 --disable-index-store \
    --scratch-path /tmp/pastearc-appstore-build \
    --cache-path /tmp/pastearc-spm-cache \
    --config-path /tmp/pastearc-spm-config \
    --security-path /tmp/pastearc-spm-security

BIN_PATH="$(swift build -c release --disable-sandbox --arch arm64 --disable-index-store \
    --scratch-path /tmp/pastearc-appstore-build \
    --cache-path /tmp/pastearc-spm-cache \
    --config-path /tmp/pastearc-spm-config \
    --security-path /tmp/pastearc-spm-security --show-bin-path)/${APP_NAME}"

echo "Assembling Mac App Store Sandboxed bundle at ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ROOT_DIR}/Config/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

if [ -d "${ROOT_DIR}/Resources/AppIcon.icon" ] && xcrun --find actool >/dev/null 2>&1; then
    echo "Compiling native Liquid Glass AppIcon.icon via actool..."
    xcrun actool "${ROOT_DIR}/Resources/AppIcon.icon" \
        --compile "${APP_BUNDLE}/Contents/Resources" \
        --app-icon AppIcon \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --output-partial-info-plist /tmp/pastearc-actool-mas-partial.plist >/dev/null 2>&1 || true
elif [ -d "${ROOT_DIR}/Resources/AppIcon.icon" ] && [ -f "${ROOT_DIR}/Scripts/generate_icon.swift" ]; then
    echo "Rendering AppIcon.icns from Resources/AppIcon.icon via generate_icon.swift..."
    swift "${ROOT_DIR}/Scripts/generate_icon.swift" \
        "${ROOT_DIR}/Resources/AppIcon.icon" \
        "${ROOT_DIR}/Resources/AppIcon.icns" \
        "/tmp/pastearc-appicon-1024.png"
fi
if [ ! -f "${APP_BUNDLE}/Contents/Resources/Assets.car" ] && [ -f "${ROOT_DIR}/Resources/Assets.car" ]; then
    if [ ! -f "${ROOT_DIR}/Resources/AppIcon.icon/icon.json" ] || [ "${ROOT_DIR}/Resources/Assets.car" -nt "${ROOT_DIR}/Resources/AppIcon.icon/icon.json" ]; then
        cp "${ROOT_DIR}/Resources/Assets.car" "${APP_BUNDLE}/Contents/Resources/Assets.car"
    else
        echo "Skipping stale Resources/Assets.car (older than AppIcon.icon/icon.json) so AppIcon.icns takes precedence."
    fi
fi
if [ ! -f "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" ] && [ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [ -d "${ROOT_DIR}/Resources/Fonts" ]; then
    mkdir -p "${APP_BUNDLE}/Contents/Resources/Fonts"
    cp -R "${ROOT_DIR}/Resources/Fonts/." "${APP_BUNDLE}/Contents/Resources/Fonts/"
fi
if [ -f "${ROOT_DIR}/Resources/Localizable.xcstrings" ] && [ -f "${ROOT_DIR}/Scripts/compile_l10n.py" ]; then
    python3 "${ROOT_DIR}/Scripts/compile_l10n.py" \
        "${ROOT_DIR}/Resources/Localizable.xcstrings" \
        "${APP_BUNDLE}/Contents/Resources"
fi

xattr -cr "${APP_BUNDLE}" 2>/dev/null || true

echo "Signing Mac App Store Edition with App Sandbox entitlements (zero network client)..."
SIGN_IDENTITY="${PASTEARC_MAS_SIGN_IDENTITY:-}"
if [ -z "${SIGN_IDENTITY}" ]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if echo "${IDENTITIES}" | grep -q "3rd Party Mac Developer Application:"; then
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | awk -F'"' '/3rd Party Mac Developer Application:/ {print $2; exit}')"
    elif echo "${IDENTITIES}" | grep -q "Apple Distribution:"; then
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | awk -F'"' '/Apple Distribution:/ {print $2; exit}')"
    elif echo "${IDENTITIES}" | grep -q "Apple Development:"; then
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | awk -F'"' '/Apple Development:/ {print $2; exit}')"
    else
        SIGN_IDENTITY="-"
    fi
fi

echo "Using signing identity: ${SIGN_IDENTITY}"
codesign --force --deep --options runtime \
    --entitlements "${ROOT_DIR}/Config/PasteArc.entitlements" \
    --sign "${SIGN_IDENTITY}" \
    "${APP_BUNDLE}"

codesign --verify --deep --strict "${APP_BUNDLE}"
codesign -d --entitlements - "${APP_BUNDLE}" 2>/dev/null | grep -q "com.apple.security.app-sandbox"
echo "Verified signed Mac App Store Sandboxed bundle: ${APP_BUNDLE}"
