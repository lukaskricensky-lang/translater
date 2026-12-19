#!/usr/bin/env bash
# Packages dist/Translater.dmg containing the standalone Translater.app, an /Applications
# shortcut, and quick first-launch instructions for sharing with other Mac users.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT/dist"
APP="$DIST_DIR/Translater.app"
DMG="$DIST_DIR/Translater.dmg"

step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }

if [[ "${1:-}" != "--skip-build" ]]; then
  bash "$ROOT/scripts/build-mac-app.sh"
fi

[[ -d "$APP" ]] || { echo "error: $APP not found" >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

step "Staging DMG contents"
ditto "$APP" "$STAGE/Translater.app"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/Read Me First.txt" <<'TXT'
Translater for macOS (Apple Silicon, macOS 15+)
================================================

1. Install
   Drag "Translater.app" onto the "Applications" folder shortcut.

2. First Launch (Gatekeeper notice)
   This is an open/indie build without a paid Apple Developer notarization
   certificate. If macOS says it cannot verify the developer on first open:
     • Open System Settings -> Privacy & Security
     • Scroll to Security and click "Open Anyway" next to Translater.

3. Permissions
   When prompted in onboarding, grant Accessibility and Screen Recording so
   Translater can read the word under your cursor (including video subtitles).

4. Free AI Setup
   Pick your target language once during setup, then either:
     • Paste a free Google AI Studio API key (aistudio.google.com/apikey), OR
     • Use local Ollama (free & offline).

5. Use Anywhere
   Hover over any word and press Option+Space (customizable in Settings).
TXT

step "Creating $DMG"
rm -f "$DMG"
hdiutil create -volname "Translater" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

step "Verifying $DMG"
hdiutil verify "$DMG"

echo
echo "Built shareable DMG: $DMG"
ls -lh "$DMG"
