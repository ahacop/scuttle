#!/usr/bin/env python3
"""Records a build's benchmarks into the store (store.py): any release, or the build at hand. Run through record.sh,
which keeps the display awake and starts your scuttle again afterwards.

    record.sh v0.24                    the release, every entry of the plan it has too few runs of on this setup
    record.sh v0.12 slide swap         only these animations (under ideal:glide), or `glide:slow:glide` for one condition
    record.sh head --file <json>       build/scuttle.app, into a file of its own (check.sh does this)
    record.sh v0.24 --fresh            another session of runs beside those kept, as to see how much a day changes
    record.sh v0.24 --anchor           one run, kept nowhere, set against the release's kept runs: exit 3 if the
                                       Mac reads differently today than when they were made

Options: --runs N (default 3)  --app <scuttle.app> (default: the release, downloaded once into build/anim-baseline;
build/scuttle.app for `head`)  --as <name> (the version the file is kept under)  --file <json>

Before anything is recorded the build is asked whether the animation applies to it (store.applies): a command it
doesn't have, a setting it doesn't read. If not, the entry says so and why, and nothing is recorded; the same if it
answers one of the scenario's commands with an error in the first run. Entries that already have their runs, made
with the scenario as it is now, are left alone, so a session that stopped goes on where it was. A run a window got
in the way of (valid.py) is made again, twice at most; if a window is still in the way then, the session ends with
exit 76.

Every build runs with the harness's config alone (config.py from an empty one), not yours: a release reads its
config strictly, and the numbers of two builds only compare under the same settings.
"""
import os
import subprocess
import sys
import time
from pathlib import Path

here = Path(__file__).parent
sys.path.insert(0, str(here))
import animations  # noqa: E402
import check  # noqa: E402
import store  # noqa: E402

root = here.parent.parent
RETRIES = 2  # times a run that was not counted is made again before the session stops
GATE = ["ideal:glide", "ideal:instant", "slow:glide", "shared:glide", "grid:glide", "minimum:glide"]
# What a release is kept doing: what check.sh compares, and the switch to native full screen beside it.
PLAN = [("glide", c) for c in GATE] + [("more", "ideal:glide"), ("more", "ideal:instant")] \
    + [(a, "ideal:glide") for a in ("slide", "slide-windows", "slide-more", "fullscreen")]


def app_of(version, given):
    if given:
        return Path(given).resolve()
    if version == "head":
        return root / "build/scuttle.app"
    folder = root / "build/anim-baseline" / version
    if not (folder / "scuttle.app").is_dir():
        folder.mkdir(parents=True, exist_ok=True)
        subprocess.run(["gh", "release", "download", version, "-R", "ahacop/scuttle", "--pattern", "scuttle.app.zip",
                        "--dir", str(folder), "--clobber"], check=True)
        subprocess.run(["ditto", "-x", "-k", str(folder / "scuttle.app.zip"), str(folder)], check=True)
    return folder / "scuttle.app"


def entries(words):
    """`glide` (under ideal:glide), `glide:slow:glide`, or the plan without any."""
    if not words:
        return PLAN
    found = []
    for w in words:
        animation, _, condition = w.partition(":")
        animations.find(animation)
        found.append((animation, condition or "ideal:glide"))
    return found


def record(app, animation, condition, out, order):
    """One run. Its status: 0, 76 for a run that is not counted, anything else for one that failed."""
    a = animations.find(animation)
    profile, resize = condition.split(":")
    empty = out.parent / "base.toml"
    empty.parent.mkdir(parents=True, exist_ok=True)
    empty.write_text("")
    env = {k: v for k, v in os.environ.items() if k not in ("FULLSCREEN", "OTHER", "SCENARIO")}
    env.update(a["env"], APP=str(app), PROFILE=profile, RESIZE=resize, ANIMATION=animation, ANIM_ANALYZER=a["analyzer"],
               NO_ANALYZE="1", CONFIG_SET=" ".join(a["config"]), ANIM_BASE_CONFIG=str(empty), ANIM_ORDER=order,
               ANIM_BIN=str(root / "build/anim-bench/bin"))
    with open(f"{out}.log", "w") as log:
        status = subprocess.run([str(here / "run.sh"), str(out), a["scenario"]], env=env, stdout=log, stderr=subprocess.STDOUT).returncode
    if status:
        print(Path(f"{out}.log").read_text()[-1500:], file=sys.stderr)
    return status


