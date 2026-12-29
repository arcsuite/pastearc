#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PasteArc"
PARENT_APPS_DIR="$(cd "${ROOT_DIR}/.." && pwd)"
DEPLOY_BUNDLE="${PARENT_APPS_DIR}/${APP_NAME}.app"
STALE_DIST_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"

echo "Building ${APP_NAME} Direct Edition (arm64 release, -DDIRECT_DISTRIBUTION)..."
cd "${ROOT_DIR}"
source "${ROOT_DIR}/Scripts/resolve_sdk.sh"
swift build -c release --disable-sandbox --arch arm64 --disable-index-store \
    --scratch-path /tmp/pastearc-release-build \
    -Xswiftc -DDIRECT_DISTRIBUTION \
    --cache-path /tmp/pastearc-spm-cache \
    --config-path /tmp/pastearc-spm-config \
    --security-path /tmp/pastearc-spm-security

BIN_PATH="$(swift build -c release --disable-sandbox --arch arm64 --disable-index-store \
    --scratch-path /tmp/pastearc-release-build \
    -Xswiftc -DDIRECT_DISTRIBUTION \
    --cache-path /tmp/pastearc-spm-cache \
    --config-path /tmp/pastearc-spm-config \
    --security-path /tmp/pastearc-spm-security --show-bin-path)/${APP_NAME}"

# Remove any stale duplicate bundle in dist/ so LaunchServices never resolves the wrong copy
rm -rf "${STALE_DIST_BUNDLE}"

BIN_DIR="$(dirname "${BIN_PATH}")"

echo "Assembling ${DEPLOY_BUNDLE}..."
rm -rf "${DEPLOY_BUNDLE}"
mkdir -p "${DEPLOY_BUNDLE}/Contents/MacOS"
mkdir -p "${DEPLOY_BUNDLE}/Contents/Resources"
mkdir -p "${DEPLOY_BUNDLE}/Contents/Frameworks"

cp "${BIN_PATH}" "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
chmod +x "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
if command -v strip >/dev/null 2>&1; then
    strip -x "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
fi

# Embed Sparkle.framework (MIT) & wire @executable_path/../Frameworks rpath
SPARKLE_FW="${ROOT_DIR}/Vendor/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ -d "${SPARKLE_FW}" ]; then
    cp -R "${SPARKLE_FW}" "${DEPLOY_BUNDLE}/Contents/Frameworks/Sparkle.framework"
    if command -v install_name_tool >/dev/null 2>&1; then
        if ! otool -l "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}" | grep -q "@executable_path/../Frameworks"; then
            install_name_tool -add_rpath "@executable_path/../Frameworks" "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
        fi
    fi
fi

