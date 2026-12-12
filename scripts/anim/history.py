#!/usr/bin/env python3
"""Each measure of each animation, release by release, from what history.sh recorded.

Every run is measured once with its animation's analyzer and the result kept beside it (`history.json` in the run's
directory; delete it, or pass --again, after changing an analyzer). Printed per animation: a row per measure, a
column per release, the median of its runs and their range. `noise` is the widest range any one release's runs
had, and `spread` how far apart the releases' medians are: a measure whose noise is as large as its spread says
nothing about the releases, and wants more runs or a better measure.

With --html <file>, the same as a page of small charts, one per measure: a dot at each release's median and a bar
over the range of its runs, greyed where the measure is noisy.

Usage: history.py <out dir of history.sh> [--json] [--html <file>] [--again]
"""
import json
import statistics
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

here = Path(__file__).parent
ANALYZERS = {"glide": "analyze.py", "more": "analyze.py", "swap": "analyze.py", "fullscreen": "switch.py",
             "slide": "slide.py", "slide-windows": "slide.py", "slide-more": "slide.py"}
# analyze.py's summary, less what says whether the recording could be read.
SKIPPED = {"pixels", "pborders"}


def version(tag):
    return tuple(int(p) for p in tag.lstrip("v").split("."))


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def measures(animation, data):
    """One number per measure for a run, from its analyzer's JSON."""
    if ANALYZERS[animation] == "analyze.py":
        result = {k: v for k, v in data["summary"].items() if k not in SKIPPED}
        result.update({f"scuttle {k}": v for k, v in (data.get("side") or {}).items() if isinstance(v, (int, float))})
        return result
    if ANALYZERS[animation] == "switch.py":
        return dict(wait=mean(r["wait"] for r in data), ms=mean(r["ms"] for r in data),
                    frames=mean(r["frames"] for r in data), cuts=sum(r["frames"] <= 1 for r in data))
    # slide.py: a switch another interrupted, the one after it and a window's move are not held to a clean slide.
    held = [r for r in data if not r["interrupted"] and not r["retarget"] and not r["moved"]]
    return dict(wait=mean(r["wait"] for r in data), ms=mean(r["ms"] for r in held),
                frames=mean(r["frames"] for r in held),
                cuts=sum(r["frames"] <= 1 for r in data if not r["interrupted"] and not r["retarget"]),
                flash=max((r["flash"] for r in held), default=0),
                bare=max((r["bare"] or 0 for r in held), default=0),
                seam=max((r["seam"] or 0 for r in held), default=0),
                pop=max((r["pop"] or 0 for r in held if not r["first"]), default=0),
                settle=mean(r["settle"] for r in held), stall=sum(r["stall"] for r in data),
                jolt=sum(len(r["jolt"]) for r in data),
                jolted=sum(bool(r["jolt"]) for r in data), switches=len(data))


def measure(animation, run, again):
    kept = run / "history.json"
    if kept.exists() and not again:
        return json.loads(kept.read_text())
    done = subprocess.run([sys.executable, str(here / ANALYZERS[animation]), str(run), "--json"],
                          capture_output=True, text=True)
    try:
        result = measures(animation, json.loads(done.stdout))
    except (json.JSONDecodeError, KeyError, TypeError) as error:
        print(f"{run}: not measured ({error}; {done.stderr.strip()[-200:]})", file=sys.stderr)
        return None
    kept.write_text(json.dumps(result))
    return result


def collect(out, again):
    """{animation: {measure: {tag: [a value per run]}}}"""
    jobs = [(d.name, run) for d in sorted(out.iterdir()) if d.name in ANALYZERS
            for run in sorted(d.iterdir()) if (run / "done").exists()]
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda job: measure(job[0], job[1], again), jobs))
    history = {}
    for (animation, run), result in zip(jobs, results):
        tag = run.name.rsplit("-", 1)[0]
        for k, v in (result or {}).items():
            if v is not None:
                history.setdefault(animation, {}).setdefault(k, {}).setdefault(tag, []).append(v)
    return history


def shown(v):
    return f"{v:.0f}" if abs(v) >= 100 else f"{v:.1f}" if abs(v) >= 10 or v == int(v) else f"{v:.2f}"


