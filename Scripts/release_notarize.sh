#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PasteArc"
PARENT_APPS_DIR="$(cd "${ROOT_DIR}/.." && pwd)"
DEPLOY_BUNDLE="${PARENT_APPS_DIR}/${APP_NAME}.app"
RELEASE_DIR="${ROOT_DIR}/dist"

cd "${ROOT_DIR}"

echo "================================================================"
echo "PasteArc Direct Distribution Release & Notarization Pipeline"
echo "================================================================"

echo "[1/6] Running Pre-Release Quality Gate..."
bash "${ROOT_DIR}/Scripts/verify_all.sh"

echo "[2/6] Assembling & Signing ${APP_NAME}.app..."
bash "${ROOT_DIR}/Scripts/bundle_app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1.0.0')"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1')"
BASE_NAME="${APP_NAME}-${VERSION}-build${BUILD_NUM}-arm64"
ARCHIVE_PATH="${RELEASE_DIR}/${BASE_NAME}.zip"
CHECKSUM_PATH="${ARCHIVE_PATH}.sha256"
DMG_PATH="${RELEASE_DIR}/${BASE_NAME}.dmg"
DMG_CHECKSUM_PATH="${DMG_PATH}.sha256"
DSYM_BUNDLE="/tmp/${BASE_NAME}.dSYM"
DSYM_ZIP="${RELEASE_DIR}/${BASE_NAME}.dSYM.zip"
DSYM_CHECKSUM="${DSYM_ZIP}.sha256"

mkdir -p "${RELEASE_DIR}"

echo "[3/6] Archiving Debug Symbols (dSYM) for Crash Symbolication..."
rm -rf "${DSYM_BUNDLE}" "${DSYM_ZIP}" "${DSYM_CHECKSUM}"
if command -v dsymutil >/dev/null 2>&1; then
    UNSTRIPPED_BIN="/tmp/pastearc-release-build/arm64-apple-macosx/release/${APP_NAME}"
    DSYM_SOURCE="${DEPLOY_BUNDLE}/Contents/MacOS/${APP_NAME}"
    if [ -f "${UNSTRIPPED_BIN}" ]; then
        DSYM_SOURCE="${UNSTRIPPED_BIN}"
    fi
    dsymutil "${DSYM_SOURCE}" -o "${DSYM_BUNDLE}" 2>/dev/null || true
    if [ -d "${DSYM_BUNDLE}" ]; then
        ditto -c -k --sequesterRsrc --keepParent "${DSYM_BUNDLE}" "${DSYM_ZIP}"
        shasum -a 256 "${DSYM_ZIP}" > "${DSYM_CHECKSUM}"
        rm -rf "${DSYM_BUNDLE}"
        echo "  dSYM Archive: ${DSYM_ZIP}"
    else
        echo "  Note: Binary built without DWARF debug info; dSYM archive skipped."
    fi
fi

echo "[4/6] Packaging Release ZIP & DMG (${BASE_NAME})..."
rm -f "${ARCHIVE_PATH}" "${CHECKSUM_PATH}" "${DMG_PATH}" "${DMG_CHECKSUM_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${DEPLOY_BUNDLE}" "${ARCHIVE_PATH}"
shasum -a 256 "${ARCHIVE_PATH}" > "${CHECKSUM_PATH}"
echo "  ZIP Archive:  ${ARCHIVE_PATH}"
echo "  ZIP SHA-256:  $(cat "${CHECKSUM_PATH}")"

DMG_CREATED=0
DMG_STAGE="$(mktemp -d /tmp/pastearc-dmg-stage.XXXXXX)"
cp -R "${DEPLOY_BUNDLE}" "${DMG_STAGE}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGE}/Applications"
if hdiutil create -volname "${APP_NAME} ${VERSION}" \
    -srcfolder "${DMG_STAGE}" \
    -ov -format UDZO \
    "${DMG_PATH}" >/dev/null 2>&1; then
    shasum -a 256 "${DMG_PATH}" > "${DMG_CHECKSUM_PATH}"
    echo "  DMG Installer: ${DMG_PATH}"
    echo "  DMG SHA-256:   $(cat "${DMG_CHECKSUM_PATH}")"
    DMG_CREATED=1
else
    rm -f "${DMG_PATH}" "${DMG_CHECKSUM_PATH}"
    echo "  Note: DMG creation skipped (virtual disk device unavailable in current environment; runs natively in Terminal & macOS CI)."
