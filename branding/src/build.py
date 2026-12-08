"""Build the whole OrvexORM logo kit (concept R1 « Hublot à lignes ») from geom.py and wordmark.frag.

Run:  <python> -I src/build.py      (needs cairosvg + Pillow; Chrome/Chromium only for the slide PNGs)
Also needs the external scripts of the logo-design skill (render_png, export_variants.py,
presentation_board) in SKILL_SCRIPTS, outside this repository: without them the kit cannot be rebuilt.
presentation/ is a local output, not versioned.

Two drawings, chosen by the rendered size of the symbol:
  SMALL   <= 32 px   two thick slots, no keys, drawn on a 14-cell grid that lands on pixels on the 16/32 px tiles
  MASTER  >= 33 px   ring, white gap, disc with two rows (round key + bar), top row long, bottom row short
Everything else (colours, lockups, tiles, icons, board, guidelines) is derived from these two dictionaries.
"""
import glob
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from geom import C, f, ink_box, path_bounds, png, symbol_path, transform, wall_margin  # noqa: E402

KIT = os.path.dirname(HERE)
SKILL_SCRIPTS = os.path.normpath(os.path.join(KIT, "..", "..", "skill", "repo", "skills", "logo-design", "scripts"))
sys.path.insert(0, SKILL_SCRIPTS)
import render_png  # noqa: E402

# ─── Colours ───
GREEN_LIGHT = "#0a7c53"   # on light backgrounds (docs primary, light theme)
GREEN_DARK = "#34d399"    # on dark backgrounds (docs primary, dark theme)
GREEN_BOTH = "#0d9467"    # one file for both navbar themes
TILE = "#0d1512"
INK_LIGHT = "#17181a"
INK_DARK = "#ececee"
BLACK = "#000000"
WHITE = "#ffffff"
LIGHT_BGS = ["#ffffff", "#fcfcfc"]
DARK_BGS = ["#0b0c0e", "#0d1512", "#1b1b1d"]

# ─── Geometry ───
MASTER = dict(R=124, w=24, g=22, cy=126, h=28, sep=22, key_r=12, key_x=86, bar_x=110, top=180, bottom=148, k=4)
# SMALL is drawn on a 14 x 14 grid spanning the symbol's circle: on the 16 px favicon tile (symbol at 14/16 of the
# side) every grid cell is one pixel, on the 32 px tile two pixels, so the slots' edges fall on whole pixels.
SMALL_GRID = 14
CELL = 2 * 124 / SMALL_GRID   # 17.71 units per grid cell
SMALL_CELLS = dict(w=1, g=1, h=2, sep=2, left=-3, top=3, bottom=0)   # in cells; left/top/bottom from the centre
SMALL = dict(R=124, w=SMALL_CELLS["w"] * CELL, g=SMALL_CELLS["g"] * CELL, cy=128, h=SMALL_CELLS["h"] * CELL,
             sep=SMALL_CELLS["sep"] * CELL, key_r=0, key_x=0, bar_x=C + SMALL_CELLS["left"] * CELL,
             top=C + SMALL_CELLS["top"] * CELL, bottom=C + SMALL_CELLS["bottom"] * CELL, k=CELL / 2)
SMALL_MAX_PX = 32         # <= 32 px: small cut ; >= 33 px: master
MIN_WALL = 12             # cut-outs keep at least 12 units of solid disc around them
X = MASTER["w"] + MASTER["g"]   # clear-space unit: ring + white gap = 46 units on the 256 symbol

# lockups
LOCK_SCALE = 216 / 248    # symbol at ~87 % of the wordmark-height reference used in the concept round
LOCK_GAP = 52             # symbol ink to wordmark ink (horizontal)
STACK_WM_SCALE = 0.77     # wordmark size in the stacked lockup
STACK_GAP = 44            # symbol ink to cap top (stacked)

# tiles
TILE_RX = 56              # 14 on 64, the radius of the current docs logo
TILE_MARK = SMALL_GRID / 16   # 0.875: symbol diameter / tile side on favicons and the navbar logo (grid on pixels)
ICON_MARK = 0.72          # symbol diameter / icon side on touch and PWA icons (full-bleed tile)

TITLE = "OrvexORM"


def check_geometry():
    for name, p in (("MASTER", MASTER), ("SMALL", SMALL)):
        m = wall_margin(p)
        if m < MIN_WALL:
            raise SystemExit("%s: a cut-out is %.1f units from the disc edge (minimum %d)" % (name, m, MIN_WALL))
    return {name: round(wall_margin(p), 1) for name, p in (("MASTER", MASTER), ("SMALL", SMALL))}


# ─── SVG writers ───

def doc(body, vb, title=TITLE, size=None):
    x, y, w, h = vb
    ww, hh = size or (w, h)
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="%s %s %s %s" width="%s" height="%s" role="img">'
            '<title>%s</title>%s</svg>\n' % (f(x), f(y), f(w), f(h), f(ww), f(hh), title, body))


def mark(d, fill):
    return '<path fill="%s" fill-rule="evenodd" d="%s"/>' % (fill, d)