def drifted(kept, summary):
    """The measures of today's run that lie outside what the kept runs span by more than the check allows a build
    to be worse: then the two days don't compare, whatever the build."""
    found = []
    for k, (_, share, fixed, fmt) in check.LIMITS.items():
        values = [r["summary"].get(k) for r in kept]
        if share is None or summary.get(k) is None or any(v is None for v in values):
            continue
        low, high = min(values), max(values)
        allowed = max(abs(check.median(values)) * share, fixed)
        if not low - allowed <= summary[k] <= high + allowed:
            found.append(f"{k} {fmt.format(summary[k])}, kept {fmt.format(low)} to {fmt.format(high)}")
    return found


def anchor(version, app, data, where):
    kept = store.runs(store.entry(data, "glide", "ideal:glide"))
    if not kept:
        print(f"nothing kept of {version} to set today against")
        return 3
    out = where / f"anchor-{time.strftime('%Y%m%d-%H%M%S')}"
    status = record(app, "glide", "ideal:glide", out, "anchor")
    if status:
        return status
    today = dict(version=version, setup=data["setup"], entries={})
    if not store.add(today, "glide", "ideal:glide", out, "anchor"):
        return 1
    found = drifted(kept, today["entries"]["glide ideal:glide"]["runs"][0]["summary"])
    if found:
        print(f"{version} reads differently today than in its kept runs: {'; '.join(found)}")
        return 3
    print(f"{version} reads today as in its {len(kept)} kept runs")
    return 0


def main():
    args = sys.argv[1:]
    options = {}
    for flag in ("--runs", "--app", "--as", "--file"):
        if flag in args:
            i = args.index(flag)
            options[flag] = args[i + 1]
            del args[i:i + 2]
    fresh, anchoring = "--fresh" in args, "--anchor" in args
    args = [a for a in args if a not in ("--fresh", "--anchor")]
    if not args or args[0].startswith("-"):
        sys.exit(__doc__)
    version, wanted = args[0], entries(args[1:])
    name = options.get("--as", version)
    runs = int(options.get("--runs", 3))
    app = app_of(version, options.get("--app"))
    file = Path(options["--file"]) if "--file" in options else store.path(name)
    data = store.load(file, name)
    if data["setup"] != store.setup():
        sys.exit(f"{file} was recorded on {store.key(data['setup'])}, and this is {store.key()}")
    where = root / "build/anim-bench" / store.key() / name
    if anchoring:
        sys.exit(anchor(version, app, data, where))
    session = time.strftime("%Y-%m-%dT%H:%M:%S")
    todo = []
    for animation, condition in wanted:
        label = store.name(animation, condition)
        kept = store.entry(data, animation, condition)
        if kept and kept["status"] != "recorded":
            print(f"{label}: not applicable to {name}: {kept['reason']}")
            continue
        have = 0 if fresh else len(store.runs(kept))
        if have >= runs:
            print(f"{label}: {have} runs kept")
            continue
        reason = store.applies(app, animation, condition)
        if reason:
            print(f"{label}: not applicable to {name}: {reason}")
            store.not_applicable(data, animation, condition, reason)
            store.save(file, data)
            continue
        if not kept:
            data["entries"].pop(label, None)
        todo.append((animation, condition, runs - have))
    # Round after round over every entry, so that what the Mac does in the meantime falls on all of them alike.
    for i in range(1, max((n for _, _, n in todo), default=0) + 1):
        for animation, condition, n in todo:
            label = store.name(animation, condition)
            if i > n or data["entries"].get(label, {}).get("status") == "not applicable":
                continue
            print(f"==> {time.strftime('%H:%M:%S')} {name}: {label}, run {i} of {n}", flush=True)
            out = where / f"{animation}-{condition.replace(':', '-')}-{session.replace(':', '')}-{i}"
            status = record(app, animation, condition, out, f"session {session}, round {i}")
            # A window that came up over a run, a notification say, is usually gone by the next: the run is made
            # again. One still there, as a prompt nobody answers is, stops the session.
            for again in range(1, RETRIES + 1):
                if status != 76:
                    break
                print(f"    not counted; making the run again ({again} of {RETRIES})", flush=True)
                time.sleep(8)
                out = out.with_name(f"{out.name}-again{again}")
                status = record(app, animation, condition, out, f"session {session}, round {i}, again")
            if status:
                sys.exit(status)
            reason = store.refused(out)
            if reason:
                print(f"{label}: not applicable to {name}: {reason}")
                store.not_applicable(data, animation, condition, reason)
            elif not store.add(data, animation, condition, out, session):
                sys.exit(f"{label}: the run could not be measured: {out}")
            store.save(file, data)
            time.sleep(1)
    store.save(file, data)
    print(f"==> {file}")


if __name__ == "__main__":
    main()
