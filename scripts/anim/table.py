#!/usr/bin/env python3
"""ab.sh's runs side by side: for each condition, a row per build with the mean of each measure over its runs and
its range, whatever analyzer the animation has (see measures.py). A `*` marks a range that doesn't overlap the first
build's: with a few runs each, anything else is within what two recordings of one build differ by. Name the same
build twice to see that noise: with three runs it stars one cell in ten, with two one in three, so one star alone
says nothing; several measures of one command moving together do. With --commands, the same per command of the
scenario, which is where to look when a change helps one kind of command and hurts another.

A measure a run doesn't have is left out of its build's mean, and the cell says how many runs it is of (`2/3`); `-`
where no run has it. It never counts as 0.

Usage: table.py <ab.sh out dir> [--commands] [--keys pjit,pstall,...]"""
import re
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import measures  # noqa: E402

# What is shown of analyze.py's measures unless --keys says otherwise: what the display showed.
KEYS = ["pjit", "pjitm", "pjits", "pstall", "pslip", "pfreeze", "ptorn", "pgap", "pbord", "pbjit", "pbhid", "plat", "pdur"]
RUN = re.compile(r"(.+)-([a-z]+)-(glide|instant)-(\d+)")


def collect(out):
    """{condition: {build: [a run's measures, or None]}} of an ab.sh or check.sh out directory, builds in the order
    their first runs were recorded in."""
    dirs = [d for d in sorted(out.iterdir()) if RUN.fullmatch(d.name) and (d / "trace.csv").exists()]
    with ProcessPoolExecutor(6) as pool:
        loaded = list(pool.map(measures.load, dirs))
    runs = {}
    for d, m in zip(dirs, loaded):
        name, profile, resize, _ = RUN.fullmatch(d.name).groups()
        runs.setdefault(f"{profile}:{resize}", {}).setdefault(name, []).append((d, m))
    return runs


def cell(values, first, runs):
    """A build's cell for one measure and whether it is clear of the first build's range."""
    found = measures.spread(values)
    if not found:
        return "-", False
    mean, low, high, n = found
    clear = first is not None and (low > first[2] or high < first[1])
    short = f" {n}/{runs}" if n < runs else ""
    return f"{mean:.1f} {low:.0f}-{high:.0f}{'*' if clear else ''}{short}", clear


def main():
    out = Path(sys.argv[1])
    asked = sys.argv[sys.argv.index("--keys") + 1].split(",") if "--keys" in sys.argv else None
    for condition, builds in collect(out).items():
        analyzer = next((m["analyzer"] for runs in builds.values() for _, m in runs if m), "analyze.py")
        every = list(dict.fromkeys(k for runs in builds.values() for _, m in runs if m for k in m["summary"]))
        keys = asked or ([k for k in KEYS if k in every] if analyzer == "analyze.py" else every)
        print(f"== {condition}  ({analyzer})")
        print(f"{'':24}{'runs':>5}" + "".join(f"{k:>16}" for k in keys))
        first = {}
        for name, runs in builds.items():
            summaries = [m["summary"] for _, m in runs if m]
            cells = []
            for k in keys:
                values = [s.get(k) for s in summaries]
                cells.append(cell(values, first.get(k), len(runs))[0])
                first.setdefault(k, measures.spread(values))
            print(f"{name[:24]:24}{len(runs):5d}" + "".join(f"{c:>16}" for c in cells))
        if "--commands" in sys.argv:
            per_command = {}
            for name, runs in builds.items():
                for _, m in runs:
                    for n, command, values in (m["commands"] if m else []):
                        per_command.setdefault((n, command), {}).setdefault(name, []).append(values)
            for (n, command), by_build in sorted(per_command.items()):
                print(f"  {command}")
                base = {}
                for name, rows in by_build.items():
                    command_keys = [k for k in keys if any(k in r for r in rows)]
                    cells = []
                    for k in command_keys:
                        values = [r.get(k) for r in rows]
                        cells.append(cell(values, base.get(k), len(rows))[0])
                        base.setdefault(k, measures.spread(values))
                    print(f"    {name[:20]:20}{len(rows):5d}" + "".join(f"{c:>16}" for c in cells))
        print()


if __name__ == "__main__":
    main()
