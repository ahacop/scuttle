#!/usr/bin/env python3
"""A run's measures whatever analyzer its animation has, in one shape, so that compare.py, table.py, report.py and
history.py can put any two runs side by side:

    summary   {measure: number, or None where it could not be measured}, one number a run
    commands  [(n, command, {measure: number or None})], one entry per command the analyzer measures
    side      what scuttle logged about itself (analyze.py only), or None

The analyzer is the one the run's manifest names; a run from before manifests is told by its commands: `activate`
is switch.py's, a workspace switch slide.py's, anything else analyze.py's. A measure that is missing stays None all
the way to the table: a recording that could not be read is not a clean one.

Usage: measures.py <run dir>   (prints the above as JSON)
"""
import csv
import json
import subprocess
import sys
from pathlib import Path

here = Path(__file__).parent
sys.path.insert(0, str(here))
import analyze as glides  # noqa: E402
import valid  # noqa: E402

# analyze.py's summary, less what says whether the recording could be read.
# Goes up when what a measure means changes: the numbers kept of each release (store.py) are filed under it, and
# those of an earlier one are then not compared with but recorded again.
VERSION = 1

SKIPPED = {"pixels", "pborders"}
# The measures of which more is better. Every other one is better lower.
HIGHER = {"hz", "tick_hz", "scuttle tick_hz"}


def analyzer_of(run):
    try:
        named = json.loads((run / "manifest.json").read_text()).get("analyzer")
        if named:
            return named
    except (OSError, ValueError):
        pass
    try:
        commands = [r["command"] for r in csv.DictReader((run / "events.csv").read_text().splitlines())]
    except OSError:
        return "analyze.py"
    if any(c.startswith("activate ") for c in commands):
        return "switch.py"
    if any(c.startswith("workspace ") or (c.startswith("move-window-to-workspace ") and "--follow" in c) for c in commands):
        return "slide.py"
    return "analyze.py"


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def summarize(analyzer, data):
    """One number per measure for a run, from its analyzer's JSON."""
    if analyzer == "analyze.py":
        result = {k: v for k, v in data["summary"].items() if k not in SKIPPED}
        result.update({f"scuttle {k}": v for k, v in (data.get("side") or {}).items() if isinstance(v, (int, float))})
        return result
    if analyzer == "switch.py":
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


def numbers(row):
    """A command's measures: its numbers, and None where it has none. A list (the frames a menu bar stood
    sideways on) counts as its length."""
    found = {}
    for k, v in row.items():
        if k in ("n", "at", "command") or isinstance(v, (bool, str)):
            continue
        if k == "jolt":
            found[k] = len(v)
        elif v is None or isinstance(v, (int, float)):
            found[k] = v
    return found


FAILURES = {}


def analyzed(run, analyzer):
    """The analyzer's JSON for a run, or None, said on stderr, if it could not measure it."""
    if analyzer == "analyze.py":
        try:
            rows = glides.analyze(run)
            return dict(rows=rows, summary=glides.summary(rows), side=glides.scuttle_side(run))
        except (OSError, ValueError, KeyError, ZeroDivisionError) as error:
            print(f"{run}: not measured ({type(error).__name__}: {error})", file=sys.stderr)
            return None
    done = subprocess.run([sys.executable, str(here / analyzer), str(run), "--json"], capture_output=True, text=True)
    try:
        rows = json.loads(done.stdout)
        # What the analyzer holds the run to and it failed, said on stderr beside the JSON (slide.py).
        FAILURES[str(run)] = [line[5:] for line in done.stderr.splitlines() if line.startswith("FAIL ")]
        return rows
    except json.JSONDecodeError:
        print(f"{run}: not measured ({done.stderr.strip()[-200:]})", file=sys.stderr)
        return None


def load(run, analyzer=None):
    """The measures of a run, or None if its analyzer could not measure it."""
    run = Path(run)
    found = valid.invalid(run)
    if found:
        print(f"{run}: not counted: {'; '.join(found)}", file=sys.stderr)
        return None
    analyzer = analyzer or analyzer_of(run)
    data = analyzed(run, analyzer)
    if data is None:
        return None
    rows = data["rows"] if analyzer == "analyze.py" else data
    return dict(analyzer=analyzer, summary=summarize(analyzer, data),
                commands=[(r.get("n", n), r["command"], numbers(r)) for n, r in enumerate(rows)],
                side=data.get("side") if analyzer == "analyze.py" else None,
                flags={k: data["summary"][k] for k in SKIPPED if k in data["summary"]} if analyzer == "analyze.py" else {},
                failures=FAILURES.get(str(run), []),
                # slide.py's and switch.py's own rows, for what they read frame by frame.
                rows=[] if analyzer == "analyze.py" else rows)


def spread(values):
    """(mean, lowest, highest, how many) of the values there are; None if there are none."""
    values = [v for v in values if v is not None]
    return (sum(values) / len(values), min(values), max(values), len(values)) if values else None


if __name__ == "__main__":
    print(json.dumps(load(Path(sys.argv[1])), indent=1))