def panel(name, by_tag, tags):
    """One measure as an SVG: releases along it, a bar over each one's runs and a dot at their median."""
    w, h, left, top, bottom = 250, 120, 34, 8, 18
    values = [v for t in tags for v in by_tag.get(t, [])]
    low, high = min(values + [0]), max(values) or 1
    medians = [statistics.median(by_tag[t]) for t in tags if t in by_tag]
    noise = statistics.median(max(by_tag[t]) - min(by_tag[t]) for t in tags if t in by_tag)
    noisy = noise >= max(medians) - min(medians)

    def y(v):
        return top + (h - top - bottom) * (1 - (v - low) / (high - low))
    step = (w - left - 6) / len(tags)
    marks, line = [], []
    for i, t in enumerate(tags):
        x = left + step * (i + 0.5)
        if i % 2 == 0 or i == len(tags) - 1:
            marks.append(f'<text x="{x:.1f}" y="{h - 5}" text-anchor="middle">{t.lstrip("v")}</text>')
        if t not in by_tag:
            continue
        m = statistics.median(by_tag[t])
        line.append(f"{x:.1f},{y(m):.1f}")
        marks.append(f'<line class="range" x1="{x:.1f}" x2="{x:.1f}" y1="{y(min(by_tag[t])):.1f}" y2="{y(max(by_tag[t])):.1f}"/>'
                     f'<circle cx="{x:.1f}" cy="{y(m):.1f}" r="2.5"><title>{t}: {shown(m)} '
                     f'({shown(min(by_tag[t]))}–{shown(max(by_tag[t]))}, {len(by_tag[t])} runs)</title></circle>')
    return (f'<figure class="{"noisy" if noisy else ""}"><figcaption>{name}{" · noisy" if noisy else ""}</figcaption>'
            f'<svg viewBox="0 0 {w} {h}" width="{w}" height="{h}">'
            f'<line class="axis" x1="{left}" x2="{w - 4}" y1="{y(low):.1f}" y2="{y(low):.1f}"/>'
            f'<text x="{left - 4}" y="{y(high) + 4:.1f}" text-anchor="end">{shown(high)}</text>'
            f'<text x="{left - 4}" y="{y(low) + 3:.1f}" text-anchor="end">{shown(low)}</text>'
            f'<polyline points="{" ".join(line)}"/>{"".join(marks)}</svg></figure>')


def page(history):
    parts = ["""<!doctype html><meta charset="utf-8"><title>scuttle animation measures by release</title><style>
:root { color-scheme: light dark; --ink: #1c1c1e; --dim: #8a8a8e; --mark: #0a6cff; --bg: #fff; }
@media (prefers-color-scheme: dark) { :root { --ink: #eee; --dim: #8a8a8e; --mark: #5aa5ff; --bg: #1c1c1e; } }
body { font: 13px -apple-system, system-ui, sans-serif; color: var(--ink); background: var(--bg); margin: 24px; }
h2 { margin: 28px 0 4px; } p { max-width: 70em; color: var(--dim); margin: 4px 0 10px; }
section { display: flex; flex-wrap: wrap; gap: 6px 14px; } figure { margin: 0; }
figcaption { font-weight: 600; } svg text { font-size: 9px; fill: var(--dim); }
.axis { stroke: var(--dim); stroke-width: 0.5; } .range { stroke: var(--mark); stroke-width: 3; opacity: 0.35; }
circle { fill: var(--mark); } polyline { fill: none; stroke: var(--mark); stroke-width: 1; }
.noisy { opacity: 0.45; }
</style><h1>scuttle animation measures by release</h1>
<p>Each panel is one measure: a dot at the median of a release's runs, a bar over their range. Lower is better for
all but <b>hz</b>. A greyed panel is noisy: its runs of one release differ by as much as the releases do, so it
says nothing about them. Hover a dot for its numbers.</p>"""]
    for animation, by_measure in history.items():
        tags = sorted({t for by_tag in by_measure.values() for t in by_tag}, key=version)
        runs = max(len(v) for by_tag in by_measure.values() for v in by_tag.values())
        for title, mine in ((animation, False), (f"{animation}: what it cost scuttle itself", True)):
            panels = [panel(k.removeprefix("scuttle "), by_tag, tags) for k, by_tag in by_measure.items()
                      if k.startswith("scuttle ") == mine and any(v for vs in by_tag.values() for v in vs)]
            if panels:
                parts.append(f"<h2>{title}</h2><p>up to {runs} runs a release</p><section>{''.join(panels)}</section>")
    return "\n".join(parts)


def main():
    out = Path(sys.argv[1])
    history = collect(out, "--again" in sys.argv)
    if "--html" in sys.argv:
        target = Path(sys.argv[sys.argv.index("--html") + 1])
        target.write_text(page(history))
        return print(target)
    if "--json" in sys.argv:
        return print(json.dumps(history, indent=1))
    for animation, by_measure in history.items():
        tags = sorted({t for by_tag in by_measure.values() for t in by_tag}, key=version)
        print(f"== {animation}: median of each release's runs (lowest–highest)")
        print(f"{'':20}" + "".join(f"{t:>16}" for t in tags) + f"{'noise':>9}{'spread':>9}")
        for k, by_tag in by_measure.items():
            medians = [statistics.median(by_tag[t]) for t in tags if t in by_tag]
            noise = max(max(by_tag[t]) - min(by_tag[t]) for t in tags if t in by_tag)
            spread = max(medians) - min(medians)
            if not noise and not spread and not medians[0]:
                continue
            cells = "".join(f"{shown(statistics.median(by_tag[t])) + ' (' + shown(min(by_tag[t])) + '–' + shown(max(by_tag[t])) + ')':>16}"
                            if t in by_tag else f"{'-':>16}" for t in tags)
            print(f"{k:20}{cells}{shown(noise):>9}{shown(spread):>9}{'   noisy' if noise >= spread else ''}")
        print()


if __name__ == "__main__":
    main()
