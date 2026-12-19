#!/usr/bin/env bash
# Builds dist/Translater.app: release TranslaterMac binary + Info.plist + icon, ad-hoc signed.
# Uses only SwiftPM and the Command Line Tools (no Xcode / xcodebuild).
set -euo pipefail

export PATH="$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT/apple"
BACKEND_DIR="$ROOT/backend"
DIST_DIR="$ROOT/dist"
APP="$DIST_DIR/Translater.app"
CONTENTS="$APP/Contents"
BUNDLE_ID="com.translater.mac"
VERSION="${TRANSLATER_VERSION:-0.1.0}"
BUILD_NUMBER="${TRANSLATER_BUILD:-$(date +%Y%m%d%H%M)}"

step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }

command -v bun >/dev/null 2>&1 || { echo "error: bun is required to compile the standalone backend" >&2; exit 1; }

step "Building TranslaterMac (release)"
(cd "$APPLE_DIR" && swift build -c release --product TranslaterMac)
BIN_DIR="$(cd "$APPLE_DIR" && swift build -c release --show-bin-path)"
BINARY="$BIN_DIR/TranslaterMac"
[[ -x "$BINARY" ]] || { echo "error: $BINARY not found" >&2; exit 1; }

step "Assembling $APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/backend"
cp "$BINARY" "$CONTENTS/MacOS/TranslaterMac"

step "Compiling standalone backend"
(cd "$BACKEND_DIR" && bun build --compile "$BACKEND_DIR/src/index.ts" --outfile "$CONTENTS/Resources/backend/translater-backend")
chmod +x "$CONTENTS/Resources/backend/translater-backend"
ditto "$BACKEND_DIR/public" "$CONTENTS/Resources/backend/public"

step "Generating icon"
ICON_PLIST_ENTRY=""
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp "$ROOT/assets/icon.svg" "$CONTENTS/Resources/icon.svg"
if qlmanage -t -s 1024 -o "$WORK" "$ROOT/assets/icon.svg" >/dev/null 2>&1 && [[ -f "$WORK/icon.svg.png" ]]; then
  ICONSET="$WORK/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$WORK/icon.svg.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$WORK/icon.svg.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  if iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns" 2>/dev/null; then
    ICON_PLIST_ENTRY="<key>CFBundleIconFile</key><string>AppIcon</string>"
    echo "AppIcon.icns created"
  else
    cp "$WORK/icon.svg.png" "$CONTENTS/Resources/AppIcon.png"
    echo "iconutil failed; bundled AppIcon.png + icon.svg instead"
  fi
else
  echo "qlmanage couldn't rasterize the SVG; bundled icon.svg only"
fi

step "Writing Info.plist"
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Translater</string>
  <key>CFBundleDisplayName</key><string>Translater</string>
  <key>CFBundleExecutable</key><string>TranslaterMac</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  $ICON_PLIST_ENTRY
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.education</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSAccessibilityUsageDescription</key>
  <string>Translater reads the word under your pointer so it can translate it in context.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Translater captures a small area around your pointer to read subtitles and on-screen text with OCR.</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
plutil -lint "$CONTENTS/Info.plist"

SIGN_IDENTITY="${TRANSLATER_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"Translater Local Signing\""; then
  SIGN_IDENTITY="Translater Local Signing"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  step "Ad-hoc signing (run scripts/setup-local-signing.sh once for persistent macOS permissions)"
else
  step "Code signing with '$SIGN_IDENTITY'"
fi
codesign --force --sign "$SIGN_IDENTITY" "$CONTENTS/Resources/backend/translater-backend"
codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

step "Done"
echo "$APP"
echo "Launch with: open \"$APP\""
