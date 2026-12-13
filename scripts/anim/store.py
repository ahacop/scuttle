#!/usr/bin/env python3
"""The benchmarks kept of each release: `benchmarks/<setup>/<version>.json`, in git.

A release is recorded once on a setup and compared with from then on (record.py, check.sh), so cutting a release
records one build, not two. Numbers only compare where they were measured alike, so the setup is part of the path:
the Mac's model, its macOS, the main display's size, rate and scale, and the harness's own MEASURES (measures.py),
which goes up when what a measure means changes. On another setup there is no file yet, and the release is recorded
there. `setup.json` beside the files says what the folder's name stands for.

A file:
    version   the release's tag, or whatever name the build was recorded as
    setup     as setup.json
    entries   {"<animation> <profile>:<resize>": entry}
An entry is one animation under one condition:
    status    "recorded", or "not applicable" with `reason`: the build doesn't know a command of the scenario or a
              setting it needs (asked of the build itself before anything is recorded, see `applies`), or answered
              a command with an error
    scenario  the scenario file's hash: an entry recorded with another scenario is stale and is recorded again
    analyzer
    runs      each run's `summary` and `commands` (measures.py), `flags` and `failures`, with when, in which
              session, with which build and under what load it was made

Usage: store.py                      the setup's key and what is kept for it
       store.py show <version>       a release's entries: runs, sessions, medians
       store.py key                  the key alone
"""
import hashlib
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

here = Path(__file__).parent
sys.path.insert(0, str(here))
import animations  # noqa: E402
import manifest  # noqa: E402
import measures  # noqa: E402

# The words of a scenario that animbench does itself; every other line is a scuttle command.
HARNESS = {"sleep", "open", "close", "activate", "drag", "drop"}


def root():
    return Path(os.environ.get("ANIM_STORE") or here.parent.parent / "benchmarks")


def setup():
    """What the numbers depend on besides the build."""
    d = manifest.display()
    width, pixels = d.get("width") or 0, d.get("pixel_width") or 0
    return dict(model=manifest.out("sysctl", "-n", "hw.model"), macos=manifest.out("sw_vers", "-productVersion"),
                display=f"{pixels}x{d.get('pixel_height') or 0}", hz=round(d.get("hz") or 0),
                scale=round(pixels / width, 2) if width else 0, measures=measures.VERSION)


def key(s=None):
    s = s or setup()
    text = f"{s['model']}_macos-{s['macos']}_{s['display']}-{s['hz']}hz-{s['scale']:g}x_m{s['measures']}"
    return re.sub(r"[^A-Za-z0-9._-]", "-", text)


def path(version, s=None):
    return root() / key(s) / f"{version}.json"


def load(file, version=None):
    """A release's file, or an empty one for this setup."""
    try:
        return json.loads(Path(file).read_text())
    except OSError:
        return dict(version=version or Path(file).stem, setup=setup(), entries={})


def save(file, data):
    file = Path(file)
    file.parent.mkdir(parents=True, exist_ok=True)
    described = file.parent / "setup.json"
    if not described.exists():
        described.write_text(json.dumps(data["setup"], indent=1) + "\n")
    file.write_text(json.dumps(data, indent=1) + "\n")


def name(animation, condition):
    return f"{animation} {condition}"


def scenario_hash(animation):
    return hashlib.sha256(Path(animations.find(animation)["scenario"]).read_bytes()).hexdigest()[:16]


def entry(data, animation, condition):
    """The entry if it was made with the scenario as it is now, else None: a stale one is as good as none."""
    found = data["entries"].get(name(animation, condition))
    return found if found and found.get("scenario") == scenario_hash(animation) else None


def commands_of(scenario):
    """The scuttle commands a scenario sends, by their first word."""
    words = []
    for line in Path(scenario).read_text().splitlines():
        word = line.split()[0] if line.split() and not line.startswith("#") else None
        if word and word not in HARNESS and word not in words:
            words.append(word)
    return words


def applies(app, animation, condition):
    """Why a build can't be recorded doing an animation, or None if it can: asked of the build itself, with nothing
    on screen. Its `help` lists the commands it knows, and its `doctor` reads the config the run would give it."""
    a = animations.find(animation)
    binary = str(Path(app) / "Contents/MacOS/scuttle")
    try:
        said = subprocess.run([binary, "help"], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired) as error:
        return f"the build could not be asked what it knows ({error})"
    known = {m[1] for m in re.finditer(r"^  ([a-z][a-z-]*)", said, re.M)}
    missing = [c for c in commands_of(a["scenario"]) if c not in known]
    if missing:
        return f"it has no `{'`, `'.join(missing)}` command"
    with tempfile.TemporaryDirectory() as tmp:
        config, empty = Path(tmp) / "scuttle.toml", Path(tmp) / "base.toml"
        empty.write_text("")
        subprocess.run([sys.executable, str(here / "config.py"), str(config), f"animations.resize={condition.split(':')[1]}", *a["config"]],
                       env=dict(os.environ, ANIM_BASE_CONFIG=str(empty)), check=True)
        said = subprocess.run([binary, "doctor", "--config", str(config)], capture_output=True, text=True, timeout=30).stdout
    errors = [m[1] for m in re.finditer(r"^\s*error: (?:line \d+, )?(.*(?:unknown|invalid|expected).*)$", said, re.M)]
    if errors:
        return f"it doesn't read the config the run needs ({'; '.join(errors)})"
    return None