def write(rel, text):
    path = os.path.join(KIT, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return path


def symbol_svg(p, fill, title=TITLE):
    return doc(mark(symbol_path(p), fill), (0, 0, 256, 256), title)


def tile_svg(p, fill, side=256, rx=TILE_RX, scale=TILE_MARK, title=TITLE):
    """Rounded tile with the symbol baked at `scale` of the side (the symbol's circle is 248 units)."""
    s = scale * side / (2 * p["R"])
    d = transform(symbol_path(p), s, side / 2 - C * s, side / 2 - C * s)
    body = '<rect width="%s" height="%s" rx="%s" fill="%s"/>%s' % (f(side), f(side), f(rx * side / 256), TILE,
                                                                  mark(d, fill))
    return doc(body, (0, 0, side, side), title)


# ─── Wordmark (outlined Ubuntu Sans: Orvex Bold + ORM Regular) ───

WM_PATHS = re.findall(r'\sd="([^"]+)"', open(os.path.join(HERE, "wordmark.frag"), encoding="utf-8").read())
_b = [path_bounds(d) for d in WM_PATHS]
WM_BOX = (min(b[0] for b in _b), min(b[1] for b in _b), max(b[2] for b in _b), max(b[3] for b in _b))


def wordmark(s, tx, ty, ink):
    paths = "".join('<path d="%s"/>' % transform(d, s, tx, ty) for d in WM_PATHS)
    return '<g fill="%s">%s</g>' % (ink, paths)


def horizontal(mark_fill, ink):
    s = LOCK_SCALE
    sym = transform(symbol_path(MASTER), s, -ink_box(MASTER)[0] * s, C - C * s)
    sym_right = 2 * MASTER["R"] * s
    dx = sym_right + LOCK_GAP - WM_BOX[0]
    right = WM_BOX[2] + dx
    top, height = C - MASTER["R"] * s, 2 * MASTER["R"] * s
    body = mark(sym, mark_fill) + wordmark(1, dx, 0, ink)
    return doc(body, (0, top, math.ceil(right), height)), math.ceil(right) / height


def stacked(mark_fill, ink):
    sym = transform(symbol_path(MASTER), 1, 0, 0)
    t = STACK_WM_SCALE
    wm_w = (WM_BOX[2] - WM_BOX[0]) * t
    cap_top = C + MASTER["R"] + STACK_GAP
    tx = C - wm_w / 2 - WM_BOX[0] * t
    ty = cap_top - WM_BOX[1] * t
    x0, x1 = min(C - MASTER["R"], C - wm_w / 2), max(C + MASTER["R"], C + wm_w / 2)
    bottom = WM_BOX[3] * t + ty
    body = mark(sym, mark_fill) + wordmark(t, tx, ty, ink)
    vb = (math.floor(x0), C - MASTER["R"], math.ceil(x1) - math.floor(x0), math.ceil(bottom - (C - MASTER["R"])))
    return doc(body, vb), (2 * MASTER["R"]) / vb[2]


# ─── Masters ───

VARIANTS = [("black", BLACK), ("white", WHITE), ("green-light-bg", GREEN_LIGHT), ("green-dark-bg", GREEN_DARK),
            ("both-themes", GREEN_BOTH)]


def build_symbols():
    out = []
    for suffix, fill in VARIANTS:
        out.append(write("symbol/orvexorm-symbol-%s.svg" % suffix, symbol_svg(MASTER, fill)))
        out.append(write("symbol/orvexorm-symbol-small-%s.svg" % suffix,
                         symbol_svg(SMALL, fill, TITLE + " (petites tailles)")))
    out.append(write("symbol/orvexorm-symbol-on-tile.svg", tile_svg(MASTER, GREEN_DARK)))
    out.append(write("symbol/orvexorm-symbol-small-on-tile.svg", tile_svg(SMALL, GREEN_DARK)))
    return out


def build_lockups():
    out, ratios = [], {}
    for name, mf, ink in (("light", GREEN_LIGHT, INK_LIGHT), ("dark", GREEN_DARK, INK_DARK),
                          ("black", BLACK, BLACK), ("white", WHITE, WHITE)):
        svg_h, ratios["horizontal"] = horizontal(mf, ink)
        svg_s, ratios["stacked"] = stacked(mf, ink)
        out.append(write("lockup/orvexorm-horizontal-%s.svg" % name, svg_h))
        out.append(write("lockup/orvexorm-stacked-%s.svg" % name, svg_s))
    return out, ratios


def build_navbar():
    """Docusaurus navbar: shown at 28 CSS px, so the small cut (size rule <= 32 px)."""
    s = 64 * TILE_MARK / (2 * SMALL["R"])
    d = transform(symbol_path(SMALL), s, 32 - C * s, 32 - C * s)
    logo = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" width="64" height="64" role="img">'
            '<title>%s</title><rect width="64" height="64" rx="14" fill="%s"/><path fill="%s" fill-rule="evenodd" d="%s"/></svg>\n'
            % (TITLE, TILE, GREEN_DARK, d))
    return [write("icons/logo.svg", logo),
            write("icons/logo-symbol.svg", symbol_svg(SMALL, GREEN_BOTH, TITLE))]


# ─── Web icons (skill export_variants.py --web-icons, three passes) ───

# The docs site (docs/docusaurus.config.ts) is served under baseUrl '/orvexOrm/' and Docusaurus copies docs/static/
# to the site root, so every web icon goes to docs/static/img/ (next to the current favicon.ico and logo.svg) and is
# reached at /orvexOrm/img/<file>, in both locales (/orvexOrm/ and /orvexOrm/en/).
BASE_URL = "/orvexOrm/"
STATIC_DIR = "docs/static/img/"
ICON_URL = BASE_URL + "img/"
HEAD_TAGS = [
    ("link", dict(rel="icon", href=ICON_URL + "favicon.ico", sizes="16x16 32x32 48x48")),
    ("link", dict(rel="icon", href=ICON_URL + "favicon.svg", type="image/svg+xml")),
    ("link", dict(rel="apple-touch-icon", href=ICON_URL + "apple-touch-icon.png")),
    ("link", dict(rel="manifest", href=ICON_URL + "site.webmanifest")),
    ("meta", dict(name="theme-color", content=TILE)),
]


def head_html():
    return "\n".join("<%s %s>" % (tag, " ".join('%s="%s"' % kv for kv in attrs.items())) for tag, attrs in HEAD_TAGS)


def head_tags_ts():
    """docusaurus.config.ts: `favicon: 'img/favicon.ico'` already emits the .ico link; the rest goes to headTags."""
    rows = []
    for tag, attrs in HEAD_TAGS[1:]:
        body = ", ".join("%s: '%s'" % (k, v) for k, v in attrs.items())
        rows.append("    {tagName: '%s', attributes: {%s}}," % (tag, body))
    return "  headTags: [\n" + "\n".join(rows) + "\n  ],"


