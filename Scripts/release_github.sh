#!/usr/bin/env bash
set -euo pipefail

# Builds, ad-hoc signs, packages PasteArc into a distributable arm64 DMG,
# generates SHA256SUMS.txt, and prints the exact Homebrew Cask stanza for arcsuite/homebrew-tap.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${ROOT_DIR}/Config/Info.plist")"
DMG_NAME="PasteArc-v${VERSION}-arm64.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
SHA_FILE="${DIST_DIR}/SHA256SUMS.txt"

echo "==> Building PasteArc v${VERSION} (arm64 release)..."
bash "${ROOT_DIR}/Scripts/bundle_app.sh"

if [[ -d "$(dirname "${ROOT_DIR}")/PasteArc.app" ]]; then
  APP_BUNDLE="$(dirname "${ROOT_DIR}")/PasteArc.app"
elif [[ -d "${ROOT_DIR}/PasteArc.app" ]]; then
  APP_BUNDLE="${ROOT_DIR}/PasteArc.app"
else
  APP_BUNDLE="/Applications/PasteArc.app"
fi

mkdir -p "${DIST_DIR}"
rm -f "${DMG_PATH}" "${SHA_FILE}"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGE_DIR}"' EXIT

cp -R "${APP_BUNDLE}" "${STAGE_DIR}/PasteArc.app"
ln -s /Applications "${STAGE_DIR}/Applications"

echo "==> Creating ${DMG_NAME}..."
hdiutil create \
  -volname "PasteArc ${VERSION}" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}" >/dev/null

(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${SHA_FILE}")
SHA256="$(awk '{print $1}' "${SHA_FILE}")"

echo ""
echo "✅ Release artifacts ready in ${DIST_DIR}:"
echo "   - ${DMG_PATH}"
echo "   - ${SHA_FILE}"
echo "   - SHA-256: ${SHA256}"
echo ""
echo "Update Distribution/homebrew-tap/Casks/pastearc.rb with:"
echo "   version \"${VERSION}\""
echo "   sha256 \"${SHA256}\""