def refused(run):
    """The first command of a run that scuttle answered with an error, as "`command`: answer", or None."""
    import csv
    try:
        rows = list(csv.DictReader((Path(run) / "events.csv").read_text().splitlines()))
    except OSError:
        return None
    for r in rows:
        if (r.get("reply") or "").startswith("error"):
            return f"`{r['command']}` was answered with: {r['reply']}"
    return None


def not_applicable(data, animation, condition, reason):
    data["entries"][name(animation, condition)] = dict(
        status="not applicable", reason=reason, scenario=scenario_hash(animation),
        analyzer=animations.find(animation)["analyzer"])


def add(data, animation, condition, run, session):
    """Measures a run and appends it to its entry. False, with nothing kept, if it could not be measured."""
    run = Path(run)
    found = measures.load(run)
    if found is None:
        return False
    try:
        made = json.loads((run / "manifest.json").read_text())
    except (OSError, ValueError):
        made = {}
    kept = entry(data, animation, condition)
    if not kept or kept.get("status") != "recorded":
        kept = dict(status="recorded", scenario=scenario_hash(animation), analyzer=found["analyzer"], runs=[])
        data["entries"][name(animation, condition)] = kept
    kept["runs"].append(dict(
        time=made.get("time"), session=session, dir=kept_path(run),
        app={k: (made.get("app") or {}).get(k) for k in ("version", "build", "sha256", "signed")},
        load=made.get("load"), power=(made.get("power") or {}).get("source"),
        summary=found["summary"], flags=found.get("flags") or {}, failures=found.get("failures") or [],
        commands=[[n, command, numbers] for n, command, numbers in found["commands"]]))
    return True


def kept_path(run):
    """A run's folder as the file names it: from the repository's root where it is under it, since the file is in
    git and a home folder's name is nobody else's business."""
    top = here.parent.parent
    try:
        return str(Path(run).absolute().relative_to(top))
    except ValueError:
        return str(run)


def run_dir(run):
    """Where a kept run's recording is on this Mac, if it still is."""
    found = here.parent.parent / (run.get("dir") or "-")
    return found if run.get("dir") and found.is_dir() else None


def runs(kept, session=None):
    """An entry's runs: all of them, those of one session, or with "last" those of the latest."""
    found = (kept or {}).get("runs") or []
    if session == "last" and found:
        session = found[-1]["session"]
    return [r for r in found if session is None or r["session"] == session]


def gate_summary(run):
    """A stored run as check.py's medians take one: analyze.py's summary, its two flags back in."""
    return dict(run["summary"], **{k: run["flags"].get(k, True) for k in ("pixels", "pborders")})


def gate_rows(run):
    """A stored run's commands as check.py's check_commands takes them."""
    return [dict(numbers, command=command) for _, command, numbers in run["commands"]]


def show(data):
    print(f"{data['version']} on {key(data['setup'])}")
    for label, kept in data["entries"].items():
        if kept["status"] != "recorded":
            print(f"  {label:34} not applicable: {kept['reason']}")
            continue
        sessions = sorted({r["session"] for r in kept["runs"]})
        shown = []
        for k in ("pjit", "pstall", "plat", "ms", "wait", "flash", "seam", "pop"):
            values = [r["summary"].get(k) for r in kept["runs"]]
            if values and all(v is not None for v in values):
                shown.append(f"{k} {statistics.median(values):.1f}")
        print(f"  {label:34} {len(kept['runs'])} runs in {len(sessions)} session(s)  {'  '.join(shown[:5])}")


def main():
    if sys.argv[1:] == ["key"]:
        return print(key())
    if len(sys.argv) == 3 and sys.argv[1] == "show":
        return show(load(path(sys.argv[2])))
    folder = root() / key()
    print(f"{key()}\n{folder}")
    for file in sorted(folder.glob("*.json")) if folder.is_dir() else []:
        if file.name != "setup.json":
            data = load(file)
            recorded = sum(e["status"] == "recorded" for e in data["entries"].values())
            print(f"  {data['version']:12} {recorded} recorded, {len(data['entries']) - recorded} not applicable")


if __name__ == "__main__":
    main()
