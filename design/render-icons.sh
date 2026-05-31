#!/usr/bin/env bash
#
# Regenerate vellum-icon.svg from make-icon.py, render it to all 10 AppIcon PNG
# sizes with headless Chrome, and install them into the asset catalog.
#
# Usage (from anywhere):  bash design/render-icons.sh
# Requires: python3, Google Chrome. Backup of the old icons lives in ./icon-backup-textedit/.
#
set -euo pipefail
cd "$(dirname "$0")/.."          # -> repo root (parent of design/)

CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
SET="vellum/Assets.xcassets/AppIcon.appiconset"
O="$(mktemp -d)"
RENDER=".icon-render.html"       # written at repo root so the relative <img src> resolves

# 1. SVG from the generator (writes design/vellum-icon.svg)
python3 design/make-icon.py

# 2. tiny HTML wrapper: <img> the SVG at a size given by ?s=
cat > "$RENDER" <<'HTML'
<!doctype html><html><head><meta charset="utf-8">
<style>html,body{margin:0;padding:0;background:transparent}#i{display:block;position:absolute;top:0;left:0}</style>
</head><body><img id="i" src="design/vellum-icon.svg">
<script>const s=+(new URLSearchParams(location.search).get('s')||512);
const i=document.getElementById('i');i.width=s;i.height=s;</script></body></html>
HTML

# 3. render each unique pixel size.
# NOTE: headless Chrome writes the screenshot and then HANGS, so we launch each in
# the background and kill them after they've had time to write. Each gets its own
# --user-data-dir to avoid the singleton-profile lock, and a transparent backdrop.
pkill -f "Google Chrome.*headless" 2>/dev/null || true; sleep 1
PARENT="$(mktemp -d)"
for s in 16 32 64 128 256 512 1024; do
  "$CHROME" --headless=new --user-data-dir="$PARENT/$s" --no-first-run --no-default-browser-check \
    --disable-gpu --hide-scrollbars --force-device-scale-factor=1 --default-background-color=00000000 \
    --virtual-time-budget=3000 --window-size="$s,$s" --screenshot="$O/$s.png" \
    "file://$PWD/$RENDER?s=$s" >/dev/null 2>&1 &
done
sleep 12
pkill -f "Google Chrome.*headless" 2>/dev/null || true; sleep 1
rm -rf "$PARENT"

for s in 16 32 64 128 256 512 1024; do
  [ -s "$O/$s.png" ] || { echo "ERROR: $s.png did not render"; exit 1; }
done

# 4. install. One render per unique pixel size; several @1x/@2x files share a size.
#    NOTE: use /bin/cp -f — the interactive `cp -i` alias silently skips overwrites.
/bin/cp -f "$O/16.png"   "$SET/icon_16x16.png"
/bin/cp -f "$O/32.png"   "$SET/icon_16x16@2x.png"
/bin/cp -f "$O/32.png"   "$SET/icon_32x32.png"
/bin/cp -f "$O/64.png"   "$SET/icon_32x32@2x.png"
/bin/cp -f "$O/128.png"  "$SET/icon_128x128.png"
/bin/cp -f "$O/256.png"  "$SET/icon_128x128@2x.png"
/bin/cp -f "$O/256.png"  "$SET/icon_256x256.png"
/bin/cp -f "$O/512.png"  "$SET/icon_256x256@2x.png"
/bin/cp -f "$O/512.png"  "$SET/icon_512x512.png"
/bin/cp -f "$O/1024.png" "$SET/icon_512x512@2x.png"

rm -rf "$O" "$RENDER"
echo "Installed 10 PNGs into $SET"
echo "(rebuild to see it: just clean && just build  — and 'killall Dock' if the old icon lingers)"
