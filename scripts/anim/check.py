#!/usr/bin/env python3
"""Compares runs of two builds and fails if the head build animates clearly worse than the base build.

Each measure is the median over each build's runs of analyze.py's summary. A measure fails when the head's is worse
than the base's by more than both a share of the base and a fixed amount: runs vary by more than either alone on a
busy Mac, and a measure near zero (torn frames) would otherwise fail on one frame. Some things must not happen at
all, whatever the base does (`ABSOLUTE`): a border piece in the corner of the screen is a bug, not a number.

A run's totals hide a change that helps one command and hurts another, so each command is compared too
(`COMMAND_LIMITS`). One command in one run is a few frames, so a command fails only when the head's median is worse
by more than its limit and no run of the head's was as good as any of the base's, with five runs or more of each:
three runs of one build against three more of it come out that way once in twenty, and a check asks it of some
five hundred commands and measures, where five runs do once in two hundred and fifty. With fewer runs such a command
is shown as `worse in every run` and does not fail.

A measure the head's recording could not be read for fails as `not measured`: it is not known to be no worse. One
the base has none of (a release whose borders the recording can't be read by) is only shown.

Usage: check.py --base <run dir>... --head <run dir>... [--shown <measure>,...] [--json]
       check.py --store <base.json> <head.json> [--base-session last]
--shown lists measures that are printed and fail nothing, for a scenario they were not written for.
--store compares what store.py keeps of two builds, entry by entry (`from_store`): the release's runs were made
once, on this setup, and are not recorded again. --base-session last takes only its latest session's.
"""
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from analyze import analyze, summary  # noqa: E402
import valid  # noqa: E402
from concurrent.futures import ProcessPoolExecutor  # noqa: E402

# measure: (higher is better, share of the base, fixed amount, format). With no share, a measure is only shown:
# bfar counts frames off by more than 4 points, so a border trailing by 5 points on every frame scores worse than
# one standing still and then jumping 300; the mean `border` is the one to hold.
LIMITS = {
    "torn": (False, 0.5, 3, "{:.0f}"),
    "stalls": (False, 0.25, 15, "{:.0f}"),
    "reversals": (False, 0.5, 2, "{:.0f}"),
    "hz": (True, 0.1, 3, "{:.1f}"),
    "ms": (False, 0.15, 25, "{:.0f}"),
    "stale": (False, 0.25, 0.05, "{:.0%}"),
    "border": (False, 0.25, 8, "{:.1f}"),
    "bfar": (False, None, None, "{:.0%}"),
    "bjit": (False, 0.25, 4, "{:.1f}"),
    "missing": (False, 0.5, 6, "{:.0f}"),
    # Read from the recording, as the display showed it: see pixels.py.
    "pjit": (False, 0.2, 1.5, "{:.1f}"),
    "pstall": (False, 0.25, 8, "{:.0f}"),
    "ptorn": (False, 0.5, 3, "{:.0f}"),
    "pbord": (False, 0.25, 4, "{:.1f}"),
    "pbjit": (False, 0.25, 3, "{:.1f}"),
    "pbhid": (False, 0.5, 6, "{:.0f}"),
    # How soon and for how long: a frame of latency is 17 ms. Stalls never made up for, and frames nothing moved on.
    "plat": (False, 0.25, 17, "{:.0f}"),
    "pdur": (False, 0.15, 25, "{:.0f}"),
    "pslip": (False, 0.5, 4, "{:.0f}"),
    "pfreeze": (False, 0.5, 4, "{:.0f}"),
}

# For one command: measure: (share of the base, fixed amount). See the rule above.
COMMAND_LIMITS = {
    "pjit": (0.3, 1.5),
    "pstall": (0.5, 3),
    "pslip": (0.5, 2),
    "pfreeze": (0.5, 2),
    "ptorn": (0.5, 2),
    "plat": (0.25, 17),
    "pdur": (0.15, 25),
}
COMMAND_RUNS = 5  # of each build, before a command can fail

# What must not happen at all, however the base build does: the most the head build may show of each.
ABSOLUTE = {
    "stray": (0, "a border piece somewhere its window never asked it to be"),
    "unsettled": (0, "a border piece off its window once the window has stopped"),
    "orphans": (0, "a border piece left on screen against no window"),
    "pstray": (0, "border colour in the menu bar or along the top of the screen"),
}
# Measures of the borders in the recording, which a build that draws them in your colours has none of.
RECORDED_BORDERS = {"pbord", "pbjit", "pbhid"}


def median(values):
    """The median, or None if any run has no value: two runs of three are not the three."""
    values = list(values)
    return None if not values or any(v is None for v in values) else statistics.median(values)


