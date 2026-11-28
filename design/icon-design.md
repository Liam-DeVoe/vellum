# vellum app icon — design appendix

Everything you'd need to pick up and iterate on the dock/app icon later. The icon
is **generated**, not hand-drawn: `make-icon.py` emits `vellum-icon.svg` and a full-tile
version, which is rendered into the Icon Composer document `vellum/AppIcon.icon`.

---

## TL;DR / quick start

- **Source of truth:** [`make-icon.py`](make-icon.py) (in this `design/` folder). All tunables are constants at the top.
- **Master art:** [`vellum-icon.svg`](vellum-icon.svg), the floating page and quill. Generated; don't hand-edit.
- **What the app ships:** [`vellum-icon-tile.svg`](vellum-icon-tile.svg), the same art made to fill the macOS 26 tile (see "The full-tile version"), rendered into the Icon Composer document `vellum/AppIcon.icon`.
- **Regenerate:** `bash design/render-icon.sh`
- **See it live:** `just clean && just build` (`killall Dock` if the old one lingers).

To tweak: edit a constant in `make-icon.py`, run `bash design/render-icon.sh`, rebuild.

## The full-tile version (what the app ships)

macOS 26 and later expect an icon to fill the rounded-square tile. The floating page with an overhanging quill doesn't, so macOS shrank it onto a gray tile. (TextEdit's own icon dropped its pen at the same time.) `vellum-icon-tile.svg` is the same art adjusted only as much as the tile requires:

- The page is scaled up by 1024/824 to fill the tile. Rules, margin line, vignette and the faint border scale with it. macOS masks the corners.
- The quill keeps its look and diagonal (`QUILL_ANGLE`), scaled down (`QUILL_SCALE` = 0.86) so it fits inside the tile.
- The page's floating shadow is gone, because the page no longer floats. The quill keeps its contact shadow.

`render-icon.sh` renders it to a 1024px PNG and makes that the only layer of `vellum/AppIcon.icon`. It's a PNG because Icon Composer ignores SVG filters, and the quill's shadow is one. Glass, specular highlights and translucency are off in `icon.json`, so the system shows the art as drawn. Xcode generates every size from the document at build time, including PNGs for older macOS.

To preview without building (`--rendition` also takes `Dark`, `TintedLight`, `TintedDark`):

```bash
"/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
  vellum/AppIcon.icon --export-image --output-file /tmp/vellum.png \
  --platform macOS --rendition Default --width 512 --height 512 --scale 1
```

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

`bash design/render-icon.sh` runs `make-icon.py` (writes both SVGs), renders `vellum-icon-tile.svg` with headless Chrome, and writes `vellum/AppIcon.icon`. The project's `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` picks the document up by name.

We render with **headless Chrome** (not `rsvg-convert`) because it reproduces the browser preview exactly, including `feDropShadow` and gradients.

## Gotchas (things that wasted time — read before re-running)

- **Headless Chrome writes the screenshot, then hangs.** A foreground `chrome --screenshot`
  never returns → the command times out. Fix: launch each render **in the background and
  `kill` it** once the PNG exists. `render-icon.sh` does this.
- **Chrome needs `--user-data-dir`** (a fresh temp profile per invocation) or the
  singleton-profile lock makes parallel/headless runs flaky and produce no output.
- **Dock/Finder icon cache:** a fresh build sometimes still shows the old icon. `just clean &&
  just build`, then `killall Dock` (and `killall Finder`) if needed.
- **Small sizes (16/32px):** the ivory-on-cream feather is low contrast and the rules vanish —
  it's mostly a silhouette down there. Inherent to the warm palette; only outline/line darkness
  helps a little. If it ever matters, it would need its own small-size art, since Xcode now generates the 16/32 renders from the one 1024px layer.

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
| `design/make-icon.py` | the generator — edit constants here, then re-render |
| `design/vellum-icon.svg` | generated master art (1024) |
| `design/vellum-icon-tile.svg` | generated full-tile version, which the app ships |
| `design/render-icon.sh` | regenerate, render, and write `vellum/AppIcon.icon` |
| `design/mockups/` | historical exploration HTML boards (open in a browser) |
| `vellum/AppIcon.icon` | the Icon Composer document (the actual app icon) |
