#!/usr/bin/env python3
"""Two or more builds' runs of one animation as a page to look at: `report.html` in an ab.sh or check.sh out
directory. A measure only finds what someone thought to ask, so beside the numbers the page shows what happened.

For each condition:

- what was recorded: each build's bundle, version and binary hash, from the runs' manifests, and a warning where
  the builds were not recorded alike (another display, macOS, power source, scenario or harness) or a run was made
  on a busy Mac. Runs from before manifests say so
- the measures, a row each and a column per build: the mean of its runs and their range, as table.py prints them,
  marked where a build's range is clear of the first build's. A measure no run has reads `not measured`
- for each command, its measures, and for analyze.py's animations:
    - the path of the edge that travelled furthest, as the display showed it frame by frame (pixels.py's readings),
      every run of every build drawn over the others, and under it how far the edge moved on each frame: a stall is
      a frame at zero, a frame shown twice and caught up a zero and then a spike
    - sixteen frames of the recording from the command on, one build's strip under the other's so that a column
      is one moment: the first run of each build
  For slide.py's and switch.py's, the share of the screen covered or slid on each frame, and the frames those
  analyzers already lay out (`slide-<n>-*.png`, `switch-<n>-*.png`), build under build.

Usage: report.py <ab.sh or check.sh out dir> [--out <file>]   (default <out dir>/report.html)
"""
import html
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import analyze as glides  # noqa: E402
import measures  # noqa: E402
import table  # noqa: E402

FRAME_MS = 1000 / 60
STRIP = 16        # frames in a strip
SHOWN = 36        # frames of a command a curve shows at most
BUSY = 6.0        # a load average over which a run is said to have been recorded on a busy Mac: the recording
                  # before it leaves some 4 behind
MARKED = 3        # runs of each build before a range clear of the first build's is marked: two runs of one build
                  # against two more of it are clear of each other one time in three
# The builds' colours, in the order they were named: the first four slots of a palette checked for telling apart
# with and without colour vision, on a light and on a dark page. A fifth build and on share the last.
LIGHT = ["#257de0", "#f47230", "#00b894", "#f2a600"]
DARK = ["#338ced", "#e76624", "#00a888", "#d28e05"]
# What is shown of a command, by analyzer.
COMMAND_KEYS = {"analyze.py": ["pjit", "pstall", "pslip", "pfreeze", "ptorn", "plat", "pdur", "stalls", "ms"],
                "slide.py": ["wait", "ms", "frames", "flash", "bare", "seam", "pop", "settle", "stall", "jolt"],
                "switch.py": ["wait", "ms", "frames"]}


def esc(value):
    return html.escape(str(value))


def number(v):
    if v is None:
        return "–"
    return f"{v:.0f}" if abs(v) >= 100 or v == int(v) else f"{v:.1f}" if abs(v) >= 10 else f"{v:.2f}"


def manifest_of(run):
    try:
        return json.loads((run / "manifest.json").read_text())
    except (OSError, ValueError):
        return None