# Copy SwiftPM resource bundles (e.g., HighlightSwift_HighlightSwift.bundle) into Resources
for RES_BUNDLE in "${BIN_DIR}"/*.bundle; do
    if [ -d "${RES_BUNDLE}" ]; then
        cp -R "${RES_BUNDLE}" "${DEPLOY_BUNDLE}/Contents/Resources/"
    fi
done
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || true)"
if [ -n "${SDK_VER}" ] && command -v vtool >/dev/null 2>&1; then
    vtool -set-build-version macos 14.0 "${SDK_VER}" -replace \
        -output "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}" \
        "${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
fi
cp "${ROOT_DIR}/Config/Info.plist" "${DEPLOY_BUNDLE}/Contents/Info.plist"
ICON_PKG=""
if [ -d "${ROOT_DIR}/Resources/AppIcon.icon" ]; then
    ICON_PKG="${ROOT_DIR}/Resources/AppIcon.icon"
elif [ -d "${ROOT_DIR}/Resources/PasteArc.icon" ]; then
    ICON_PKG="${ROOT_DIR}/Resources/PasteArc.icon"
fi

ACTOOL_BIN="$(xcrun --find actool 2>/dev/null || true)"
if [ -z "${ACTOOL_BIN}" ]; then
    for XCODE_APP in /Applications/Xcode*.app "$HOME"/Applications/Xcode*.app "/Applications/Icon Composer.app" "$HOME/Applications/Icon Composer.app"; do
        if [ -x "${XCODE_APP}/Contents/Developer/usr/bin/actool" ]; then
            ACTOOL_BIN="${XCODE_APP}/Contents/Developer/usr/bin/actool"
            export DEVELOPER_DIR="${XCODE_APP}/Contents/Developer"
            break
        elif [ -x "${XCODE_APP}/Contents/Executables/actool" ]; then
            ACTOOL_BIN="${XCODE_APP}/Contents/Executables/actool"
            break
        fi
    done
fi

if [ -n "${ICON_PKG}" ] && [ -n "${ACTOOL_BIN}" ] && [ -x "${ACTOOL_BIN}" ]; then
    echo "Compiling native Liquid Glass icon (${ICON_PKG}) via ${ACTOOL_BIN}..."
    STAGED_ICON_DIR="$(mktemp -d /tmp/pastearc-bundle-icon.XXXXXX)"
    cp -R "${ICON_PKG}" "${STAGED_ICON_DIR}/AppIcon.icon"
    "${ACTOOL_BIN}" "${STAGED_ICON_DIR}/AppIcon.icon" \
        --compile "${DEPLOY_BUNDLE}/Contents/Resources" \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --output-partial-info-plist /tmp/pastearc-actool-partial.plist >/dev/null 2>&1 || true
    if [ -f "${DEPLOY_BUNDLE}/Contents/Resources/Assets.car" ]; then
        cp "${DEPLOY_BUNDLE}/Contents/Resources/Assets.car" "${ROOT_DIR}/Resources/Assets.car"
    fi
    if [ -f "${DEPLOY_BUNDLE}/Contents/Resources/AppIcon.icns" ]; then
        cp "${DEPLOY_BUNDLE}/Contents/Resources/AppIcon.icns" "${ROOT_DIR}/Resources/AppIcon.icns"
    fi
    rm -rf "${STAGED_ICON_DIR}"
elif [ -f "${ROOT_DIR}/Resources/Assets.car" ] && { [ -z "${ICON_PKG}" ] || [ ! -f "${ICON_PKG}/icon.json" ] || [ "${ROOT_DIR}/Resources/Assets.car" -nt "${ICON_PKG}/icon.json" ]; }; then
    echo "Using precompiled Liquid Glass Resources/Assets.car + AppIcon.icns..."
    cp "${ROOT_DIR}/Resources/Assets.car" "${DEPLOY_BUNDLE}/Contents/Resources/Assets.car"
    if [ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]; then
        cp "${ROOT_DIR}/Resources/AppIcon.icns" "${DEPLOY_BUNDLE}/Contents/Resources/AppIcon.icns"
    fi
elif [ -n "${ICON_PKG}" ] && [ -f "${ROOT_DIR}/Scripts/generate_icon.swift" ]; then
    echo "Rendering AppIcon.icns from ${ICON_PKG} via generate_icon.swift..."
    swift "${ROOT_DIR}/Scripts/generate_icon.swift" \
        "${ICON_PKG}" \
        "${ROOT_DIR}/Resources/AppIcon.icns" \
        "/tmp/pastearc-appicon-1024.png"
fi
if [ ! -f "${DEPLOY_BUNDLE}/Contents/Resources/Assets.car" ] && [ -f "${ROOT_DIR}/Resources/Assets.car" ]; then
    if [ -z "${ICON_PKG}" ] || [ ! -f "${ICON_PKG}/icon.json" ] || [ "${ROOT_DIR}/Resources/Assets.car" -nt "${ICON_PKG}/icon.json" ]; then
        cp "${ROOT_DIR}/Resources/Assets.car" "${DEPLOY_BUNDLE}/Contents/Resources/Assets.car"
    else
        echo "Skipping stale Resources/Assets.car (older than ${ICON_PKG}/icon.json) so AppIcon.icns takes precedence."
    fi
fi
if [ ! -f "${DEPLOY_BUNDLE}/Contents/Resources/AppIcon.icns" ] && [ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${DEPLOY_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [ -d "${ROOT_DIR}/Resources/Fonts" ]; then
    mkdir -p "${DEPLOY_BUNDLE}/Contents/Resources/Fonts"
    cp -R "${ROOT_DIR}/Resources/Fonts/." "${DEPLOY_BUNDLE}/Contents/Resources/Fonts/"
fi
if [ -f "${ROOT_DIR}/Resources/Localizable.xcstrings" ] && [ -f "${ROOT_DIR}/Scripts/compile_l10n.py" ]; then
    python3 "${ROOT_DIR}/Scripts/compile_l10n.py" \
        "${ROOT_DIR}/Resources/Localizable.xcstrings" \
        "${DEPLOY_BUNDLE}/Contents/Resources"
fi

xattr -cr "${DEPLOY_BUNDLE}" 2>/dev/null || true

echo "Signing Direct Edition bundle with Hardened Runtime..."
SIGN_IDENTITY="${PASTEARC_SIGN_IDENTITY:-}"
if [ -z "${SIGN_IDENTITY}" ]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if echo "${IDENTITIES}" | grep -q "Developer ID Application:"; then
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | awk -F'"' '/Developer ID Application:/ {print $2; exit}')"
    elif echo "${IDENTITIES}" | grep -q "PasteArc Local Signing"; then
        SIGN_IDENTITY="PasteArc Local Signing"
    elif echo "${IDENTITIES}" | grep -q "Apple Development:"; then
        SIGN_IDENTITY="$(echo "${IDENTITIES}" | awk -F'"' '/Apple Development:/ {print $2; exit}')"
    else
        SIGN_IDENTITY="-"
        echo "Note: Using ad-hoc signing ('-'). Run 'bash Scripts/setup_local_signing.sh' once to create a stable local signing cert so macOS Accessibility survives rebuilds."
    fi
fi

echo "Using signing identity: ${SIGN_IDENTITY}"
if [ -d "${DEPLOY_BUNDLE}/Contents/Frameworks/Sparkle.framework" ]; then
    codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" \
        "${DEPLOY_BUNDLE}/Contents/Frameworks/Sparkle.framework"
fi
codesign --force --deep --options runtime \
    --entitlements "${ROOT_DIR}/Config/PasteArc-Direct.entitlements" \
    --sign "${SIGN_IDENTITY}" \
    "${DEPLOY_BUNDLE}"

codesign --verify --deep --strict "${DEPLOY_BUNDLE}"
echo "Verified signed Direct Edition bundle: ${DEPLOY_BUNDLE}"

SYSTEM_APP_BUNDLE="/Applications/${APP_NAME}.app"
if [ -d "${SYSTEM_APP_BUNDLE}" ] && [ -w "/Applications" ]; then
    echo "Syncing signed bundle to ${SYSTEM_APP_BUNDLE}..."
    rm -rf "${SYSTEM_APP_BUNDLE}"
    ditto "${DEPLOY_BUNDLE}" "${SYSTEM_APP_BUNDLE}"
    codesign --verify --deep --strict "${SYSTEM_APP_BUNDLE}"
    echo "Verified synced bundle: ${SYSTEM_APP_BUNDLE}"
fi
