#!/usr/bin/env bash
set -euo pipefail

# PasteArc Production DMG Builder (Retina Drag-to-Applications Installer)
# Generates a crisp 1320x840 (@2x) background via native CoreGraphics, lays out
# PasteArc.app -> Applications in Finder, compresses to UDZO, and emits SHA-256.
#
# Usage:
#   bash Scripts/build_dmg.sh
#   SKIP_BUILD=1 bash Scripts/build_dmg.sh   # Reuse existing ../PasteArc.app

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PasteArc"
PARENT_APPS_DIR="$(cd "${ROOT_DIR}/.." && pwd)"
DEPLOY_BUNDLE="${PARENT_APPS_DIR}/${APP_NAME}.app"
DIST_DIR="${ROOT_DIR}/dist"
WEB_DL_DIR="${ROOT_DIR}/Website/downloads"

cd "${ROOT_DIR}"

if [ "${SKIP_BUILD:-0}" != "1" ] || [ ! -d "${DEPLOY_BUNDLE}" ]; then
    echo "[1/4] Building & signing ${APP_NAME}.app..."
    bash "${ROOT_DIR}/Scripts/bundle_app.sh"
else
    echo "[1/4] Reusing existing bundle: ${DEPLOY_BUNDLE}"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1.0.0')"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${DEPLOY_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1')"
VOL_NAME="${APP_NAME} ${VERSION}"
DMG_NAME="${APP_NAME}-${VERSION}-build${BUILD_NUM}-arm64.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
DMG_SHA="${DMG_PATH}.sha256"

mkdir -p "${DIST_DIR}" "${WEB_DL_DIR}"
WORK_DIR="$(mktemp -d /tmp/pastearc-dmg.XXXXXX)"
STAGE_DIR="${WORK_DIR}/stage"
RW_DMG="${WORK_DIR}/${APP_NAME}-rw.dmg"
BG_PNG="${WORK_DIR}/bg.png"
HDI_LOG="${WORK_DIR}/hdiutil.log"
DEV_NAME=""
MOUNT_POINT=""

cleanup() {
    if [ -n "${DEV_NAME:-}" ]; then
        hdiutil detach "${DEV_NAME}" -force >/dev/null 2>&1 || true
    elif [ -n "${MOUNT_POINT:-}" ] && [ -d "${MOUNT_POINT}" ]; then
        hdiutil detach "${MOUNT_POINT}" -force >/dev/null 2>&1 || true
    fi
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

echo "[2/4] Rendering Retina DMG installer background (1320x840)..."
swift - "${BG_PNG}" "${VERSION}" << 'EOF'
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
let outPath = args[1]
let version = args.count > 2 ? args[2] : "1.0.0"

let width = 1320
let height = 840
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

// Deep obsidian-slate Liquid Glass backdrop
let bgColors = [
    CGColor(red: 0.065, green: 0.075, blue: 0.105, alpha: 1.0),
    CGColor(red: 0.095, green: 0.112, blue: 0.155, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: CGFloat(height)),
        end: CGPoint(x: CGFloat(width), y: 0),
        options: []
    )
}

// Subtle top ambient glow
let glowColors = [
    CGColor(red: 0.28, green: 0.56, blue: 1.0, alpha: 0.14),
    CGColor(red: 0.28, green: 0.56, blue: 1.0, alpha: 0.0)
] as CFArray
if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: CGFloat(width) * 0.5, y: CGFloat(height) * 0.88),
        startRadius: 20,
        endCenter: CGPoint(x: CGFloat(width) * 0.5, y: CGFloat(height) * 0.88),
        endRadius: 540,
        options: []
    )
}

// Subtle dashed drop-target ring around Applications icon center (480*2=960, (420-200)*2=440)
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
ctx.setLineWidth(2.5)
ctx.setLineDash(phase: 0, lengths: [10, 8])
let targetRect = CGRect(x: 960 - 118, y: 440 - 118, width: 236, height: 236)
let targetPath = CGPath(roundedRect: targetRect, cornerWidth: 44, cornerHeight: 44, transform: nil)
ctx.addPath(targetPath)
ctx.strokePath()
ctx.restoreGState()

// Crisp directional arrow between PasteArc.app (x=360) and Applications (x=960) at y=440
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.42))
ctx.setLineWidth(4.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: CGPoint(x: 560, y: 440))
ctx.addLine(to: CGPoint(x: 760, y: 440))
ctx.move(to: CGPoint(x: 734, y: 464))
ctx.addLine(to: CGPoint(x: 760, y: 440))
ctx.addLine(to: CGPoint(x: 734, y: 416))
ctx.strokePath()
ctx.restoreGState()

// Typography via NSGraphicsContext
NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = nsCtx