def recorded(builds):
    """What each build was recorded with, and what to be wary of: [(build, description)], [warnings]."""
    described, warnings, facts = [], [], {}
    for name, runs in builds.items():
        manifests = [m for m in (manifest_of(d) for d, _ in runs) if m]
        if not manifests:
            described.append((name, f"{len(runs)} runs, recorded before runs kept a manifest: the build is not known"))
            continue
        apps = {(m["app"].get("path"), m["app"].get("version"), m["app"].get("build"), m["app"].get("sha256")) for m in manifests}
        asked = manifests[0]["asked"]
        extra = " ".join(filter(None, [asked.get("app_env"), " ".join(f"{k}={v}" for k, v in asked.get("scuttle_env", {}).items())]))
        described.append((name, "; ".join(f"{p or 'unknown bundle'}, version {v} ({b}), binary {s}" for p, v, b, s in sorted(apps, key=str))
                          + (f"; with {extra}" if extra else "") + f"; {len(runs)} runs"))
        if len(apps) > 1:
            warnings.append(f"{name}'s runs are not all of one bundle")
        for m in manifests:
            for fact, value in (("display", json.dumps(m["display"], sort_keys=True)), ("macOS", m["mac"].get("build")),
                                ("power source", m["power"].get("source")), ("Low Power Mode", m["power"].get("low_power")),
                                ("scenario", m["scenario"].get("sha256")), ("harness commit", m["harness"].get("commit"))):
                facts.setdefault(fact, {}).setdefault(str(value), set()).add(name)
            if m["harness"].get("dirty"):
                facts.setdefault("harness with uncommitted changes", {}).setdefault("True", set()).add(name)
        busy = [f"{d.name} ({m['load']:.1f})" for (d, _), m in zip(runs, (manifest_of(d) for d, _ in runs)) if m and m["load"] > BUSY]
        if busy:
            warnings.append(f"recorded on a busy Mac (load average over {BUSY:.0f}): {', '.join(busy)}")
    for fact, values in facts.items():
        if fact == "harness with uncommitted changes":
            warnings.append(f"the harness had uncommitted changes when {', '.join(sorted(values['True']))} was recorded")
        elif len(values) > 1:
            warnings.append(f"the runs differ in {fact}: " + "; ".join(f"{v} for {', '.join(sorted(names))}" for v, names in values.items()))
    for name, runs in builds.items():
        unmeasured = [d.name for d, m in runs if m is None]
        if unmeasured:
            warnings.append(f"not measured, and left out of every number here: {', '.join(unmeasured)}")
    return described, warnings


def measure_table(builds, keys, rows_of):
    """A row per measure and a column per build. `rows_of(build)`: {measure: number or None} per run."""
    names = list(builds)
    head = "".join(f'<th><i class="s{min(i, 3)}"></i>{esc(n)}</th>' for i, n in enumerate(names))
    body = []
    for k in keys:
        first, cells = None, []
        for i, name in enumerate(names):
            values = [r.get(k) for r in rows_of(name)]
            found = measures.spread(values)
            if not found:
                cells.append('<td class="none">not measured</td>')
                continue
            mean, low, high, n = found
            clear = first is not None and (low > first[2] or high < first[1]) and min(n, first[3]) >= MARKED
            better = clear and ((mean > first[0]) == (k in measures.HIGHER))
            mark = f' <b>{"better" if better else "worse"}</b>' if clear else ""
            short = f" <small>{n} of {len(values)} runs</small>" if n < len(values) else ""
            cells.append(f"<td>{number(mean)} <small>{number(low)}–{number(high)}</small>{mark}{short}</td>")
            first = first or found
        body.append(f"<tr><th>{esc(k)}</th>{''.join(cells)}</tr>")
    return f'<table><tr><th></th>{head}</tr>{"".join(body)}</table>'


def plot(title, unit, series, colours, step_ms=FRAME_MS, start=0, low=None):
    """One panel: `series` is [(build index, run name, [a value or None per frame])], frames `step_ms` apart."""
    values = [v for _, _, ys in series for v in ys if v is not None]
    if not values:
        return ""
    w, h, left, right, top, bottom = 420, 150, 44, 8, 10, 20
    lo, hi = (min(values) if low is None else low), max(values)
    hi = hi if hi > lo else lo + 1
    count = max(len(ys) for _, _, ys in series)

    def x(k):
        return left + (w - left - right) * k / max(count - 1, 1)

    def y(v):
        return top + (h - top - bottom) * (1 - (v - lo) / (hi - lo))
    lines = []
    for build, _, ys in series:
        runs, current = [], []
        for k, v in enumerate(ys):
            if v is None:
                if current:
                    runs.append(current)
                current = []
            else:
                current.append(f"{x(k):.1f},{y(v):.1f}")
        if current:
            runs.append(current)
        lines += [f'<polyline class="s{min(build, 3)}" points="{" ".join(r)}"/>' for r in runs if len(r) > 1]
    ticks = []
    for ms in range(0, int((count - 1 + start) * step_ms) + 1, 100):
        k = ms / step_ms - start
        if 0 <= k <= count - 1:
            ticks.append(f'<line class="grid" x1="{x(k):.1f}" x2="{x(k):.1f}" y1="{top}" y2="{h - bottom}"/>'
                         f'<text x="{x(k):.1f}" y="{h - 6}" text-anchor="middle">{ms}</text>')
    data = json.dumps(dict(left=left, right=w - right, count=count, start=start, step=step_ms, unit=unit,
                           series=[[b, name, [None if v is None else round(v, 1) for v in ys]] for b, name, ys in series]))
    return (f'<figure class="plot"><figcaption>{esc(title)} <small>{esc(unit)}, by ms from the command</small></figcaption>'
            f'<svg viewBox="0 0 {w} {h}" width="{w}" height="{h}" data-plot="{esc(data)}">{"".join(ticks)}'
            f'<line class="axis" x1="{left}" x2="{w - right}" y1="{y(lo):.1f}" y2="{y(lo):.1f}"/>'
            f'<text x="{left - 5}" y="{y(hi) + 4:.1f}" text-anchor="end">{number(hi)}</text>'
            f'<text x="{left - 5}" y="{y(lo) + 3:.1f}" text-anchor="end">{number(lo)}</text>'
            f'{"".join(lines)}<line class="cross" y1="{top}" y2="{h - bottom}" x1="-9" x2="-9"/></svg></figure>')