def manifest():
    # icon paths are relative to the manifest, so they resolve to /orvexOrm/img/ wherever the site is mounted
    return {
        "name": TITLE, "short_name": TITLE, "start_url": BASE_URL, "scope": BASE_URL, "display": "standalone",
        "theme_color": TILE, "background_color": TILE,
        "icons": [{"src": "icon-192.png", "sizes": "192x192", "type": "image/png"},
                  {"src": "icon-512.png", "sizes": "512x512", "type": "image/png"},
                  {"src": "maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"}],
    }


def export_variants(source, out_dir, extra):
    cmd = [sys.executable, "-I", os.path.join(SKILL_SCRIPTS, "export_variants.py"), source, "--out-dir", out_dir,
           "--title", TITLE, "--web-icons", "--only", "favicon"] + extra
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)


def build_web_icons():
    web = os.path.join(KIT, "icons", "web")
    os.makedirs(web, exist_ok=True)
    out = []
    # favicons: the tile fills the whole canvas (no transparent margin), symbol at TILE_MARK like icons/logo.svg;
    # 16 and 32 px use the small cut, whose grid then lands on whole pixels; 48 px uses the master
    small_tile = tile_svg(SMALL, GREEN_DARK)
    out.append(write("icons/web/favicon.svg", small_tile))
    for s, svg in ((16, small_tile), (32, small_tile), (48, tile_svg(MASTER, GREEN_DARK))):
        dst = os.path.join(web, "favicon-%d.png" % s)
        png(svg, s).save(dst)
        out.append(dst)
    with tempfile.TemporaryDirectory() as tmp:
        src = os.path.join(tmp, "master.svg")
        with open(src, "w", encoding="utf-8") as fh:
            fh.write(symbol_svg(MASTER, GREEN_DARK))
        os.makedirs(os.path.join(tmp, "out"))
        # touch / PWA icons: master on a full-bleed tile (the system rounds the corners itself)
        export_variants(src, os.path.join(tmp, "out"),
                        ["--icon-bg", TILE, "--icon-fg", "keep", "--icon-scale", str(ICON_MARK)])
        for name in ("apple-touch-icon.png", "icon-192.png", "icon-512.png", "maskable-512.png"):
            dst = os.path.join(web, name)
            shutil.copyfile(os.path.join(tmp, "out", name), dst)
            out.append(dst)
    ico = os.path.join(web, "favicon.ico")
    render_png.write_ico([os.path.join(web, "favicon-%d.png" % s) for s in (16, 32, 48)], ico)
    out.append(ico)
    out.append(write("icons/web/head-snippet.html",
                     "<!-- Site de documentation (baseUrl %s) : fichiers copiés dans %s -->\n%s\n"
                     % (BASE_URL, STATIC_DIR, head_html())))
    out.append(write("icons/web/site.webmanifest", json.dumps(manifest(), indent=2) + "\n"))
    return out


# ─── Contrast (WCAG 2.x) ───