def medians(runs):
    """`runs`: run directories, the rows analyze.py made of each, or each one's summary (as store.py keeps it)."""
    summaries = [r if isinstance(r, dict) else summary(r if isinstance(r, list) else analyze(Path(r))) for r in runs]
    result = {k: median(s.get(k) for s in summaries) for k in list(LIMITS) + list(ABSOLUTE)}
    result["pborders"] = all(s["pborders"] for s in summaries)
    result["pixels"] = all(s["pixels"] for s in summaries)
    return result


def check(base, head, shown=()):
    """Each measure's base and head medians, how far worse the head may be, and whether it is. The measures named
    in `shown` are listed and fail nothing."""
    rows = []
    for k, (higher, share, fixed, fmt) in LIMITS.items():
        if k not in base or k not in head:
            continue
        if head[k] is None:
            rows.append(dict(measure=k, base=base[k], head=None, allowed=None, failed=True, fmt=fmt))
            continue
        if base[k] is None:
            rows.append(dict(measure=k, base=None, head=head[k], allowed=None, failed=False, fmt=fmt))
            continue
        allowed = None if share is None else max(abs(base[k]) * share, fixed)
        # Nothing to hold the head to where the base's recording shows no borders to read.
        if k in RECORDED_BORDERS and not (base.get("pborders", True) and head.get("pborders", True)):
            allowed = None
        worse = base[k] - head[k] if higher else head[k] - base[k]
        rows.append(dict(measure=k, base=base[k], head=head[k], allowed=allowed,
                         failed=allowed is not None and worse > allowed, fmt=fmt))
    for k, (most, _) in ABSOLUTE.items():
        if k in head:
            missing = head[k] is None
            rows.append(dict(measure=k, base=base.get(k, 0), head=head[k], allowed=None, most=most,
                             failed=missing or head[k] > most, fmt="{:.0f}"))
    for r in rows:
        if r["measure"] in shown:
            r.update(failed=False, allowed=None)
            r.pop("most", None)
    return rows


def check_commands(base_runs, head_runs):
    """`base_runs`, `head_runs`: analyze.py's rows of each run. A row for every command and measure where the
    head's median is over its limit: `failed` if no run of the head's was as good as any of the base's either."""
    found = []
    by_command = {}
    for side, runs in (("base", base_runs), ("head", head_runs)):
        for rows in runs:
            for n, row in enumerate(rows):
                by_command.setdefault((n, row["command"]), dict(base=[], head=[]))[side].append(row)
    for (n, command), sides in sorted(by_command.items()):
        if not sides["base"] or not sides["head"]:
            continue
        for k, (share, fixed) in COMMAND_LIMITS.items():
            # A run in which the command moved nothing on screen has no latency or duration to compare.
            base, head = ([r[k] for r in sides[side] if r.get(k) is not None] for side in ("base", "head"))
            if not base or not head:
                continue
            b, h = statistics.median(base), statistics.median(head)
            allowed = max(abs(b) * share, fixed)
            if h - b <= allowed:
                continue
            # With fewer than three runs of each, nothing is every run.
            clear = min(head) > max(base) and min(len(base), len(head)) >= 3
            found.append(dict(n=n, command=command, measure=k, base=b, head=h, allowed=allowed,
                              base_range=(min(base), max(base)), head_range=(min(head), max(head)), clear=clear,
                              failed=clear and min(len(base), len(head)) >= COMMAND_RUNS))
    return found


def split(argv):
    groups, current = {"--base": [], "--head": []}, None
    for a in argv:
        if a in groups:
            current = a
        elif a.startswith("--"):
            # Another option, such as --shown, and what follows it are not run directories.
            current = None
        elif current:
            groups[current].append(a)
    return groups["--base"], groups["--head"]


def report(rows, commands, base_count, head_count):
    """Prints a comparison and returns what failed in it."""
    print(f"{base_count} base runs, {head_count} head runs, medians")
    print(f"  {'':10} {'base':>8} {'head':>8} {'may be worse by':>16}")
    for r in rows:
        f = lambda v, r=r: "-" if v is None else r["fmt"].format(v)  # noqa: E731
        limit = "(not measured)" if r["head"] is None else f"(at most {r['most']})" if "most" in r \
            else "(shown only)" if r["allowed"] is None else f(r["allowed"])
        print(f"  {r['measure']:10} {f(r['base']):>8} {f(r['head']):>8} {limit:>16}"
              f"{'   NOT MEASURED' if r['head'] is None else '   WORSE' if r['failed'] else ''}")
    if commands:
        print("  by command, where the head's median is over its limit (lowest–highest of the runs):")
        for c in commands:
            print(f"  {c['n']:>3} {c['command'][:26]:26} {c['measure']:8} {c['base']:6.1f} ({c['base_range'][0]:.0f}–{c['base_range'][1]:.0f})"
                  f" -> {c['head']:6.1f} ({c['head_range'][0]:.0f}–{c['head_range'][1]:.0f})"
                  f"{'   WORSE' if c['failed'] else '   worse in every run' if c['clear'] else ''}")
    return [r["measure"] for r in rows if r["failed"]] + [f"{c['measure']} of {c['command']}" for c in commands if c["failed"]]


