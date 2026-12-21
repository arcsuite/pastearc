#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PARENT_DIR="$(cd "$PROJECT_DIR/.." && pwd)"
APP_BUNDLE="${PASTEARC_APP_BUNDLE:-$PARENT_DIR/PasteArc.app}"
if [[ -d "$PROJECT_DIR/Resources/AppIcon.icon" ]]; then
  ICON_PKG="$PROJECT_DIR/Resources/AppIcon.icon"
elif [[ -d "$PROJECT_DIR/Resources/PasteArc.icon" ]]; then
  ICON_PKG="$PROJECT_DIR/Resources/PasteArc.icon"
else
  echo "ERROR: Neither Resources/AppIcon.icon nor Resources/PasteArc.icon found."
  exit 1
fi
LOG_FILE="$PROJECT_DIR/Scripts/compile_icon.log"
OUT_DIR="$(mktemp -d /tmp/pastearc-actool.XXXXXX)"

exec > >(tee "$LOG_FILE") 2>&1

echo "==> PasteArc macOS 26/27 Icon Compiler ($(date))"
echo "==> Icon package: $ICON_PKG"

# Auto-discover actool across /Applications/Xcode*.app, Spotlight, and xcode-select
ACTOOL=""
DEV_DIR=""

for APP in /Applications/Xcode*.app "$HOME"/Applications/Xcode*.app "/Applications/Icon Composer.app" "$HOME/Applications/Icon Composer.app"; do
  if [[ -x "$APP/Contents/Developer/usr/bin/actool" ]]; then
    ACTOOL="$APP/Contents/Developer/usr/bin/actool"
    DEV_DIR="$APP/Contents/Developer"
    break
  elif [[ -x "$APP/Contents/Executables/actool" ]]; then
    ACTOOL="$APP/Contents/Executables/actool"
    break
  fi
done

if [[ -z "$ACTOOL" ]]; then
  while IFS= read -r APP; do
    if [[ -n "$APP" && -x "$APP/Contents/Developer/usr/bin/actool" ]]; then
      ACTOOL="$APP/Contents/Developer/usr/bin/actool"
      DEV_DIR="$APP/Contents/Developer"
      break
    fi
  done < <(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null || true)
fi

if [[ -z "$ACTOOL" ]]; then
  FOUND="$(xcrun --find actool 2>/dev/null || true)"
  if [[ -n "$FOUND" && -x "$FOUND" ]]; then
    ACTOOL="$FOUND"
  fi
fi

if [[ -z "$ACTOOL" ]]; then
  echo "ERROR: Could not locate actool inside any Xcode*.app."
  exit 1
fi

if [[ -n "$DEV_DIR" ]]; then
  export DEVELOPER_DIR="$DEV_DIR"
fi

echo "==> Using actool: $ACTOOL"

# Stage a copy named AppIcon.icon so actool always registers the Liquid Glass icon
# under CFBundleIconName="AppIcon" (required for Light/Dark/Tinted to resolve from Assets.car),
# even when the source folder is named PasteArc.icon.
STAGED_ICON_PKG="$OUT_DIR/AppIcon.icon"
cp -R "$ICON_PKG" "$STAGED_ICON_PKG"

run_actool() {
  local TARGET_VER="$1"
  echo "==> Running actool (minimum-deployment-target=$TARGET_VER)..."
  "$ACTOOL" "$STAGED_ICON_PKG" \
    --compile "$OUT_DIR" \
    --output-format human-readable-text \
    --notices --warnings --errors \
    --output-partial-info-plist "$OUT_DIR/partial.plist" \
    --app-icon AppIcon \
    --include-all-app-icons \
    --enable-on-demand-resources NO \
    --development-region en \
    --target-device mac \
    --minimum-deployment-target "$TARGET_VER" \
    --platform macosx || true
}

run_actool "14.0"
if [[ ! -f "$OUT_DIR/Assets.car" ]]; then
  echo "==> Retrying with minimum-deployment-target 26.0..."
  run_actool "26.0"
fi

if [[ ! -f "$OUT_DIR/Assets.car" ]]; then
  echo "ERROR: actool did not emit Assets.car. Contents of $OUT_DIR:"
  ls -la "$OUT_DIR"
  exit 1
fi

cp "$OUT_DIR/Assets.car" "$PROJECT_DIR/Resources/Assets.car"
echo "==> Saved $PROJECT_DIR/Resources/Assets.car ($(wc -c < "$PROJECT_DIR/Resources/Assets.car") bytes)"

if [[ -f "$OUT_DIR/AppIcon.icns" ]]; then
  cp "$OUT_DIR/AppIcon.icns" "$PROJECT_DIR/Resources/AppIcon.icns"
  echo "==> Updated $PROJECT_DIR/Resources/AppIcon.icns from actool"
fi

if [[ -d "$APP_BUNDLE" ]]; then
  cp "$PROJECT_DIR/Resources/Assets.car" "$APP_BUNDLE/Contents/Resources/Assets.car"
  cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconName AppIcon" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || \
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
  SIGN_IDENTITY="${PASTEARC_SIGN_IDENTITY:-}"
  if [[ -z "$SIGN_IDENTITY" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if echo "$IDENTITIES" | grep -q "Developer ID Application:"; then
      SIGN_IDENTITY="$(echo "$IDENTITIES" | awk -F'"' '/Developer ID Application:/ {print $2; exit}')"
    elif echo "$IDENTITIES" | grep -q "PasteArc Local Signing"; then
      SIGN_IDENTITY="PasteArc Local Signing"
    elif echo "$IDENTITIES" | grep -q "Apple Development:"; then
      SIGN_IDENTITY="$(echo "$IDENTITIES" | awk -F'"' '/Apple Development:/ {print $2; exit}')"
    else
      SIGN_IDENTITY="-"
    fi
  fi
  codesign --force --deep --options runtime --entitlements "$PROJECT_DIR/Config/PasteArc-Direct.entitlements" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  codesign --verify --deep --strict "$APP_BUNDLE"
  touch "$APP_BUNDLE"
  echo "==> Embedded Assets.car and re-signed $APP_BUNDLE ($SIGN_IDENTITY)!"
fi

rm -rf "$OUT_DIR"
echo "==> SUCCESS!"