fi
rm -rf "${DMG_STAGE}"

SIGN_INFO="$(codesign -dvv "${DEPLOY_BUNDLE}" 2>&1 || true)"
if echo "${SIGN_INFO}" | grep -q "Authority=Developer ID Application:" && [ -n "${NOTARY_PROFILE:-}" ]; then
    NOTARY_TARGET="${ARCHIVE_PATH}"
    if [ "${DMG_CREATED}" -eq 1 ]; then
        NOTARY_TARGET="${DMG_PATH}"
    fi
    echo "[5/6] Submitting to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
    xcrun notarytool submit "${NOTARY_TARGET}" --keychain-profile "${NOTARY_PROFILE}" --wait
    echo "  Stapling notarization ticket..."
    xcrun stapler staple "${DEPLOY_BUNDLE}"
    if [ "${DMG_CREATED}" -eq 1 ]; then
        xcrun stapler staple "${DMG_PATH}"
        shasum -a 256 "${DMG_PATH}" > "${DMG_CHECKSUM_PATH}"
    fi
    rm -f "${ARCHIVE_PATH}" "${CHECKSUM_PATH}"
    ditto -c -k --sequesterRsrc --keepParent "${DEPLOY_BUNDLE}" "${ARCHIVE_PATH}"
    shasum -a 256 "${ARCHIVE_PATH}" > "${CHECKSUM_PATH}"

    echo "[6/6] Verifying Gatekeeper Assessment..."
    spctl --assess --type execute --verbose "${DEPLOY_BUNDLE}"
    if [ "${DMG_CREATED}" -eq 1 ]; then
        spctl --assess --type open --context context:primary-signature --verbose "${DMG_PATH}"
    fi
    echo "Release is signed, notarized, stapled, and Gatekeeper-verified."
else
    echo "[5/6] Skipping Apple Notarization (requires Developer ID Application cert + NOTARY_PROFILE env var)."
    echo "      To enable notarization once enrolled in Apple Developer Program:"
    echo "        1. xcrun notarytool store-credentials \"PasteArcNotary\" --apple-id <id> --team-id <team> --password <app-specific-pw>"
    echo "        2. NOTARY_PROFILE=\"PasteArcNotary\" bash Scripts/release_notarize.sh"
    echo "[6/7] Verifying Local Code Signature Integrity..."
    codesign --verify --deep --strict "${DEPLOY_BUNDLE}"
fi

echo "[7/7] Checking Sparkle 2 Appcast & EdDSA Configuration..."
FEED_URL="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '')"
ED_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '')"
if [ -n "${FEED_URL}" ] && [ -n "${ED_KEY}" ]; then
    echo "  Sparkle Feed URL: ${FEED_URL}"
    if [[ "${FEED_URL}" != https://* ]]; then
        echo "  WARNING: SUFeedURL must use https:// for Sparkle 2 automatic updates."
    fi
    GENERATE_APPCAST_BIN="${SPARKLE_BIN_DIR:-}/generate_appcast"
    if [ ! -x "${GENERATE_APPCAST_BIN}" ]; then
        GENERATE_APPCAST_BIN="$(command -v generate_appcast 2>/dev/null || true)"
    fi
    if [ -n "${GENERATE_APPCAST_BIN}" ] && [ -x "${GENERATE_APPCAST_BIN}" ]; then
        echo "  Generating EdDSA-signed appcast.xml in ${RELEASE_DIR}..."
        "${GENERATE_APPCAST_BIN}" "${RELEASE_DIR}"
        echo "  Appcast ready: ${RELEASE_DIR}/appcast.xml"
    else
        echo "  Note: 'generate_appcast' not found in PATH or SPARKLE_BIN_DIR."
        echo "        Download Sparkle 2 CLI tools and run: SPARKLE_BIN_DIR=/path/to/Sparkle/bin bash Scripts/release_notarize.sh"
    fi
else
    echo "  Note: Sparkle SUFeedURL / SUPublicEDKey not set in Config/Info.plist yet (local/offline build)."
    echo "        Before publishing auto-updates: run 'generate_keys', set SUFeedURL (https://...) & SUPublicEDKey in Config/Info.plist."
fi

echo "================================================================"
echo "Release Artifacts Ready in: ${RELEASE_DIR}"
echo "================================================================"