class Glide:
    """A run of an analyze.py animation: its events and its recording's readings, matched to the trace."""

    def __init__(self, run):
        self.run = run
        self.events, trace, _, _ = glides.load(run)
        video = glides.recording(run, trace, sorted(trace))
        self.data, self.frame_of = video if video else (None, None)

    def window(self, n):
        """The frames of command n: from two before it to the next command, SHOWN at most."""
        first = self.frame_of(self.events[n][0])
        end = self.frame_of(self.events[n + 1][0]) if n + 1 < len(self.events) else len(self.data["frames"])
        return max(first - 2, 0), min(end, first + SHOWN, len(self.data["frames"]))

    def edge(self, n, label, side):
        first, last = self.window(n)
        width = self.data["width"]
        xs = [f["w"].get(label, [None, None])[side] for f in self.data["frames"][first:last]]
        return [x if x is not None and 1 < x < width - 1 else None for x in xs]

    def busiest(self, n):
        """The (label, side) whose edge travelled furthest on screen during command n, or None if none moved."""
        first, last = self.window(n)
        best = None
        for label in sorted({l for f in self.data["frames"][first:last] for l in f["w"]}):
            for side in (0, 1):
                xs = [x for x in self.edge(n, label, side) if x is not None]
                if len(xs) > 4 and max(xs) - min(xs) > 8 and (best is None or max(xs) - min(xs) > best[0]):
                    best = (max(xs) - min(xs), label, side)
        return best[1:] if best else None


def strips(glide, commands, target, name):
    """Sixteen frames of each of `commands` (their numbers) as one picture each, read in one pass over the
    recording: {n: file}. A command whose frames run into the next one's has none."""
    starts = {n: max(glide.frame_of(glide.events[n][0]), 0) for n in commands}
    kept, last = [], None
    for n in sorted(starts, key=starts.get):
        if last is not None and starts[n] < starts[last] + STRIP:
            kept.pop()
        kept.append(n)
        last = n
    if not kept:
        return {}
    target.mkdir(parents=True, exist_ok=True)
    select = "+".join(f"between(n,{starts[n]},{starts[n] + STRIP - 1})" for n in kept)
    done = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(glide.run / "screen.mp4"), "-vf",
                           f"select='{select}',scale=240:-1,tile={STRIP}x1", "-fps_mode", "passthrough",
                           str(target / f"{name}-%02d.png")], capture_output=True, text=True)
    if done.returncode:
        print(f"{glide.run}: no frames ({done.stderr.strip()[-200:]})", file=sys.stderr)
        return {}
    return {n: target / f"{name}-{i + 1:02d}.png" for i, n in enumerate(kept) if (target / f"{name}-{i + 1:02d}.png").exists()}


def film(rows, out, tall=False):
    """Pictures one under the other, a build each: [(build index, build, file or None)]. `tall`: an analyzer's own
    sheet of several rows of frames, shown at its width; else a strip of one row."""
    parts = []
    for i, name, picture in rows:
        if picture and picture.exists():
            link = esc(picture.relative_to(out))
            parts.append(f'<div><span><i class="s{min(i, 3)}"></i>{esc(name)}</span><a href="{link}"><img loading="lazy" src="{link}" alt="frames of {esc(name)}"></a></div>')
    return f'<div class="film{" tall" if tall else ""}">{"".join(parts)}</div>' if parts else ""