def luminance(hexcol):
    rgb = [int(hexcol[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    lin = [v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def contrast(a, b):
    la, lb = sorted((luminance(a), luminance(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def fr(v):
    return ("%.2f" % v).replace(".", ",")


def contrast_table():
    bgs = LIGHT_BGS + DARK_BGS
    head = "| Couleur | " + " | ".join("`%s`" % b for b in bgs) + " |\n|---|" + "---|" * len(bgs) + "\n"
    rows = ""
    for col in (GREEN_LIGHT, GREEN_DARK, GREEN_BOTH, INK_LIGHT, INK_DARK):
        cells = []
        for b in bgs:
            r = contrast(col, b)
            cells.append(("**%s**" % fr(r)) if r < 3 else fr(r))
        rows += "| `%s` | %s |\n" % (col, " | ".join(cells))
    return head + rows


# ─── Presentation (overview sheets + board) ───

def font(size, bold=False):
    from PIL import ImageFont
    path = "/usr/share/fonts/truetype/ubuntu/UbuntuSans[wdth,wght].ttf"
    try:
        ft = ImageFont.truetype(path, size)
        ft.set_variation_by_axes([100, 700 if bold else 400])
        return ft
    except Exception:
        return ImageFont.load_default()


def pick(px, fill):
    return symbol_svg(SMALL if px <= SMALL_MAX_PX else MASTER, fill)


def overview_symbol(path):
    from PIL import Image, ImageDraw
    rows = [("Noir sur blanc", "#ffffff", BLACK), ("Blanc sur #0d1512", TILE, WHITE),
            ("#0a7c53 sur blanc", "#ffffff", GREEN_LIGHT), ("#34d399 sur #0d1512", TILE, GREEN_DARK)]
    H, W = 600, 2000
    sheet = Image.new("RGB", (W, H * len(rows)), "white")
    for i, (label, bg, fill) in enumerate(rows):
        row = Image.new("RGB", (W, H), bg)
        dr = ImageDraw.Draw(row)
        txt = "#17181a" if bg == "#ffffff" else "#ececee"
        row.paste(png(pick(512, fill), 512, bg=bg), (24, 24))
        x = 580
        for s in (64, 32, 16):
            row.paste(png(pick(s, fill), s, bg=bg), (x, 250))
            dr.text((x, 330), "%d px" % s, fill=txt, font=font(18))
            x += max(s, 50) + 24
        x += 20
        for s, z in ((64, 6), (32, 12), (16, 24)):
            im = png(pick(s, fill), s, bg=bg).resize((s * z, s * z), Image.NEAREST)
            row.paste(im, (x, 24))
            dr.text((x, 420), "%d px ×%d" % (s, z), fill=txt, font=font(18))
            x += im.width + 24
        dr.text((24, 556), label + " — 512 et 64 px : master ; 32 et 16 px : coupe petite taille", fill=txt,
                font=font(22, True))
        sheet.paste(row, (0, i * H))
    sheet.save(path)
    return path


def overview_files(path, specs):
    """Every listed SVG rendered on its background, with true-size and zoomed small renders."""
    from PIL import Image, ImageDraw
    rows = []
    for rel, bg in specs:
        t = open(os.path.join(KIT, rel), encoding="utf-8").read()
        vb = [float(v) for v in re.search(r'viewBox="([^"]+)"', t).group(1).split()]
        r = vb[2] / vb[3]
        im = Image.new("RGB", (1700, 230), bg)
        x = 16
        if r > 1.3:
            for w in (720, 300, 160):
                im.paste(png(t, w, round(w / r), bg=bg), (x, 16))
                x += w + 24
        else:
            h = 180
            im.paste(png(t, round(h * r), h, bg=bg), (x, 16))
            x += round(h * r) + 24
            for s in (64, 48, 32, 16):
                im.paste(png(t, round(s * r), s, bg=bg), (x, 70))
                x += round(s * r) + 14
            for s in (16, 32, 48):
                z = 180 // s
                im.paste(png(t, round(s * r), s, bg=bg).resize((round(s * r) * z, s * z), Image.NEAREST), (x, 16))
                x += round(s * r) * z + 14
        ImageDraw.Draw(im).text((16, 204), rel, fill="#ff3366", font=font(16))
        rows.append(im)
    sheet = Image.new("RGB", (1700, 230 * len(rows)), "white")
    for i, r in enumerate(rows):
        sheet.paste(r, (0, 230 * i))
    sheet.save(path)
    return path


def overview_icons(path):
    from PIL import Image, ImageDraw
    web = os.path.join(KIT, "icons", "web")
    sheet = Image.new("RGB", (1500, 640), "#f2f3f5")
    dr = ImageDraw.Draw(sheet)
    x = 20
    for name, z in (("favicon-16.png", 12), ("favicon-32.png", 6), ("favicon-48.png", 4)):
        im = Image.open(os.path.join(web, name)).convert("RGBA")
        sheet.paste(im, (x, 20), im)
        big = im.resize((im.width * z, im.height * z), Image.NEAREST)
        sheet.paste(big, (x, 80), big)
        dr.text((x, 290), name, fill="#17181a", font=font(18))
        x += big.width + 30
    for name in ("apple-touch-icon.png", "icon-192.png", "maskable-512.png"):
        im = Image.open(os.path.join(web, name)).convert("RGBA").resize((192, 192))
        sheet.paste(im, (x, 80), im)
        dr.text((x, 290), name, fill="#17181a", font=font(18))
        x += 222
    for i, bg in enumerate(("#ffffff", "#1b1b1d")):
        y = 360 + i * 130
        dr.rectangle((20, y, 1480, y + 110), fill=bg)
        nav = png(open(os.path.join(KIT, "icons", "logo.svg"), encoding="utf-8").read(), 28, bg=bg)
        sheet.paste(nav, (40, y + 41))
        sym = png(open(os.path.join(KIT, "icons", "logo-symbol.svg"), encoding="utf-8").read(), 28, bg=bg)
        sheet.paste(sym, (560, y + 41))
        col = "#17181a" if bg == "#ffffff" else "#ececee"
        dr.text((80, y + 44), "OrvexORM  (icons/logo.svg, 28 px)", fill=col, font=font(18, True))
        dr.text((600, y + 44), "OrvexORM  (icons/logo-symbol.svg, #0d9467, 28 px)", fill=col, font=font(18, True))
    sheet.save(path)
    return path


BOARD_FIXES = [
    ("<html lang='en'>", "<html lang='fr'>"),
    (">What we heard<", ">Ce que nous avons retenu<"),
    (">The brief<", ">La demande<"),
    (" · in use<", " · en situation<"),
    (">Next steps<", ">Prochaines étapes<"),
    (">GitHub README<", ">README GitHub<"),
    (">Website<", ">Site de documentation<"),
    (">Browser tab<", ">Onglet du navigateur<"),
    (">App icon<", ">Raccourci d'écran d'accueil (PWA)<"),
    (">Laptop sticker<", ">Autocollant<"),
    (">Terminal<", ">server.cfg et fxmanifest.lua<"),
    ("OrvexORM — Home", "OrvexORM — Documentation"),
    ("https://orvexorm.com", "fxstack-labs.github.io/orvexOrm/"),
]
# Lockup heights in the README and docs-site mockups: wide enough for the 140 px minimum (checked in build_board)
README_LOCK_H = 40
SITE_LOCK_H = 38
SITE_NAV_H = 56
BOARD_FIXES += [
    ('style="max-height:26px;max-width:180px"', 'style="height:%dpx;width:auto"' % README_LOCK_H),
    ('style="max-height:20px;max-width:110px"', 'style="height:%dpx;width:auto"' % SITE_LOCK_H),
    ('<div class="nav">', '<div class="nav" style="height:%dpx">' % SITE_NAV_H),
]
SIZE_ROW = re.compile(r'<img class="([^"]*)" src="[^"]+" style="height:(\d+)px">')
TERMINAL_TRUE = ('<div><span style="color:#6a9955"># server.cfg</span><br>ensure orvexorm<br>'
                 '<span style="color:#6a9955"># fxmanifest.lua</span><br>server_script<br>'
                 '&nbsp;\'@orvexorm/lib/import.lua\'</div>')
FORBIDDEN = ["1.0.0", "--version", "search \"error\"", "orvexorm.com", "@orvexorm ·", "Alex Morgan", "What we heard",
             "in use", "Final identity", "Browser tab", "Laptop sticker", "App icon", "Website<", "Discord",
             "Console FXServer", "nette à 16 px", "max-height:26px;max-width:180px", "max-height:20px;max-width:110px"]
SMALL_URIS = {}   # filled by build_board: data URIs of the small-cut files used below 33 px


def size_row(m):
    """Slide 3 size row: the small cut at <= 32 px, the master above (section 3 of the guidelines)."""
    px = int(m.group(2))
    if px > SMALL_MAX_PX or "tile" not in SMALL_URIS:
        return m.group(0)
    return '<img class="%s" src="%s" style="height:%dpx">' % (m.group(1), SMALL_URIS["tile"], px)


def board_fix(text):
    text = re.sub(r'<div>\$ orvexorm --version<br>.*?search "error"</div>', TERMINAL_TRUE, text, flags=re.S)
    for a, b in BOARD_FIXES:
        text = text.replace(a, b)
    return SIZE_ROW.sub(size_row, text)


def build_board():
    import presentation_board as pb
    base = os.path.join(KIT, "presentation", "board")
    os.makedirs(base, exist_ok=True)
    spec = {
        "brand": "OrvexORM",
        "tagline": "Un ORM Lua léger pour les serveurs FiveM",
        "deck_title": "identité finale",
        "brief": ("OrvexORM est une ressource Lua pour serveurs FiveM, côté serveur (version actuelle 1.3.0, "
                  "prochaine 2.0.0). L'ancien logo, un anneau vert et un point sur une tuile sombre, se lisait comme "
                  "un bouton radio. Le nouveau signe garde l'anneau, le disque et le vert, et y ajoute une idée "
                  "propre : des lignes de table."),
        "adjectives": ["fiable", "précis", "rapide", "structuré", "moderne"],
        "criteria": ("Une seule idée lisible d'un coup d'œil, en une couleur, sur fond clair comme sombre ; à 16 px, "
                     "une coupe calée sur la grille des pixels garde les deux fentes nettes ; loin des cylindres, "
                     "des éléphants et des engrenages de la catégorie."),
        "mockups": ["readme", "terminal", "website", "favicon-tab", "app-icon", "sticker"],
        "nav": ["Documentation", "GitHub"],
        "brand_color": GREEN_LIGHT,
        "tile_color": TILE,
        "greyscale": False,
        "final": True,
        "concepts": [{
            "name": "Hublot à lignes",
            "symbol": "../../symbol/orvexorm-symbol-green-light-bg.svg",
            "lockup": "../../lockup/orvexorm-horizontal-light.svg",
            "stacked": "../../lockup/orvexorm-stacked-light.svg",
            "avatar": "../../symbol/orvexorm-symbol-on-tile.svg",
            "symbol_on_tile": "../../symbol/orvexorm-symbol-green-dark-bg.svg",
            "symbol_on_dark": "../../symbol/orvexorm-symbol-green-dark-bg.svg",
            "lockup_on_dark": "../../lockup/orvexorm-horizontal-dark.svg",
            "stacked_on_dark": "../../lockup/orvexorm-stacked-dark.svg",
            "idea": ("L'anneau et le disque de l'ancien logo ; dans le disque, deux lignes de table, chacune ouverte "
                     "par sa clé ronde."),
            "rationale": [
                "Garde l'anneau vert et le disque central : la filiation avec l'ancien logo se voit tout de suite",
                "Chaque ligne commence par sa clé, puis sa valeur : un enregistrement et son identifiant",
                "Ligne longue en haut, courte en bas : on lit des données, ni un visage ni un S",
                "À 32 px et moins, une coupe dédiée : deux fentes épaisses, sans les clés",
            ],
        }],
        "recommendation": ("Vert #0a7c53 sur fond clair, #34d399 sur fond sombre, #0d9467 pour un fichier unique ; "
                           "tuile #0d1512 pour le favicon et les icônes."),
        "next_steps": [
            "Faire lire le symbole à 32 px par quelques personnes extérieures au projet",
            "Pour la 2.0.0, copier logo.svg, les favicons, les icônes et site.webmanifest dans docs/static/img/, "
            "puis déclarer les balises de head-snippet.html dans headTags",
            "Mettre à jour l'avatar GitHub",
            "Faire une recherche d'antériorité avant tout dépôt de marque",
        ],
    }
    spec_path = os.path.join(base, "presentation-spec.json")
    with open(spec_path, "w", encoding="utf-8") as fh:
        json.dump(spec, fh, ensure_ascii=False, indent=2)
    # favicon tab shows the mark at 16 px: use the small cut there (size rule)
    small_tile = pb.svglib.svg_data_uri(os.path.join(KIT, "symbol", "orvexorm-symbol-small-on-tile.svg"))
    small_dark = pb.svglib.svg_data_uri(os.path.join(KIT, "symbol", "orvexorm-symbol-small-green-dark-bg.svg"))
    SMALL_URIS.update(tile=small_tile)
    original_mock = pb.mock_html

    def mock(kind, c):
        if kind == "favicon-tab":
            c = dict(c, avatar=small_tile)
        text = original_mock(kind, c)
        if kind == "app-icon":   # the home-screen icon shows the symbol at 19 px: small cut there
            text = re.sub(r'src="[^"]+" (style="max-height:19px)', lambda m: 'src="%s" %s' % (small_dark, m.group(1)),
                          text)
        return board_fix(text)

    pb.mock_html = mock
    chrome = sorted(glob.glob(os.path.expanduser("~/.cache/ms-playwright/chromium-*/chrome-linux*/chrome")))
    if chrome:
        render_png.CHROME_CANDIDATES = [chrome[-1]] + list(render_png.CHROME_CANDIDATES)
    original_shot = render_png.screenshot_html

    def shot(html_path, out, w, h):
        text = board_fix(open(html_path, encoding="utf-8").read())
        with open(html_path, "w", encoding="utf-8") as fh:
            fh.write(text)
        return original_shot(html_path, out, w, h)

    render_png.screenshot_html = shot
    out_html = os.path.join(base, "presentation.html")
    slides = os.path.join(base, "slides")
    shutil.rmtree(slides, ignore_errors=True)
    argv = sys.argv
    sys.argv = ["presentation_board.py", spec_path, "-o", out_html, "--png-dir", slides]
    try:
        pb.main()
    finally:
        sys.argv = argv
    text = board_fix(open(out_html, encoding="utf-8").read())
    with open(out_html, "w", encoding="utf-8") as fh:
        fh.write(text)
    leftovers = [w for w in FORBIDDEN if w in text]
    if leftovers:
        raise SystemExit("board still contains: %s" % leftovers)
    return [spec_path, out_html] + sorted(glob.glob(os.path.join(slides, "*.png")))


# ─── Guidelines ───

def min_widths(ratios):
    min_h = math.ceil((SMALL_MAX_PX + 1) * ratios["horizontal"] / 10) * 10
    min_s = max(100, math.ceil((SMALL_MAX_PX + 1) / ratios["stacked"] / 10) * 10)   # wordmark legibility wins here
    return min_h, min_s


def check_mockup_lockups(ratios):
    """The README and docs-site mockups must respect the horizontal lockup minimum width."""
    min_h = min_widths(ratios)[0]
    widths = {name: h * ratios["horizontal"] for name, h in (("README", README_LOCK_H), ("site", SITE_LOCK_H))}
    small = {k: round(v) for k, v in widths.items() if v < min_h}
    if small:
        raise SystemExit("mockup lockups narrower than %d px: %s" % (min_h, small))
    return {k: round(v) for k, v in widths.items()}


def build_guidelines(ratios, margins):
    h_ratio = ratios["horizontal"]
    min_h, min_s = min_widths(ratios)
    text = GUIDELINES.format(
        R=MASTER["R"], w=MASTER["w"], g=MASTER["g"], disc=MASTER["R"] - MASTER["w"] - MASTER["g"],
        h=MASTER["h"], sep=MASTER["sep"], key_r=MASTER["key_r"], key_gap=MASTER["bar_x"] - MASTER["key_x"] - MASTER["key_r"],
        top=MASTER["top"] - MASTER["bar_x"], bottom=MASTER["bottom"] - MASTER["bar_x"], m_master=fr(margins["MASTER"]),
        grid=SMALL_GRID, cell=fr(CELL), s_w=SMALL_CELLS["w"], s_g=SMALL_CELLS["g"], s_h=SMALL_CELLS["h"],
        s_sep=SMALL_CELLS["sep"], s_top=SMALL_CELLS["top"] - SMALL_CELLS["left"],
        s_bottom=SMALL_CELLS["bottom"] - SMALL_CELLS["left"], m_small=fr(margins["SMALL"]),
        s_rows=SMALL_CELLS["h"] * 2 + SMALL_CELLS["sep"], s_disc=SMALL_GRID - 2 * (SMALL_CELLS["w"] + SMALL_CELLS["g"]),
        tile_px=round(16 * TILE_MARK),
        head=head_html(), head_ts=head_tags_ts(), static=STATIC_DIR, base_url=BASE_URL, icon_url=ICON_URL,
        X=X, x_pct=round(X / 248 * 100), lock_gap=LOCK_GAP, lock_pct=round(LOCK_SCALE * 100),
        stack_gap=STACK_GAP, min_h=min_h, min_s=min_s, small=SMALL_MAX_PX, big=SMALL_MAX_PX + 1,
        h_ratio=fr(h_ratio), contrast=contrast_table(), tile_pct=("%g" % (TILE_MARK * 100)).replace(".", ","),
        icon_pct=round(ICON_MARK * 100))
    return write("GUIDELINES.md", text)


GUIDELINES = """# OrvexORM — règles d'usage du logo

## 1. L'idée

**Hublot à lignes.** On garde l'anneau et le disque de l'ancien logo, et l'on découpe dans le disque deux lignes de table. Chaque ligne s'ouvre sur une clé ronde (l'identifiant), suivie de sa valeur. La ligne du haut est longue, celle du bas est courte.

## 2. Construction

Le symbole est dessiné sur un carré de 256 unités, centré en (128, 128). Il n'y a qu'un seul tracé, en `fill-rule="evenodd"`.

**Master (33 px et plus)**

- anneau : rayon extérieur {R}, trait de {w} ;
- espace blanc entre l'anneau et le disque : {g} ;
- disque : rayon {disc} ;
- deux lignes de {h} unités de haut, séparées de {sep}, remontées de 2 unités pour le centre optique ;
- clés : cercles de rayon {key_r}, alignés verticalement, placés à {key_gap} unités de leur barre ;
- barres : {top} unités de long en haut, {bottom} en bas, coins arrondis de 4 ;
- aucune découpe ne s'approche à moins de {m_master} unités du bord du disque (minimum fixé : 12).

**Coupe petite taille (32 px et moins)**

Elle est dessinée sur une grille de {grid} × {grid} cases posée sur le cercle du symbole (une case = {cell} unités). Sur la tuile de 16 px, le symbole mesure {tile_px} px : chaque case tombe sur un pixel entier ; sur la tuile de 32 px, sur deux pixels.

- anneau d'une case, espace blanc d'une case, disque de {s_disc} cases de diamètre ;
- deux fentes de {s_h} cases de haut, séparées de {s_sep}, sans les clés, centrées verticalement ({s_rows} cases en tout) ;
- fente du haut de {s_top} cases, fente du bas de {s_bottom}, alignées à gauche ;
- coins arrondis d'une demi-case ; marge minimale au bord du disque : {m_small} unités.

Les bords droits des fentes tombent sur les pixels : les fentes restent nettes à 16 et 32 px. Les cercles, eux, restent lissés : à 16 px, l'anneau et l'espace blanc d'un pixel paraissent un peu flous en diagonale. À 28 px (barre de navigation sur un écran standard), la grille ne tombe pas sur les pixels ; sur un écran haute densité (56 px réels), si. Le symbole seul, sans tuile, affiché à 16 px n'est pas calé non plus (son cercle y fait 15,5 px) : ses fentes y restent floues. À 16 px, préférer la tuile (`favicon.svg`, `symbol/orvexorm-symbol-small-on-tile.svg`).

## 3. Quel dessin à quelle taille

La taille est celle du symbole affiché (le cercle), en pixels CSS.

| Taille du symbole | Dessin | Fichiers |
|---|---|---|
| {small} px et moins | Coupe petite taille | `symbol/orvexorm-symbol-small-*.svg`, `symbol/orvexorm-symbol-small-on-tile.svg`, `icons/logo.svg`, `icons/logo-symbol.svg`, `favicon-16.png`, `favicon-32.png`, `favicon.svg` |
| De {big} à 127 px | Master | `symbol/orvexorm-symbol-*.svg`, `favicon-48.png`, lockups |
| 128 px et plus | Master | Mêmes fichiers. Les clés y sont bien visibles ; aucun dessin supplémentaire |

Les lockups contiennent toujours le master. Leur largeur minimale (section 5) garantit un symbole d'au moins {big} px : il n'y a donc jamais de lockup avec la coupe petite taille.

## 4. Fichiers

| Dossier | Contenu |
|---|---|
| `symbol/` | Master et coupe petite taille, chacun en noir, blanc, `#0a7c53` (fond clair), `#34d399` (fond sombre) et `#0d9467` (les deux thèmes) ; symbole `#34d399` sur tuile `#0d1512`, en master et en petite taille |
| `lockup/` | Horizontal et vertical, en `light`, `dark`, `black` et `white` |
| `icons/logo.svg` | Logo de la barre de navigation Docusaurus, 64 × 64, même format que l'actuel `docs/static/img/logo.svg` (tuile `rx="14"`) |
| `icons/logo-symbol.svg` | Symbole seul en `#0d9467`, lisible sur la barre claire et sur la barre sombre |
| `icons/web/` | `favicon.ico` (16, 32, 48), `favicon.svg`, `favicon-16/32/48.png`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`, `maskable-512.png`, `site.webmanifest`, `head-snippet.html` |
| `presentation/` | Planches de contrôle et présentation, produites en local par `build.py` et non versionnées. Ce ne sont pas des fichiers de production |
| `src/` | `build.py` régénère le kit à partir de `geom.py` et `wordmark.frag`, mais il lui faut aussi les scripts externes du skill logo-design (`render_png`, `export_variants.py`, `presentation_board`), absents du dépôt : sans eux, le kit ne se régénère pas depuis ce seul dépôt |

Les deux mots du logotype sont vectorisés : « Orvex » en Ubuntu Sans Bold, « ORM » en Ubuntu Sans Regular. Aucune police n'est nécessaire pour afficher les fichiers.

## 5. Lockups, zone de protection et tailles minimales

**X = l'anneau + l'espace blanc = {X} unités** sur le symbole de 256, soit environ {x_pct} % de son diamètre.

- Garder au moins X de vide autour du symbole seul comme autour des lockups.
- Lockup horizontal : le symbole y est à {lock_pct} % de sa taille de référence ; {lock_gap} unités séparent le symbole du « O » d'Orvex.
- Lockup vertical : {stack_gap} unités entre le bas du symbole et le haut des capitales.
- Ne jamais recomposer un lockup à la main : utiliser les fichiers fournis.

| Élément | Minimum | Pourquoi |
|---|---|---|
| Symbole seul | 16 px | Coupe petite taille jusqu'à {small} px |
| Lockup horizontal | {min_h} px de large | Le symbole y mesure alors au moins {big} px (rapport largeur/hauteur {h_ratio}) |
| Lockup vertical | {min_s} px de large | Le mot reste lisible ; le symbole y dépasse largement {big} px |

En dessous de ces largeurs, utiliser le symbole seul.

## 6. Couleurs

| Rôle | HEX | RVB |
|---|---|---|
| Vert sur fond clair (couleur primaire de la doc, thème clair) | `#0a7c53` | 10, 124, 83 |
| Vert sur fond sombre (couleur primaire de la doc, thème sombre) | `#34d399` | 52, 211, 153 |
| Vert pour un fichier unique sur les deux thèmes | `#0d9467` | 13, 148, 103 |
| Tuile | `#0d1512` | 13, 21, 18 |
| Logotype sur fond clair | `#17181a` | 23, 24, 26 |
| Logotype sur fond sombre | `#ececee` | 236, 236, 238 |
| Noir / blanc | `#000000` / `#ffffff` | — |

Contrastes WCAG, calculés par `build.py`. Un élément graphique doit atteindre au moins 3:1 ; les valeurs en gras sont en dessous.

{contrast}
- `#34d399` ne se pose jamais sur un fond clair.
- `#0a7c53` passe sur fond sombre mais y paraît terne : préférer `#34d399`.
- `#0d9467` sert seulement quand un même fichier doit tenir sur les deux thèmes (barre de navigation, favicon SVG sans tuile).

Le symbole reste toujours d'une seule couleur : l'anneau et le disque ne prennent jamais deux teintes différentes. Aucun dégradé, aucune ombre, aucun contour.

## 7. Fonds autorisés

- Blanc et blanc cassé : `#0a7c53`, ou noir.
- Fonds sombres (`#0b0c0e`, `#0d1512`, `#1b1b1d`) : `#34d399`, ou blanc.
- Tuile `#0d1512` aux coins arrondis (56 sur 256, soit 14 sur 64) : symbole `#34d399` à {tile_pct} % du côté ({tile_px} px sur 16) pour le favicon et la barre de navigation, à {icon_pct} % sur les icônes d'écran d'accueil. La tuile occupe tout le fichier, sans marge transparente.
- Photos et fonds chargés : uniquement sur la tuile.

## 8. À ne pas faire

- Prolonger une barre jusqu'à l'espace blanc ou jusqu'à l'anneau : on lit un G, un 6, un E ou un €.
- Inverser l'ordre des lignes (courte en haut) : l'ensemble tourne au visage.
- Décaler une clé par rapport à l'autre : les deux lignes forment alors un S ou un Z.
- Ajouter une troisième ligne : on retombe sur l'icône « menu ».
- Mettre les clés dans la coupe petite taille, ou retirer les clés du master.
- Déformer, faire pivoter ou retourner le symbole.
- Colorer l'anneau et le disque de deux couleurs différentes.
- Changer l'espace entre le symbole et le mot, ou recomposer le mot dans une autre police.

## 9. Fichiers web

Le site de documentation est servi sous `{base_url}` (`baseUrl` de `docs/docusaurus.config.ts`), et Docusaurus publie `docs/static/` à la racine du site. Tous les fichiers web vont donc dans `{static}`, à côté des actuels `favicon.ico` et `logo.svg`, et sont servis sous `{icon_url}`, pour les deux langues du site.

| Fichier du kit | Destination | Remarque |
|---|---|---|
| `icons/logo.svg` | `{static}logo.svg` | Remplace le fichier actuel ; `navbar.logo.src: 'img/logo.svg'` ne change pas |
| `icons/web/favicon.ico` | `{static}favicon.ico` | Remplace le fichier actuel ; `favicon: 'img/favicon.ico'` ne change pas |
| `icons/web/favicon.svg`, `apple-touch-icon.png`, `icon-192.png`, `icon-512.png`, `maskable-512.png`, `site.webmanifest` | `{static}` | Nouveaux fichiers |

`icons/web/head-snippet.html` donne les balises correspondantes, avec des chemins préfixés par `{base_url}` :

```html
{head}
```

Dans `docs/docusaurus.config.ts`, la ligne `favicon` produit déjà la première balise ; les autres s'ajoutent avec `headTags` :

```ts
{head_ts}
```

Dans `site.webmanifest`, les chemins des icônes sont relatifs au manifeste : ils pointent donc vers `{icon_url}`.

Dans `favicon.ico`, les images 16 et 32 px viennent de la coupe petite taille sur tuile, l'image 48 px du master sur tuile. `favicon.svg` est la coupe petite taille sur tuile, comme `icons/logo.svg`, car un onglet l'affiche en 16 ou 32 px. Les icônes 180, 192 et 512 px utilisent le master sur une tuile pleine (le système arrondit lui-même les coins) ; l'icône `maskable` garde le symbole dans la zone sûre.

Pour une barre de navigation sans tuile, utiliser `logo.src` avec `symbol/orvexorm-symbol-small-green-light-bg.svg` et `logo.srcDark` avec `symbol/orvexorm-symbol-small-green-dark-bg.svg`, copiés dans `{static}`, ou le fichier unique `icons/logo-symbol.svg`.

## 10. Police et licence

Le logotype est tracé avec **Ubuntu Sans** (Canonical, dessinée par Dalton Maag), à partir du fichier installé `UbuntuSans[wdth,wght].ttf`, version 1.006 (paquet `fonts-ubuntu`). Sa table de noms indique « Licensed under the Ubuntu Font Licence 1.0 » et renvoie à ubuntu.com/legal/font-licence.

Le texte complet de la licence UFL 1.0 a été relu dans `/usr/share/doc/fonts-ubuntu/copyright`. Le préambule dit que l'obligation de rester sous cette licence « does not require any document created using the fonts or their derivatives to be published under this licence, as long as the primary purpose of the document is not to be a vehicle for the distribution of the fonts ». La condition 4 dit la même chose : la licence « does not affect any document created using the Font Software ». Un logo dont les lettres sont vectorisées ne distribue aucun fichier de police : cet usage est donc permis par la licence.

Ce constat ne remplace pas l'avis d'un juriste. Le nom « Ubuntu » est une marque de Canonical : il ne doit pas apparaître dans le logo ni dans la communication du projet, ce qui est le cas ici. Une recherche d'antériorité reste à faire avant tout dépôt de marque du symbole.
"""


def main():
    margins = check_geometry()
    out = build_symbols()
    lock_files, ratios = build_lockups()
    out += lock_files + build_navbar() + build_web_icons()
    pres = os.path.join(KIT, "presentation")
    os.makedirs(pres, exist_ok=True)
    out.append(overview_symbol(os.path.join(pres, "overview-symbol.png")))
    out.append(overview_files(os.path.join(pres, "overview-lockups.png"), [
        ("lockup/orvexorm-horizontal-light.svg", "#ffffff"), ("lockup/orvexorm-horizontal-dark.svg", "#1b1b1d"),
        ("lockup/orvexorm-horizontal-black.svg", "#ffffff"), ("lockup/orvexorm-horizontal-white.svg", TILE),
        ("lockup/orvexorm-stacked-light.svg", "#ffffff"), ("lockup/orvexorm-stacked-dark.svg", "#1b1b1d"),
        ("lockup/orvexorm-stacked-black.svg", "#ffffff"), ("lockup/orvexorm-stacked-white.svg", TILE)]))
    out.append(overview_files(os.path.join(pres, "overview-symbols.png"),
                              [("symbol/orvexorm-symbol-%s.svg" % s, bg) for s, bg in (
                                  ("black", "#ffffff"), ("white", TILE), ("green-light-bg", "#ffffff"),
                                  ("green-dark-bg", "#1b1b1d"), ("both-themes", "#ffffff"), ("both-themes", "#1b1b1d"))]
                              + [("symbol/orvexorm-symbol-small-%s.svg" % s, bg) for s, bg in (
                                  ("black", "#ffffff"), ("white", TILE), ("green-light-bg", "#ffffff"),
                                  ("green-dark-bg", "#1b1b1d"), ("both-themes", "#ffffff"), ("both-themes", "#1b1b1d"))]
                              + [("symbol/orvexorm-symbol-on-tile.svg", "#ffffff"),
                                 ("symbol/orvexorm-symbol-small-on-tile.svg", "#ffffff")]))
    out.append(overview_icons(os.path.join(pres, "overview-icons.png")))
    mock_widths = check_mockup_lockups(ratios)
    out += build_board()
    out.append(build_guidelines(ratios, margins))
    print("wall margins:", margins, "ratios:", {k: round(v, 3) for k, v in ratios.items()},
          "mockup lockup widths (px):", mock_widths)
    print("\n".join(os.path.relpath(p, KIT) for p in out))


if __name__ == "__main__":
    main()
