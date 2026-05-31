# vellum app icon — design appendix

Everything you'd need to pick up and iterate on the dock/app icon later. The icon
is **generated**, not hand-drawn: `make-icon.py` emits `vellum-icon.svg`, which is
rendered to the 10 PNGs in the asset catalog.

---

## TL;DR / quick start

- **Source of truth:** [`../make-icon.py`](../make-icon.py) (repo root). All tunables are constants at the top.
- **Master art:** [`../vellum-icon.svg`](../vellum-icon.svg) (generated; don't hand-edit — re-run the script).
- **Regenerate + install all sizes:** `bash design/render-icons.sh`
- **See it live:** `just clean && just build` (asset-catalog icons usually need a clean build; `killall Dock` if the old one lingers).
- **Revert:** the original TextEdit-derived PNGs are in [`../icon-backup-textedit/`](../icon-backup-textedit/) — `‌/bin/cp -f icon-backup-textedit/*.png vellum/Assets.xcassets/AppIcon.appiconset/`.

To tweak: edit a constant in `make-icon.py`, run `bash design/render-icons.sh`, rebuild.

---

## Concept

vellum is a fork of macOS **TextEdit**, so the icon deliberately mirrors TextEdit's
icon — a **floating, ruled paper page with a diagonal writing instrument overhanging
it** — reskinned for the "vellum" name:

- white legal-pad paper → warm **cream parchment**
- silver mechanical pencil → a **feather quill** (slim/modern, ink-cut nib)
- gray rules + red margin line → **sepia rules + terracotta margin** on vellum

The goal throughout was: **match TextEdit's layout exactly** (page size/position,
margins, rule lines, red margin line), and only change the *material/subject*.

---

## Final spec (all coordinates in the 1024×1024 canvas)

The icon is **transparent-background, floating-page** style (like TextEdit) — it does
**not** fill the whole rounded-square tile. macOS adds its own dock shadow; we bake only
a soft page shadow + a feather contact shadow.

### Page
| property | value | notes |
|---|---|---|
| rect | x=100, y=100, w=824, h=824 | centered square, **even 100px margins** (== TextEdit) |
| corner | **squircle**, `PAGE_RADIUS`=190, `SMOOTH`=0.6 | corner *extent* p = (1+SMOOTH)·R ≈ **304px** |
| fill | linear ↓ `#fdf6e3` → `#f6eccf` (55%) → `#eedeb8` | parchment |
| vignette | radial (cx .5, cy .4, r .78) clear → `rgba(120,85,35,0.18)` | subtle aged edge |
| inner border | squircle inset 1.5px, stroke `rgba(120,90,40,0.14)` w3 | faint edge definition |
| shadow `pgsh` | feDropShadow dx0 dy9 σ15 `#241803` **opacity 0.25** | the floating-page shadow |

### Rules & margin (clipped to the page squircle)
| element | value |
|---|---|
| horizontal rules | **6 lines** at y = **309, 411, 513, 615, 717, 819** (spacing 102) — matches TextEdit |
| rule stroke | `#b0894e`, width 5.5, **opacity 0.6** |
| rules x-extent | x1=88 → x2=936 (run past page edges; clipped by the squircle) |
| red margin line | vertical at **x=236** (matches TextEdit), y 80→944 (clipped) |
| margin stroke | `#c8503f`, width 4, **opacity 0.62** |

### Feather quill
Placed on the TextEdit pen diagonal via one transform (reproduces the approved "B2"
extent/angle and size):

```
transform = translate(-59.87 -46.38) scale(1.079) translate(659 516) rotate(-60.19)
```
Net result in canvas coords: **nib tip ≈ (372, 998)** (overhangs below the page),
**plume tip ≈ (930, 23)** (overhangs the top-right), diagonal ≈ **61°**. The feather
overhangs the page on its own transform — it does **not** affect the page margins.

| part | value |
|---|---|
| upper vane fill | linear ↓ `#fbf7ec` → `#e7dcc1` |
| lower vane fill | linear ↓ `#ebe0c6` → `#d8c9a6` |
| vane outline (both) | stroke **`#8f7539`**, width **2.8** (the contrast pick — see history) |
| central shaft (spine) | `#b29a6f`, with a `rgba(255,255,255,0.4)` w2 highlight |
| calamus (bare quill) | horn gradient `#f3ead2` → `#d6c39a` |
| nib (ink) | `#23252e`, with a `rgba(255,255,255,0.35)` specular + `#5a4a2e` slit |
| shadow `fsh` | feDropShadow dx0 dy7 σ8 `#3a2a08` **opacity 0.25** | contact shadow |