def glide_commands(builds, out, condition):
    """analyze.py's animations: per command, its measures, the busiest edge's path and the frames."""
    names = list(builds)
    with ThreadPoolExecutor(4) as pool:
        loaded = list(pool.map(lambda d: Glide(d), [d for runs in builds.values() for d, m in runs if m]))
    by_build, k = {}, 0
    for name, runs in builds.items():
        by_build[name] = [g for g in loaded[k:k + sum(1 for _, m in runs if m)] if g.data]
        k += sum(1 for _, m in runs if m)
    reference = next((g for name in names for g in by_build[name]), None)
    if reference is None:
        return '<p class="warn">No recording could be read, so there are no paths or frames to show.</p>'
    moving = [n for n in range(len(reference.events)) if reference.busiest(n)]
    firsts = [(i, name, by_build[name][0]) for i, name in enumerate(names) if by_build[name]]
    target = out / "report" / condition.replace(":", "-")
    with ThreadPoolExecutor(4) as pool:
        pictures = list(pool.map(lambda f: strips(f[2], [n for n in moving if n < len(f[2].events)], target, f[1]), firsts))
    parts = []
    for n in moving:
        command = reference.events[n][1]
        label, side = reference.busiest(n)
        paths, steps = [], []
        for i, name in enumerate(names):
            for g in by_build[name]:
                if n >= len(g.events) or g.events[n][1] != command:
                    continue
                xs = g.edge(n, label, side)
                paths.append((i, g.run.name, xs))
                steps.append((i, g.run.name, [None] + [None if None in (a, b) else abs(b - a) for a, b in zip(xs, xs[1:])]))
        rows = lambda name: [values for _, m in builds[name] if m for cn, _, values in m["commands"] if cn == n]  # noqa: E731
        parts.append(f'<section><h3>{n}. {esc(command)}</h3>'
                     + measure_table(builds, COMMAND_KEYS["analyze.py"], rows)
                     + '<div class="plots">'
                     + plot(f"{label}'s {'right' if side else 'left'} edge on screen", "points", paths, None, start=-2)
                     + plot("how far it moved on each frame", "points a frame", steps, None, start=-2, low=0)
                     + "</div>"
                     + film([(i, f"{name} ({g.run.name})", p.get(n)) for (i, name, g), p in zip(firsts, pictures)], out)
                     + "</section>")
    return "".join(parts)


def switch_commands(builds, out, analyzer):
    """slide.py's and switch.py's animations: per switch, its measures, the cover or slide per frame, the frames."""
    names = list(builds)
    key, title, unit = ("cover", "the test windows' cover", "% of their full cover") if analyzer == "slide.py" \
        else ("slide", "the full-screen window's left edge", "% of the screen's width")
    commands = {}
    for name in names:
        for d, m in builds[name]:
            for row in (m or {}).get("rows", []):
                commands.setdefault((row["n"], row["command"]), []).append((name, d, row))
    parts = []
    for (n, command), found in sorted(commands.items()):
        series = [(names.index(name), d.name, [float(v) for v in row.get(key) or []]) for name, d, row in found]
        rows = lambda name: [values for _, m in builds[name] if m for cn, _, values in m["commands"] if cn == n]  # noqa: E731
        pictures = []
        for i, name in enumerate(names):
            first = next(((d, row) for b, d, row in found if b == name), None)
            picture = next(iter(sorted(first[0].glob(f"{analyzer[:-3]}-{n}-*.png"))), None) if first else None
            pictures.append((i, f"{name} ({first[0].name})" if first else name, picture))
        parts.append(f"<section><h3>{n}. {esc(command)}</h3>" + measure_table(builds, COMMAND_KEYS[analyzer], rows)
                     + f'<div class="plots">{plot(title, unit, series, None, start=-1, low=0)}</div>' + film(pictures, out, tall=True) + "</section>")
    return "".join(parts)


