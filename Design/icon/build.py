#!/usr/bin/env python3
"""Draws the layers of Resources/Scuttle.icon, the Icon Composer package scripts/bundle.sh compiles.

One SVG per layer (motion, legs, body, window, face), all in one 1024 coordinate space so they register. The
hand-inked wobble is baked into the geometry: every outline is sampled and nudged by smooth noise, so the layers
are plain paths with no filters. Each layer comes in two inks: dark for the default appearance and light (-dark)
for the dark, clear and tinted ones. The background is not drawn here: it is the package's fill.

icon.json (groups, glass, shadows, fills) belongs to Icon Composer and is left alone once it exists;
icon.template.json is only what a fresh package starts from.

    python3 Design/icon/build.py
"""
import math, pathlib, re, random

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
INK, LIGHT, CORAL, CREAM = "#1d1b1a", "#f1ebdf", "#ef7457", "#fbf8f1"
STEP, AMP = 4.0, 3.2

# --- smooth 2-octave value noise -------------------------------------------------------------
_r = random.Random(7)
_G = [[(_r.random(), _r.random()) for _ in range(96)] for _ in range(96)]
def _vn(x, y, ch):
    xi, yi = math.floor(x), math.floor(y); fx, fy = x - xi, y - yi
    sx, sy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
    g = lambda i, j: _G[j % 96][i % 96][ch]
    a = g(xi, yi) + (g(xi + 1, yi) - g(xi, yi)) * sx
    b = g(xi, yi + 1) + (g(xi + 1, yi + 1) - g(xi, yi + 1)) * sx
    return a + (b - a) * sy
def wobble(p):
    x, y = p
    n = lambda ch: (_vn(x / 36, y / 36, ch) - .5) + .3 * (_vn(x / 17 + 31, y / 17 + 17, ch) - .5)
    return (x + AMP * 2 * n(0), y + AMP * 2 * n(1))

# --- sampling -------------------------------------------------------------------------------
def line(a, b):
    n = max(1, int(math.dist(a, b) / STEP))
    return [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(1, n + 1)]
def cubic(p0, p1, p2, p3):
    n = max(4, int((math.dist(p0, p1) + math.dist(p1, p2) + math.dist(p2, p3)) / STEP))
    out = []
    for i in range(1, n + 1):
        t = i / n; u = 1 - t
        out.append(tuple(u**3 * p0[k] + 3 * u * u * t * p1[k] + 3 * u * t * t * p2[k] + t**3 * p3[k] for k in (0, 1)))
    return out
def path(d):
    """Absolute M/L/C/Z only. Returns [(points, closed)]."""
    toks = re.findall(r"[MLCZ]|-?\d+\.?\d*", d); subs, pts, i, cmd = [], [], 0, None
    num = lambda: (float(toks[i]), float(toks[i + 1]))
    while i < len(toks):
        if toks[i] in "MLCZ":
            cmd = toks[i]; i += 1
            if cmd == "Z": subs.append((pts, True)); pts = []
            continue
        if cmd == "M":
            if pts: subs.append((pts, False))
            pts = [num()]; i += 2; cmd = "L"
        elif cmd == "L": pts += line(pts[-1], num()); i += 2
        elif cmd == "C":
            a = num(); i += 2; b = num(); i += 2; c = num(); i += 2; pts += cubic(pts[-1], a, b, c)
    if pts: subs.append((pts, False))
    return subs
def arc(cx, cy, r, a0, a1, closed):
    n = max(8, int(abs(a1 - a0) * r / STEP))
    return [([(cx + r * math.cos(a0 + (a1 - a0) * i / n), cy + r * math.sin(a0 + (a1 - a0) * i / n)) for i in range(n + (0 if closed and abs(a1 - a0) >= 2 * math.pi else 1))], closed)]
circle = lambda cx, cy, r: arc(cx, cy, r, 0, 2 * math.pi, True)
def rrect(x, y, w, h, r):
    k = r * .5523; X, Y = x + w, y + h
    return path(f"M{x+r} {y} L{X-r} {y} C{X-r+k} {y} {X} {y+r-k} {X} {y+r} L{X} {Y-r} C{X} {Y-r+k} {X-r+k} {Y} {X-r} {Y} "
                f"L{x+r} {Y} C{x+r-k} {Y} {x} {Y-r+k} {x} {Y-r} L{x} {y+r} C{x} {y+r-k} {x+r-k} {y} {x+r} {y} Z")

