#!/usr/bin/env python3
"""Mean and range of each measure across runs of one animation, whatever its analyzer (see measures.py). A measure
some runs don't have is said so: `2 of 3 runs`, and `not measured` where none has it.

Usage: compare.py <run dir>... [--json]"""
import json
import sys
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import measures  # noqa: E402


def fmt_of(key):
    return "{:.0%}" if key in ("stale", "bfar", "scuttle main_busy") else "{:.2f}" if key == "rough" or key.startswith("scuttle ") else "{:.1f}"


def main():
    runs = [Path(a) for a in sys.argv[1:] if not a.startswith("--")]
    with ProcessPoolExecutor(6) as pool:
        loaded = list(pool.map(measures.load, runs))
    unmeasured = [str(r) for r, m in zip(runs, loaded) if m is None]
    summaries = [m["summary"] for m in loaded if m]
    keys = list(dict.fromkeys(k for s in summaries for k in s))
    result = {}
    for k in keys:
        found = measures.spread(s.get(k) for s in summaries)
        result[k] = dict(mean=found[0], low=found[1], high=found[2], runs=found[3]) if found else None
    if "--json" in sys.argv:
        return print(json.dumps(dict(runs=len(runs), unmeasured=unmeasured, metrics=result), indent=1))
    print(f"{len(runs)} runs" + (f", {len(unmeasured)} not measured: {', '.join(unmeasured)}" if unmeasured else ""))
    for k, m in result.items():
        if m is None:
            print(f"  {k:24} {'-':>8}   not measured")
            continue
        f = fmt_of(k).format
        short = f"   {m['runs']} of {len(runs)} runs" if m["runs"] < len(runs) else ""
        print(f"  {k:24} {f(m['mean']):>8}   range {f(m['low'])}–{f(m['high'])}{short}")


if __name__ == "__main__":
    main()