STYLE = """
:root { color-scheme: light dark; --bg: #f9f9f9; --card: #fff; --ink: #191919; --dim: #666; --grid: #e7e7e7; --axis: #c2c2c2;
  --s0: %s; --s1: %s; --s2: %s; --s3: %s; --warn: #8a5a00; }
@media (prefers-color-scheme: dark) { :root { --bg: #0b0b0b; --card: #191919; --ink: #efefef; --dim: #9c9c9c; --grid: #303030;
  --axis: #474747; --s0: %s; --s1: %s; --s2: %s; --s3: %s; --warn: #e0b050; } }
body { font: 13px -apple-system, system-ui, sans-serif; color: var(--ink); background: var(--bg); margin: 24px; }
h1 { font-size: 20px; } h2 { margin: 36px 0 6px; font-size: 17px; } h3 { margin: 0 0 8px; font-size: 14px; }
p, li { max-width: 78em; color: var(--dim); } .warn { color: var(--warn); }
section { background: var(--card); border-radius: 8px; padding: 14px 16px; margin: 12px 0; overflow-x: auto; }
table { border-collapse: collapse; margin: 4px 0 10px; font-variant-numeric: tabular-nums; }
th, td { text-align: right; padding: 2px 12px 2px 0; white-space: nowrap; font-weight: 400; }
tr:first-child th { font-weight: 600; } tr th:first-child { text-align: left; color: var(--dim); }
td small, figcaption small { color: var(--dim); } td.none { color: var(--warn); } td b { font-weight: 600; }
i { display: inline-block; width: 10px; height: 10px; border-radius: 2px; margin-right: 5px; }
i.s0 { background: var(--s0); } i.s1 { background: var(--s1); } i.s2 { background: var(--s2); } i.s3 { background: var(--s3); }
.plots { display: flex; flex-wrap: wrap; gap: 6px 20px; } figure { margin: 0; } figcaption { font-weight: 600; margin-bottom: 2px; }
svg text { font-size: 10px; fill: var(--dim); } .grid { stroke: var(--grid); } .axis { stroke: var(--axis); }
polyline { fill: none; stroke-width: 2; stroke-linejoin: round; opacity: 0.85; }
polyline.s0 { stroke: var(--s0); } polyline.s1 { stroke: var(--s1); } polyline.s2 { stroke: var(--s2); } polyline.s3 { stroke: var(--s3); }
.cross { stroke: var(--dim); stroke-dasharray: 2 2; pointer-events: none; }
.film div { margin-top: 8px; } .film span { display: block; color: var(--dim); margin-bottom: 2px; }
.film img { display: block; height: 100px; } .film.tall img { height: auto; width: min(100%%, 1500px); }
#tip { position: fixed; display: none; background: var(--card); border: 1px solid var(--axis); border-radius: 6px; padding: 6px 8px;
  font-size: 12px; pointer-events: none; font-variant-numeric: tabular-nums; z-index: 2; }
#tip div { white-space: nowrap; }
""" % (*LIGHT, *DARK)

SCRIPT = """
const tip = document.getElementById('tip');
for (const svg of document.querySelectorAll('svg[data-plot]')) {
  const d = JSON.parse(svg.dataset.plot), cross = svg.querySelector('.cross');
  svg.addEventListener('mousemove', e => {
    const box = svg.getBoundingClientRect(), x = (e.clientX - box.left) * svg.viewBox.baseVal.width / box.width;
    const k = Math.round((x - d.left) / (d.right - d.left) * (d.count - 1));
    if (k < 0 || k >= d.count) { tip.style.display = 'none'; cross.setAttribute('x1', -9); cross.setAttribute('x2', -9); return; }
    const at = d.left + (d.right - d.left) * k / Math.max(d.count - 1, 1);
    cross.setAttribute('x1', at); cross.setAttribute('x2', at);
    tip.replaceChildren();
    const head = document.createElement('div');
    head.textContent = Math.round((k + d.start) * d.step) + ' ms, frame ' + (k + d.start);
    tip.append(head);
    for (const [build, name, ys] of d.series) {
      const row = document.createElement('div'), mark = document.createElement('i');
      mark.className = 's' + Math.min(build, 3);
      row.append(mark, name + ': ' + (ys[k] == null ? 'no reading' : ys[k] + ' ' + d.unit));
      tip.append(row);
    }
    tip.style.display = 'block';
    tip.style.left = Math.min(e.clientX + 14, innerWidth - tip.offsetWidth - 8) + 'px';
    tip.style.top = (e.clientY + 14) + 'px';
  });
  svg.addEventListener('mouseleave', () => { tip.style.display = 'none'; cross.setAttribute('x1', -9); cross.setAttribute('x2', -9); });
}
"""