# --- artwork: (layer, geometry, fill, stroke, width).  stroke 'ink' follows the appearance; INK is fixed. ------
def xf(geo, deg=0, c=(0, 0), dx=0, dy=0, k=1.0):
    r = math.radians(deg); co, si = k * math.cos(r), k * math.sin(r)
    return [([(c[0] + (x - c[0]) * co - (y - c[1]) * si + dx, c[1] + (x - c[0]) * si + (y - c[1]) * co + dy) for x, y in pts], cl)
            for pts, cl in geo]

# The icon is d3-legs-swept. List more (d1-base, d2-wonky-eyes, d4-big-lean) to draw them all into
# build.noindex/icon-variants instead, to compare.
VARIANTS = ["d3-legs-swept"]

def art(v):
    A = []
    def add(layer, geo, fill="none", stroke="ink", w=18): A.append([layer, geo, fill, stroke, w])
    run = True
    dopey, swept, big = v == "d2-wonky-eyes", v == "d3-legs-swept", v == "d4-big-lean"

    if run:
        add("motion", path("M88 540 L184 540 M54 606 L172 606 M92 672 L178 672"), w=17)
        if not swept:
            add("motion", path("M112 872 C112 846 146 846 146 872 M168 900 C168 880 194 880 194 900"), w=13)   # dust
        if big:
            add("motion", path("M214 912 C214 896 236 896 236 912"), w=12)
    else:
        add("motion", path("M92 545 L182 545 M66 610 L172 610 M98 675 L176 675"), w=17)

    legs = (["M318 700 C250 712 206 748 178 804", "M350 728 C300 764 262 808 246 864", "M392 748 C360 794 338 838 334 890",
             "M706 700 C776 688 826 724 822 806", "M674 728 C736 730 772 776 764 862", "M632 748 C676 768 696 820 684 888"]
            if run and not swept else
            ["M318 700 C250 712 206 748 178 804", "M350 728 C300 764 262 808 246 864", "M392 748 C360 794 338 838 334 890",
             "M716 690 C732 740 730 790 714 838", "M674 728 C686 780 674 832 646 876", "M624 750 C624 800 602 852 566 892"]
            if swept else
            ["M318 700 C262 728 236 772 228 826", "M350 728 C312 780 300 830 302 878", "M392 748 C372 800 370 846 378 892",
             "M706 700 C762 728 788 772 796 826", "M674 728 C712 780 724 830 722 878", "M632 748 C652 800 654 846 646 892"])
    for d in legs: add("legs", path(d), w=21)

    # the window and the pincer holding it move together; `grip` is where the arm meets the pincer
    wdx, wdy, wrot = (-76, -30, -26) if big else (-70, -12, -20)   # the arm reaches out, away from the body
    grip = (251 + wdx, 444 + wdy)
    add("body", path(f"M300 596 C268 556 {grip[0] + 34} {grip[1] + 52} {grip[0]} {grip[1]}"), w=23)   # left arm
    add("body", path("M732 590 C790 552 818 494 810 428"), w=23)                  # right arm, up to the claw
    add("body", path("M760 432 C728 360 776 296 840 304 C896 312 912 378 880 420 C858 448 816 450 794 428 "
                     "C826 412 846 382 830 356 C808 384 784 404 760 432 Z"), CORAL)   # raised claw
    add("body", path("M212 598 C212 466 358 418 512 418 C666 418 812 466 812 598 C812 722 680 772 512 772 "
                     "C344 772 212 722 212 598 Z"), CORAL)                            # shell

    # a tall column, kept clear of the left eye
    W = [(rrect(142, 124, 196, 244, 18), CREAM, "ink", 18),
         (path("M158 182 L322 182"), "none", INK, 12),
         (circle(175, 154, 10), INK, None, 0), (circle(206, 154, 10), INK, None, 0),
         (xf(path("M251 448 C201 442 181 406 193 346 L225 342 C221 384 229 406 251 414 Z"), 0, (251, 448), k=1.25), CORAL, "ink", 18),
         (xf(path("M251 448 C301 442 321 406 309 346 L277 342 C281 384 273 406 251 414 Z"), 0, (251, 448), k=1.25), CORAL, "ink", 18)]
    for geo, fill, stroke, w in W:
        add("window", xf(geo, wrot, (251, 400), wdx, wdy), fill, stroke, w)

    if dopey:   # mismatched eyes on uneven stalks, pupils wandering apart, a gap in the grin
        add("face", path("M440 468 L432 322 M584 468 L610 356"), w=19)
        add("face", circle(430, 266, 72), CREAM, w=17)
        add("face", circle(616, 312, 54), CREAM, w=17)
        add("face", circle(404, 288, 21), INK, None)
        add("face", circle(634, 326, 19), INK, None)
        add("face", arc(616, 316, 56, math.pi, 2 * math.pi, True), CORAL, w=17)
        add("face", path("M572 316 L660 316"), "none", INK, 12)
    else:
        add("face", path("M440 468 L424 342 M584 468 L606 338"), w=19)                # eye stalks
        add("face", circle(420, 298, 62), CREAM, w=17)
        add("face", circle(612, 294, 62), CREAM, w=17)
        add("face", circle(402, 309, 22), INK, None)
        add("face", circle(594, 306, 22), INK, None)
        add("face", arc(612, 300, 64, math.pi, 2 * math.pi, True), CORAL, w=17)       # half-closed lid: the smirk
        add("face", path("M566 300 L658 300"), "none", INK, 12)                       # the lid's heavy edge, dark in every ink
    add("face", path("M380 590 C440 702 600 702 660 585 C590 620 450 622 380 590 Z"), INK, INK, 16)   # grin
    teeth = ["M415 604 L420 636 L455 638 L452 610", "M462 614 L465 648 L502 648 L500 616", "M510 617 L512 650 L548 648 L546 616",
             "M556 614 L558 645 L592 640 L588 610", "M598 606 L605 632 L630 622 L624 598"]
    add("face", path(" ".join(teeth)), CREAM, INK, 7)
    add("face", path("M350 560 C340 590 345 615 362 635 M690 555 C702 585 698 612 680 632"), "none", INK, 13)

    if run:     # the whole crab leans into the run
        for e in A:
            if e[0] != "motion": e[1] = xf(e[1], 10 if big else 5, (512, 640), 56, 30, .96)
    return A

