#!/usr/bin/env python3
"""Generate vellum-icon.svg.

Page corner = Figma's squircle (cubic-Bezier easing into a true arc), the same
construction as Apple's iOS/macOS continuous corner. cornerSmoothing 0.6 == iOS.
Ref: https://www.figma.com/blog/desperately-seeking-squircles/
     https://github.com/phamfoo/figma-squircle

Coordinates are in the final 1024 canvas. The PAGE is a centered square with even
~100px margins (matching TextEdit's page footprint); the feather overhangs it on
its own transform (so the page margins stay correct regardless of the feather).
"""
import math
import os

# --- page (final 1024 coords) ---------------------------------------------
PX, PY, PW, PH = 100, 100, 824, 824   # centered square, 100px margin all sides (== TextEdit)
PAGE_RADIUS = 190                     # arc radius; corner extent p=(1+SMOOTH)*R ~= 304px (look picked earlier)
SMOOTH = 0.6                          # 0=circular, 0.6=iOS squircle, 1=max

# --- feather placement (reproduces the approved B2 diagonal/extent & size) ---
FEATHER_T = "translate(-59.87 -46.38) scale(1.079) translate(659 516) rotate(-60.19)"

# --- line / contrast tunables ---------------------------------------------
RULE_COLOR, RULE_OP, RULE_W = "#b0894e", 0.6, 5.5
MARGIN_COLOR, MARGIN_OP, MARGIN_W = "#c8503f", 0.62, 4
MARGIN_X = 236   # match TextEdit's red margin line (measured ~236 on the centered page)
FEATHER_EDGE, FEATHER_EDGE_W = "#8f7539", 2.8
RULE_YS = [309, 411, 513, 615, 717, 819]   # match TextEdit exactly (6 lines, spacing 102)


def _corner(R, s, budget):
    p = (1 + s) * R
    s = min(s, budget / R - 1)
    p = min(p, budget)
    am = 90 * (1 - s)
    arc = math.sin(math.radians(am / 2)) * R * math.sqrt(2)
    alpha = (90 - am) / 2
    p3p4 = R * math.tan(math.radians(alpha / 2))
    beta = 45 * s
    c = p3p4 * math.cos(math.radians(beta))
    d = c * math.tan(math.radians(beta))
    b = (p - arc - c - d) / 3
    a = 2 * b
    return a, b, c, d, p, arc


def squircle(w, h, R, s, ox=0.0, oy=0.0):
    budget = min(w, h) / 2
    R = min(R, budget)
    a, b, c, d, p, arc = _corner(R, s, budget)
    f = lambda x: f"{x:.4f}"
    return (
        f"M {f(ox + w - p)} {f(oy)} "
        f"c {f(a)} 0 {f(a + b)} 0 {f(a + b + c)} {f(d)} "
        f"a {f(R)} {f(R)} 0 0 1 {f(arc)} {f(arc)} "
        f"c {f(d)} {f(c)} {f(d)} {f(b + c)} {f(d)} {f(a + b + c)} "
        f"L {f(ox + w)} {f(oy + h - p)} "
        f"c 0 {f(a)} 0 {f(a + b)} {f(-d)} {f(a + b + c)} "
        f"a {f(R)} {f(R)} 0 0 1 {f(-arc)} {f(arc)} "
        f"c {f(-c)} {f(d)} {f(-(b + c))} {f(d)} {f(-(a + b + c))} {f(d)} "
        f"L {f(ox + p)} {f(oy + h)} "
        f"c {f(-a)} 0 {f(-(a + b))} 0 {f(-(a + b + c))} {f(-d)} "
        f"a {f(R)} {f(R)} 0 0 1 {f(-arc)} {f(-arc)} "
        f"c {f(-d)} {f(-c)} {f(-d)} {f(-(b + c))} {f(-d)} {f(-(a + b + c))} "
        f"L {f(ox)} {f(oy + p)} "
        f"c 0 {f(-a)} 0 {f(-(a + b))} {f(d)} {f(-(a + b + c))} "
        f"a {f(R)} {f(R)} 0 0 1 {f(arc)} {f(-arc)} "
        f"c {f(c)} {f(-d)} {f(b + c)} {f(-d)} {f(a + b + c)} {f(-d)} Z"
    )