def page(out):
    collected = table.collect(out)
    if not collected:
        sys.exit(f"{out}: no runs named <build>-<profile>-<glide|instant>-<n>, as ab.sh and check.sh name them")
    parts = [f'<!doctype html><meta charset="utf-8"><title>{esc(out.name)}: scuttle animations, build by build</title><style>{STYLE}</style>'
             f"<h1>{esc(out.name)}: scuttle animations, build by build</h1>"
             "<p>Each number is the mean of a build's runs with their lowest and highest. <b>better</b> and <b>worse</b> mark a build "
             "whose runs are all on one side of the first build's, where there are three runs or more of each. Two recordings of one "
             "build come out that way by chance for one measure in ten with three runs each and one in thirty-five with four, so "
             "believe several that agree, and name one build twice to see what chance looks like. Lower is better for every "
             "measure but hz. Hover a chart for each run's reading on a frame.</p>"]
    for condition, builds in collected.items():
        analyzer = next((m["analyzer"] for runs in builds.values() for _, m in runs if m), "analyze.py")
        described, warnings = recorded(builds)
        every = list(dict.fromkeys(k for runs in builds.values() for _, m in runs if m for k in m["summary"]))
        keys = [k for k in every if not k.startswith("scuttle ")]
        parts.append(f"<h2>{esc(condition)}</h2><section><h3>What was recorded</h3><ul>"
                     + "".join(f'<li><i class="s{min(i, 3)}"></i><b>{esc(n)}</b>: {esc(d)}</li>' for i, (n, d) in enumerate(described))
                     + "</ul>" + "".join(f'<p class="warn">Warning: {esc(w)}.</p>' for w in warnings) + "</section>")
        parts.append("<section><h3>The whole scenario</h3>"
                     + measure_table(builds, keys, lambda name: [m["summary"] for _, m in builds[name] if m]))
        mine = [k for k in every if k.startswith("scuttle ")]
        if mine:
            parts.append("<h3>What it cost scuttle itself</h3>"
                         + measure_table(builds, mine, lambda name: [m["summary"] for _, m in builds[name] if m]))
        parts.append("</section>")
        parts.append(glide_commands(builds, out, condition) if analyzer == "analyze.py" else switch_commands(builds, out, analyzer))
    parts.append(f'<div id="tip"></div><script>{SCRIPT}</script>')
    return "\n".join(parts)


def from_store(base_file, head_file, out):
    """A report per animation for check.sh, from what store.py keeps of two builds: the runs still on this Mac
    (a release's are made once, and may be gone or another Mac's) are linked side by side as ab.sh leaves them."""
    import store
    sides = (("base", store.load(base_file)), ("head", store.load(head_file)))
    made = {}
    for side, data in sides:
        for label, kept in data["entries"].items():
            animation, condition = label.split()
            for n, run in enumerate(store.runs(kept), 1):
                if store.run_dir(run):
                    folder = out / "runs" / animation
                    folder.mkdir(parents=True, exist_ok=True)
                    link = folder / f"{side}-{condition.replace(':', '-')}-{n}"
                    link.unlink(missing_ok=True)
                    link.symlink_to(store.run_dir(run))
                    made[animation] = folder
    for animation, folder in made.items():
        target = out / f"report-{animation}.html"
        target.write_text(page(folder))
        print(target)


def main():
    if "--store" in sys.argv:
        i = sys.argv.index("--store")
        return from_store(sys.argv[i + 1], sys.argv[i + 2], Path(sys.argv[i + 3]).resolve())
    out = Path(sys.argv[1]).resolve()
    target = Path(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv else out / "report.html"
    target.write_text(page(out))
    print(target)


if __name__ == "__main__":
    main()
