"""OrvexORM symbol geometry (concept R1, "Hublot à lignes").

A ring O around a solid disc (the lineage of the old ring + dot). Two table rows are cut out of the disc:
each row is a round key (the identifier) followed by its value bar; the top row is long, the bottom one short.
All coordinates live on a 256-unit square centred on (128, 128). Paths use absolute M, L, A, C and Z only.
"""
import io
import math
import re

import cairosvg
from PIL import Image

C = 128.0


def f(v):
    return ("%.2f" % v).rstrip("0").rstrip(".")


# ─── Primitives ───

def circle(r, cx=C, cy=C):
    return "M%s %sA%s %s 0 1 0 %s %sA%s %s 0 1 0 %s %sZ" % (
        f(cx - r), f(cy), f(r), f(r), f(cx + r), f(cy), f(r), f(r), f(cx - r), f(cy))


def rrect(x0, y0, x1, y1, k):
    """Rounded rectangle with corner radius k."""
    return ("M%s %sL%s %sA%s %s 0 0 1 %s %sL%s %sA%s %s 0 0 1 %s %sL%s %sA%s %s 0 0 1 %s %sL%s %sA%s %s 0 0 1 %s %sZ"
            % (f(x0 + k), f(y0), f(x1 - k), f(y0), f(k), f(k), f(x1), f(y0 + k), f(x1), f(y1 - k), f(k), f(k),
               f(x1 - k), f(y1), f(x0 + k), f(y1), f(k), f(k), f(x0), f(y1 - k), f(x0), f(y0 + k), f(k), f(k),
               f(x0 + k), f(y0)))


# ─── Symbol ───

def disc_radius(p):
    return p["R"] - p["w"] - p["g"]


def row_boxes(p):
    """Two rows (top long, bottom short) centred on p['cy'], separated by p['sep']."""
    y_top = p["cy"] - p["sep"] / 2 - p["h"]
    y_bot = p["cy"] + p["sep"] / 2
    return [(y_top, y_top + p["h"], p["top"]), (y_bot, y_bot + p["h"], p["bottom"])]


def symbol_path(p):
    d = circle(p["R"]) + circle(p["R"] - p["w"]) + circle(disc_radius(p))
    for (y0, y1, x1) in row_boxes(p):
        if p.get("key_r"):
            d += circle(p["key_r"], p["key_x"], (y0 + y1) / 2)
        d += rrect(p["bar_x"], y0, x1, y1, p["k"])
    return d


def wall_margin(p):
    """Smallest distance between a cut-out and the edge of the disc."""
    disc, k, worst = disc_radius(p), p["k"], 1e9
    for (y0, y1, x1) in row_boxes(p):
        if p.get("key_r"):
            worst = min(worst, disc - (math.hypot(p["key_x"] - C, (y0 + y1) / 2 - C) + p["key_r"]))
        for cx in (p["bar_x"] + k, x1 - k):
            for cy in (y0 + k, y1 - k):
                worst = min(worst, disc - (math.hypot(cx - C, cy - C) + k))
    return worst


def ink_box(p):
    """Bounding box of the drawn symbol (the outer circle)."""
    return (C - p["R"], C - p["R"], C + p["R"], C + p["R"])


# ─── Path transform (bakes scale + translate into absolute coordinates) ───

_TOKEN = re.compile(r"[MLACZ]|-?\d*\.?\d+(?:e-?\d+)?")
_ARITY = {"M": 2, "L": 2, "C": 6, "A": 7, "Z": 0}


def transform(d, s=1.0, tx=0.0, ty=0.0):
    out, cmd, buf = [], None, []
    for tok in _TOKEN.findall(d):
        if tok in _ARITY:
            cmd = tok
            out.append(tok)
            if tok == "Z":
                continue
            buf = []
            continue
        buf.append(float(tok))
        if len(buf) == _ARITY[cmd]:
            if cmd == "A":
                rx, ry, rot, laf, sf, x, y = buf
                out.append("%s %s %s %d %d %s %s" % (f(rx * s), f(ry * s), f(rot), laf, sf, f(x * s + tx), f(y * s + ty)))
            else:
                pts = [f(v * s + (tx if i % 2 == 0 else ty)) for i, v in enumerate(buf)]
                out.append(" ".join(pts))
            buf = []
    text = ""
    for item in out:
        if item in _ARITY:
            text += item
        elif text and text[-1] not in _ARITY:
            text += " " + item
        else:
            text += item
    return text


def path_bounds(d):
    """Rough bounds from every coordinate pair of an M/L/C/Z path (control points included)."""
    nums = [float(v) for v in re.findall(r"-?\d*\.?\d+", d)]
    xs, ys = nums[0::2], nums[1::2]
    return min(xs), min(ys), max(xs), max(ys)


# ─── Rendering ───

def png(svgtext, w, h=None, bg=None):
    data = cairosvg.svg2png(bytestring=svgtext.encode(), output_width=w, output_height=h or w, background_color=bg)
    return Image.open(io.BytesIO(data)).convert("RGBA")