# Measures only shown for an animation, whatever they read: `more` has a floating window and the drags' placeholders
# on screen, which borders.py takes for border pieces (the 0.24 release reads stray 58 and orphans 2 there).
# Whether any of that is a border astray has not been looked into; `pstray`, read from the recording, is held.
SHOWN = {"more": ("stray", "orphans")}


def from_store(base_file, head_file, session=None):
    """The head's kept entries against the base's (store.py): each animation measured by analyze.py as two sets of
    runs are compared, a slide held to what slide.py fails, and an entry the base has and the head can't do a
    failure. `session`: which of the base's runs, as store.runs takes it. Returns what failed."""
    import store
    base, head = store.load(base_file), store.load(head_file)
    failed = []
    for label, kept in head["entries"].items():
        animation = label.split()[0]
        print(f"== {label}")
        was = base["entries"].get(label)
        was = was if was and was.get("scenario") == kept.get("scenario") and was["status"] == "recorded" else None
        if kept["status"] != "recorded":
            print(f"  not applicable to {head['version']}: {kept['reason']}")
            if was:
                failed.append(f"{label}: {base['version']} did it and this build can't")
            continue
        head_runs, base_runs = kept["runs"], store.runs(was, session) or store.runs(was)
        if kept["analyzer"] != "analyze.py":
            for k, v in sorted(kept["runs"][-1]["summary"].items()):
                values = [r["summary"].get(k) for r in base_runs]
                before = "-" if not values or any(x is None for x in values) else f"{statistics.median(values):.1f}"
                print(f"  {k:10} {before:>8} {'-' if v is None else f'{v:.1f}':>8}")
            for f in sorted({f for r in head_runs for f in r["failures"]}):
                print(f"  FAIL {f}")
                failed.append(f"{label}: {f}")
            continue
        if not base_runs:
            print(f"  nothing kept of {base['version']} to compare with: held to the fixed limits only")
        before = medians([store.gate_summary(r) for r in base_runs]) if base_runs else {k: None for k in LIMITS}
        rows = check(before, medians([store.gate_summary(r) for r in head_runs]), SHOWN.get(animation, ()))
        commands = check_commands([store.gate_rows(r) for r in base_runs], [store.gate_rows(r) for r in head_runs])
        failed += [f"{label}: {f}" for f in report(rows, commands, len(base_runs), len(head_runs))]
    for label, was in base["entries"].items():
        if label not in head["entries"] and was["status"] == "recorded":
            print(f"== {label}\n  not recorded for {head['version']}")
    return failed


def main():
    if "--store" in sys.argv:
        i = sys.argv.index("--store")
        session = sys.argv[sys.argv.index("--base-session") + 1] if "--base-session" in sys.argv else None
        failed = from_store(sys.argv[i + 1], sys.argv[i + 2], session)
        if failed:
            print("FAIL:\n  " + "\n  ".join(failed))
            sys.exit(1)
        return print("OK")
    base_runs, head_runs = split(sys.argv[1:])
    if not base_runs or not head_runs:
        sys.exit(__doc__)
    for r in base_runs + head_runs:
        valid.refuse(r)
    with ProcessPoolExecutor(6) as pool:
        analyzed = list(pool.map(analyze, [Path(r) for r in base_runs + head_runs]))
    base_rows, head_rows = analyzed[:len(base_runs)], analyzed[len(base_runs):]
    shown = sys.argv[sys.argv.index("--shown") + 1].split(",") if "--shown" in sys.argv else ()
    rows = check(medians(base_rows), medians(head_rows), shown)
    commands = check_commands(base_rows, head_rows)
    if "--json" in sys.argv:
        print(json.dumps(dict(measures=[{k: v for k, v in r.items() if k != "fmt"} for r in rows], commands=commands), indent=1))
        failed = [r["measure"] for r in rows if r["failed"]] + [f"{c['measure']} of {c['command']}" for c in commands if c["failed"]]
    else:
        failed = report(rows, commands, len(base_runs), len(head_runs))
    if failed:
        print(f"FAIL: worse {', '.join(failed)}")
        sys.exit(1)
    print("OK")


if __name__ == "__main__":
    main()