let titleStyle = NSMutableParagraphStyle()
titleStyle.alignment = .center

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 44, weight: .semibold),
    .foregroundColor: NSColor.white.withAlphaComponent(0.94),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "Install PasteArc", attributes: titleAttrs)
    .draw(in: CGRect(x: 0, y: 690, width: width, height: 64))

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 24, weight: .regular),
    .foregroundColor: NSColor.white.withAlphaComponent(0.58),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "Drag PasteArc to Applications · Offline-first for Apple Silicon", attributes: subAttrs)
    .draw(in: CGRect(x: 0, y: 642, width: width, height: 38))

let footAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 20, weight: .medium),
    .foregroundColor: NSColor.white.withAlphaComponent(0.35),
    .paragraphStyle: titleStyle
]
NSAttributedString(string: "v\(version) · macOS 14+ · Zero Telemetry", attributes: footAttrs)
    .draw(in: CGRect(x: 0, y: 58, width: width, height: 32))

NSGraphicsContext.restoreGraphicsState()

guard let cgImage = ctx.makeImage() else {
    fputs("Failed to snapshot CGImage\n", stderr)
    exit(1)
}
let rep = NSBitmapImageRep(cgImage: cgImage)
rep.size = NSSize(width: 660, height: 420) // @2x Retina logical size
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: URL(fileURLWithPath: outPath))
EOF

echo "[3/4] Staging bundle & building compressed DMG..."
mkdir -p "${STAGE_DIR}/.background"
cp -R "${DEPLOY_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"
cp "${BG_PNG}" "${STAGE_DIR}/.background/bg.png"

rm -f "${DMG_PATH}" "${DMG_SHA}"

# Detach any leftover mounted volume with the same name from a prior run
if [ -d "/Volumes/${VOL_NAME}" ]; then
    hdiutil detach "/Volumes/${VOL_NAME}" -force >/dev/null 2>&1 || true
    sleep 1
fi

# Create temporary read-write HFS+ DMG to apply Finder window geometry
if hdiutil create \
    -volname "${VOL_NAME}" \
    -srcfolder "${STAGE_DIR}" \
    -fs HFS+ \
    -ov -format UDRW \
    "${RW_DMG}" >"${HDI_LOG}" 2>&1; then

    ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "${RW_DMG}" 2>>"${HDI_LOG}" || true)"
    DEV_NAME="$(printf '%s\n' "${ATTACH_OUT}" | awk '/^\/dev\/disk/ {print $1; exit}')"
    MOUNT_POINT="$(printf '%s\n' "${ATTACH_OUT}" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"

    if [ -n "${MOUNT_POINT}" ] && [ -d "${MOUNT_POINT}" ]; then
        mdutil -i off "${MOUNT_POINT}" >/dev/null 2>&1 || true

        # Apply Finder layout when GUI session is available (safe no-op if Finder automation is not granted)
        osascript >/dev/null 2>&1 << APPLESCRIPT || true
tell application "Finder"
    tell disk "${VOL_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {180, 140, 840, 560}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 124
        set background picture of viewOptions to file ".background:bg.png"
        set position of item "${APP_NAME}.app" of container window to {180, 205}
        set position of item "Applications" of container window to {480, 205}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
        sync
        sleep 1
        for _ in 1 2 3 4 5; do
            if hdiutil detach "${DEV_NAME:-${MOUNT_POINT}}" >/dev/null 2>&1; then
                DEV_NAME=""
                MOUNT_POINT=""
                break
            fi
            sleep 1
        done
        if [ -n "${DEV_NAME}" ] || [ -n "${MOUNT_POINT}" ]; then
            hdiutil detach "${DEV_NAME:-${MOUNT_POINT}}" -force >/dev/null 2>&1 || true
            DEV_NAME=""
            MOUNT_POINT=""
            sleep 1
        fi
    fi

    if ! hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${DMG_PATH}" >>"${HDI_LOG}" 2>&1; then
        echo "Error: hdiutil convert failed:"
        cat "${HDI_LOG}"
        exit 1
    fi
else
    echo "Error: hdiutil create failed:"
    cat "${HDI_LOG}"
    exit 1
fi

echo "[4/4] Signing (if Developer ID available) & computing SHA-256..."
DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep 'Developer ID Application:' | head -n1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
if [ -n "${DEV_ID}" ]; then
    codesign --force --sign "${DEV_ID}" --timestamp "${DMG_PATH}"
    echo "  Signed DMG with: ${DEV_ID}"
else
    echo "  Note: No Developer ID Application cert found; DMG left unsigned (ready for local test or later signing)."
fi

shasum -a 256 "${DMG_PATH}" > "${DMG_SHA}"
cp -f "${DMG_PATH}" "${WEB_DL_DIR}/${DMG_NAME}"
DMG_SIZE="$(du -sh "${DMG_PATH}" | awk '{print $1}')"

echo "================================================================"
echo "DMG Ready: ${DMG_PATH} (${DMG_SIZE})"
echo "Web Copy:  ${WEB_DL_DIR}/${DMG_NAME}"
echo "SHA-256:   $(cat "${DMG_SHA}")"
echo "================================================================"