PAGE = squircle(PW, PH, PAGE_RADIUS, SMOOTH, PX, PY)
BORDER = squircle(PW - 3, PH - 3, PAGE_RADIUS - 1.5, SMOOTH, PX + 1.5, PY + 1.5)
rules = "\n".join(f'      <line x1="88" y1="{y}" x2="936" y2="{y}"/>' for y in RULE_YS)

# Feather art in its own local frame (shaft along x, nib at x=-521, plume tip at x=+521).
# Shared by the legacy SVG and the Icon Composer quill layer.
FEATHER_DEFS = '''    <linearGradient id="horn" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#f3ead2"/><stop offset="1" stop-color="#d6c39a"/>
    </linearGradient>
    <linearGradient id="featherUp" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fbf7ec"/><stop offset="1" stop-color="#e7dcc1"/>
    </linearGradient>
    <linearGradient id="featherLo" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#ebe0c6"/><stop offset="1" stop-color="#d8c9a6"/>
    </linearGradient>
'''
FEATHER_BODY = f'''    <path d="M -145.87 5 C 20.84 50.4 54.18 92.74 160.87 100.8 C 320.91 100.8 414.26 50.4 520.95 0 L -145.87 -5 Z" fill="url(#featherLo)" stroke="{FEATHER_EDGE}" stroke-width="{FEATHER_EDGE_W}"/>
    <path d="M -145.87 -5 C 20.84 -60 54.18 -110.4 160.87 -120 C 320.91 -120 414.26 -60 520.95 0 L -145.87 5 Z" fill="url(#featherUp)" stroke="{FEATHER_EDGE}" stroke-width="{FEATHER_EDGE_W}"/>
    <path d="M -145.87 -9 C 54.18 -5 320.90 -3 520.95 0 C 320.90 3 54.18 5 -145.87 9 Z" fill="#b29a6f"/>
    <path d="M -125.87 -5 C 120.86 -3 287.56 -1.5 490.95 0" fill="none" stroke="rgba(255,255,255,0.4)" stroke-width="2"/>
    <path d="M -145.87 -13 L -333.41 -9 L -520.95 0 L -333.41 9 L -145.87 13 Z" fill="url(#horn)"/>
    <path d="M -520.95 0 L -462.95 -10 L -462.95 10 Z" fill="#23252e"/>
    <path d="M -516.95 -1 L -480.95 -5 L -480.95 0 Z" fill="rgba(255,255,255,0.35)"/>
    <line x1="-517.95" y1="0" x2="-363.42" y2="0" stroke="#5a4a2e" stroke-width="3.2" stroke-linecap="round"/>
'''

svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <!-- vellum app icon. Page = centered squircle (smoothing={SMOOTH}); feather overhangs on its own transform. -->
  <defs>
    <linearGradient id="parch" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fdf6e3"/><stop offset="0.55" stop-color="#f6eccf"/><stop offset="1" stop-color="#eedeb8"/>
    </linearGradient>
    <radialGradient id="vign" cx="0.5" cy="0.4" r="0.78">
      <stop offset="0.55" stop-color="rgba(120,90,40,0)"/><stop offset="1" stop-color="rgba(120,85,35,0.18)"/>
    </radialGradient>
{FEATHER_DEFS}    <filter id="fsh" x="-40%" y="-40%" width="180%" height="180%">
      <feDropShadow dx="0" dy="7" stdDeviation="8" flood-color="#3a2a08" flood-opacity="0.25"/>
    </filter>
    <filter id="pgsh" x="-25%" y="-25%" width="150%" height="150%">
      <feDropShadow dx="0" dy="9" stdDeviation="15" flood-color="#241803" flood-opacity="0.25"/>
    </filter>
    <clipPath id="pgclip"><path d="{PAGE}"/></clipPath>
  </defs>

  <!-- floating vellum page (centered squircle, even margins) -->
  <g filter="url(#pgsh)"><path d="{PAGE}" fill="url(#parch)"/></g>
  <path d="{PAGE}" fill="url(#vign)"/>
  <g clip-path="url(#pgclip)">
    <g stroke="{RULE_COLOR}" stroke-width="{RULE_W}" opacity="{RULE_OP}">
{rules}
    </g>
    <line x1="{MARGIN_X}" y1="80" x2="{MARGIN_X}" y2="944" stroke="{MARGIN_COLOR}" stroke-width="{MARGIN_W}" opacity="{MARGIN_OP}"/>
  </g>
  <path d="{BORDER}" fill="none" stroke="rgba(120,90,40,0.14)" stroke-width="3"/>

  <!-- feather quill on the TextEdit pen diagonal, overhanging the page -->
  <g transform="{FEATHER_T}" filter="url(#fsh)">
{FEATHER_BODY}  </g>
</svg>
'''

out_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "vellum-icon.svg")
with open(out_path, "w") as fp:
    fp.write(svg)
print(f"wrote {out_path} (page {PW}x{PH} @ ({PX},{PY}), R={PAGE_RADIUS}, smoothing={SMOOTH}, even ~{PX}px margins)")


# --- full-tile version (what the app ships) ---------------------------------
# macOS 26+ wants icons that fill the rounded-square tile. The icon above is a
# floating page with the quill hanging off it, so macOS shrinks it onto a gray
# tile. vellum-icon-tile.svg is the same art made to fill the tile: the page is
# scaled up to the tile's edges, and the quill is scaled down to fit inside it
# on the same diagonal. render-icon.sh renders it into the Icon Composer
# document vellum/AppIcon.icon as a single PNG layer, since Icon Composer
# ignores the SVG filters behind the quill's shadow.
S = 1024 / PW                         # page (824) -> full tile
QUILL_SCALE = 0.86                    # the feather is 1042 long; this fits it inside the tile
QUILL_ANGLE = -60.19                  # same diagonal as above
QUILL_T = f"translate(512 512) rotate({QUILL_ANGLE}) scale({QUILL_SCALE})"
TILE = squircle(1024, 1024, PAGE_RADIUS * S, SMOOTH)
TILE_BORDER = squircle(1024 - 3 * S, 1024 - 3 * S, (PAGE_RADIUS - 1.5) * S, SMOOTH, 1.5 * S, 1.5 * S)

tile_svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <!-- vellum app icon, full-tile version for macOS 26+. Generated by make-icon.py. -->
  <defs>
    <linearGradient id="parch" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fdf6e3"/><stop offset="0.55" stop-color="#f6eccf"/><stop offset="1" stop-color="#eedeb8"/>
    </linearGradient>
    <radialGradient id="vign" cx="0.5" cy="0.4" r="0.78">
      <stop offset="0.55" stop-color="rgba(120,90,40,0)"/><stop offset="1" stop-color="rgba(120,85,35,0.18)"/>
    </radialGradient>
{FEATHER_DEFS}    <filter id="fsh" x="-40%" y="-40%" width="180%" height="180%">
      <feDropShadow dx="0" dy="7" stdDeviation="8" flood-color="#3a2a08" flood-opacity="0.25"/>
    </filter>
  </defs>

  <!-- the page fills the tile; macOS masks the corners -->
  <rect width="1024" height="1024" fill="url(#parch)"/>
  <rect width="1024" height="1024" fill="url(#vign)"/>
  <g transform="scale({S:.6f}) translate({-PX} {-PY})">
    <g stroke="{RULE_COLOR}" stroke-width="{RULE_W}" opacity="{RULE_OP}">
{rules}
    </g>
    <line x1="{MARGIN_X}" y1="0" x2="{MARGIN_X}" y2="1024" stroke="{MARGIN_COLOR}" stroke-width="{MARGIN_W}" opacity="{MARGIN_OP}"/>
  </g>
  <path d="{TILE_BORDER}" fill="none" stroke="rgba(120,90,40,0.14)" stroke-width="{3 * S:.2f}"/>

  <!-- feather quill, on the same diagonal, inside the tile -->
  <g transform="{QUILL_T}" filter="url(#fsh)">
{FEATHER_BODY}  </g>
</svg>
'''

tile_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "vellum-icon-tile.svg")
with open(tile_path, "w") as fp:
    fp.write(tile_svg)
print(f"wrote {tile_path}")