LAYERS = ["motion", "legs", "body", "window", "face"]

def d_of(geo):
    out = []
    for pts, closed in geo:
        w = [wobble(p) for p in pts]
        out.append("M" + " L".join(f"{x:.1f} {y:.1f}" for x, y in w) + (" Z" if closed else ""))
    return " ".join(out)

def elements(A, layer, ink):
    out = []
    for l, geo, fill, stroke, w in A:
        if l != layer: continue
        s = ink if stroke == "ink" else stroke
        attr = f'fill="{fill}"' + (f' stroke="{s}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"' if s else "")
        out.append(f'  <path d="{d_of(geo)}" {attr}/>')
    return "\n".join(out)

HEAD = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n'

def main():
    for v in VARIANTS:
        A = art(v); pkg = ROOT / "Resources/Scuttle.icon" if len(VARIANTS) == 1 else ROOT / "build.noindex/icon-variants" / v / "Scuttle.icon"
        (pkg / "Assets").mkdir(parents=True, exist_ok=True)
        for layer in LAYERS:
            (pkg / "Assets" / f"{layer}.svg").write_text(HEAD + elements(A, layer, INK) + "\n</svg>\n")
            (pkg / "Assets" / f"{layer}-dark.svg").write_text(HEAD + elements(A, layer, LIGHT) + "\n</svg>\n")
        if not (pkg / "icon.json").exists():   # Icon Composer owns it once it exists
            (pkg / "icon.json").write_text((HERE / "icon.template.json").read_text())

if __name__ == "__main__":
    main()