> **Why the body stays light:** contrast was added via the **outline + line darkness**,
> not by darkening the feather fill — a warm-on-warm value problem, see history.

---

## The corner is a squircle (important)

Apple's icon corners — and TextEdit's page corner — are **not** circular `rx`/`border-radius`.
They're **continuous-curvature squircles** (a superellipse, ≈ `|x|⁵+|y|⁵=1`). A circular
arc has a curvature *discontinuity* where the straight edge meets the curve, which reads
as a subtly "bulgy/off" corner. We use the **Figma squircle algorithm** (cubic-Bézier
"ears" easing into a true arc), ported into `squircle()` in `make-icon.py`.

- `SMOOTH` (cornerSmoothing) ∈ [0,1]: **0** = plain circular corner, **0.6** = the iOS/macOS
  squircle (what we use), **1** = max smoothing (no arc).
- `PAGE_RADIUS` = the arc radius. The visible corner *extent* (where the flat edge ends)
  is `p = (1+SMOOTH)·PAGE_RADIUS`, capped at `min(w,h)/2`.
- **To make the corner rounder:** raise `PAGE_RADIUS`. To change the *character* (squareness),
  change `SMOOTH` (keep 0.6 for the Apple look).

Refs: [Figma — Desperately seeking squircles](https://www.figma.com/blog/desperately-seeking-squircles/),
[phamfoo/figma-squircle](https://github.com/phamfoo/figma-squircle) (the reference impl `squircle()` is ported from).

---

## How it's built / how to regenerate

1. `python3 make-icon.py` → writes `vellum-icon.svg` (1024 viewBox).
2. Render that SVG to PNGs and install them. `design/render-icons.sh` does the whole thing:
   generate → render 7 unique pixel sizes with headless Chrome → copy into the asset catalog.

We render with **headless Chrome** (not `rsvg-convert`) because it reproduces the browser
preview exactly, including `feDropShadow` and gradients. `rsvg-convert` and ImageMagick
(`magick`) are also installed if you prefer.

### Asset-catalog filename ↔ pixel size
The set (`vellum/Assets.xcassets/AppIcon.appiconset/`) needs these; several share a pixel size:

| pixel size | files |
|---|---|
| 16  | `icon_16x16.png` |
| 32  | `icon_16x16@2x.png`, `icon_32x32.png` |
| 64  | `icon_32x32@2x.png` |
| 128 | `icon_128x128.png` |
| 256 | `icon_128x128@2x.png`, `icon_256x256.png` |
| 512 | `icon_256x256@2x.png`, `icon_512x512.png` |
| 1024| `icon_512x512@2x.png` |

The project sets `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`; Xcode compiles these PNGs
into `Assets.car` at build time. **No `.icns` is needed** (there's no `CFBundleIconFile`);
an `.icns` would only matter for a DMG volume icon or non-asset-catalog use.

---

## Gotchas (things that wasted time — read before re-running)

- **Headless Chrome writes the screenshot, then hangs.** A foreground `chrome --screenshot`
  never returns → the command times out. Fix: launch each render **in the background and
  `kill` it** after a few seconds (the PNG is already written). `render-icons.sh` does this.
- **Chrome needs `--user-data-dir`** (a fresh temp profile per invocation) or the
  singleton-profile lock makes parallel/headless runs flaky and produce no output.
- **Transparency:** pass `--default-background-color=00000000`, and `--force-device-scale-factor=1`
  so window-size pixels == output pixels.
- **`cp` is aliased to `cp -i`** (interactive) in this shell — it will silently *skip*
  overwriting the existing PNGs and you'll think it worked. Use **`/bin/cp -f`**.
- **Dock/Finder icon cache:** a fresh build sometimes still shows the old icon. `just clean &&
  just build`, then `killall Dock` (and `killall Finder`) if needed.
- **Small sizes (16/32px):** the ivory-on-cream feather is low contrast and the rules vanish —
  it's mostly a silhouette down there. Inherent to the warm palette; only outline/line darkness
  helps a little. If it ever matters, hand-tune just the 16/32 renders.

---

## Verification recipes (how the layout was measured against TextEdit)

All on the 1024px file (`icon_512x512@2x.png`). `TE` = `icon-backup-textedit/icon_512x512@2x.png`.

```bash
# content bounding box (opaque pixels) as WxH+X+Y:
magick icon.png -format '%@' info:

# page margins (threshold alpha to drop soft shadow, sample a mid-height row):
magick icon.png -channel A -threshold 50% +channel -crop 1024x1+0+512 +repage -format '%@' info:
#  -> X = page left edge, X+W = page right edge

# corner extent / "radius" (unbiased: at the very top row the flat edge starts at X + extent):
#  measure page top Y from a left-strip bbox, then min opaque x in row y=Y.

# red margin line x (reddish column = R noticeably greater than G):
magick icon.png -depth 8 -crop 1024x1+0+512 +repage txt:- \
  | sed -n 's/^\([0-9]*\),0: (\([0-9]*\),\([0-9]*\),\([0-9]*\).*/\1 \2 \3 \4/p' \
  | awk '($2-$3)>22 && ($2-$4)>8 {print $1}'

# horizontal rule y-positions (gray rows in a clean column, left of the quill, right of the red line):
magick icon.png -depth 8 -crop 1x1024+320+0 +repage txt:- \
  | sed -n 's/^0,\([0-9]*\): (\([0-9]*\),\([0-9]*\),\([0-9]*\),\([0-9]*\).*/\1 \2 \5/p' \
  | awk '{if($3>200 && $2<232) print $1}'
```

Final measured match vs TextEdit: page margins 100/100/100/100 (both); red line x≈234 (both);
rules at 309/411/513/615/717/819 (both). Our corner is intentionally **rounder** than
TextEdit's (extent ≈304 vs ≈222) — a deliberate choice, see history.

---

## Decision history (what was tried, what was chosen, why)

So nobody re-litigates settled choices:

1. **Subject:** brainstormed 7 concepts (minimal recolor, fountain pen, feather quill,
   calligraphy ruling, illuminated "V", wax seal, turned corner — see
   `mockups/icon-mockups.html`). Chose the **feather quill**.
2. **Feather style:** swept lush / slim / feathery-edge / ink-flourish / tinted
   (`mockups/vellum-quill-mockups.html`). Chose **slim & modern** ("B"). Tinted
   (teal/burgundy) and quill-detail variants rejected.
3. **Pose:** fit the quill to TextEdit's pen diagonal/extent ("B2": nib past the bottom,
   plume past the top-right) — `mockups/vellum-quill-fit.html`.
4. **Shadows:** keep both page + feather shadows; strength swept and set to **0.25**
   (`mockups/vellum-quill-shadows.html`, `-shadow-strength.html`).
5. **Corner:** circular `rx` → superellipse polyline → **Figma/iOS squircle** (`SMOOTH`=0.6).
   Radius swept 128→190; picked the **rounder** end (`PAGE_RADIUS`≈190, extent ≈304),
   deliberately rounder than TextEdit.
6. **Contrast:** the warm-on-warm palette read too faint in the dock. Prototyped a board
   (`mockups/vellum-quill-contrast.html`) varying lines and feather independently. Chosen:
   **Lines level 2** (`#b0894e`@0.6 rules, `#c8503f`@0.62 margin) + **feather outline only**
   (`#8f7539`, 2.8px) — i.e. raise contrast via the **outline**, keep the feather body light.
7. **Layout fixes:** an early version centered the *combined* page+feather bounding box,
   which let the **page drift** (right margin 154 vs left 102). Fixed to a **centered 824
   square with even 100px margins**, red line moved to **x=236**, and rules matched to
   TextEdit's exact 6 lines. (The red line had actually been too far *left*, not right —
   measure, don't eyeball.)

---

## File inventory

| path | what |
|---|---|
| `../make-icon.py` | the generator — edit constants here, then re-render |
| `../vellum-icon.svg` | generated master art (1024) |
| `../vellum/Assets.xcassets/AppIcon.appiconset/` | the 10 installed PNGs (the actual app icon) |
| `../icon-backup-textedit/` | original TextEdit-derived PNGs, for reverting |
| `design/render-icons.sh` | regenerate + render + install all sizes |
| `design/mockups/` | historical exploration HTML boards (open in a browser) |
