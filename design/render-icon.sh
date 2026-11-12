#!/usr/bin/env bash
#
# Regenerate the icon SVGs with make-icon.py, render the full-tile version to a
# 1024px PNG with headless Chrome, and write it into the Icon Composer document
# vellum/AppIcon.icon as its only layer. Xcode turns that document into the app
# icon at build time, including the small PNGs older macOS uses.
#
# Usage (from anywhere):  bash design/render-icon.sh
# Requires: python3, Google Chrome.
#
set -euo pipefail
cd "$(dirname "$0")/.."          # -> repo root

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SVG="design/vellum-icon-tile.svg"
ICON="vellum/AppIcon.icon"
TMP="$(mktemp -d)"

/usr/bin/python3 design/make-icon.py

# Headless Chrome writes the screenshot and then hangs, so run it in the
# background and kill it once the PNG exists. It needs its own profile dir.
"$CHROME" --headless=new --user-data-dir="$TMP/profile" --no-first-run --no-default-browser-check \
  --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --default-background-color=00000000 \
  --virtual-time-budget=3000 --window-size=1024,1024 --screenshot="$TMP/icon.png" \
  "file://$PWD/$SVG" >/dev/null 2>&1 &
CHROME_PID=$!
for _ in $(seq 60); do [ -s "$TMP/icon.png" ] && break; sleep 0.5; done
sleep 1
kill "$CHROME_PID" 2>/dev/null || true
[ -s "$TMP/icon.png" ] || { echo "ERROR: Chrome didn't render $SVG"; exit 1; }

# One group, one layer. Glass and translucency are off so the art looks as drawn.
rm -rf "$ICON"
mkdir -p "$ICON/Assets"
/bin/cp -f "$TMP/icon.png" "$ICON/Assets/icon.png"
cat > "$ICON/icon.json" <<'JSON'
{
  "fill" : "automatic",
  "groups" : [
    {
      "layers" : [
        { "glass" : false, "image-name" : "icon.png", "name" : "icon" }
      ],
      "shadow" : { "kind" : "none", "opacity" : 0.5 },
      "specular" : false,
      "translucency" : { "enabled" : false, "value" : 0.5 }
    }
  ],
  "supported-platforms" : { "squares" : [ "macOS" ] }
}
JSON
rm -rf "$TMP"
echo "wrote $ICON (rebuild with: just clean && just build; killall Dock if the old icon lingers)"
