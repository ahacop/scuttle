#!/usr/bin/env python3
"""Whether a run can be counted at all. A run that recorded a permission prompt instead of the animation has
numbers like any other, so run.sh asks this of every run before anything measures it, and stops there.

    valid.py <run dir>            writes the reasons to `invalid.txt` in the run directory and exits 1, or removes
                                  the file and exits 0
    valid.py <run dir> --read     exits 1, printing them, if the run was found invalid

A run is not counted when

- a window that is none of the run's own was on screen over it for a quarter of a second or more, or was there
  when it began (animbench's intruders.csv): macOS asking for Screen Recording or anything else, an alert, another
  app's window. The workspaces a run uses are empty, so nothing else belongs there. A prompt nobody answers stays up
  for every run after it, which is why one there at the start counts too
- scuttle said it has no Screen Recording grant (`slide: ... needs Screen Recording` in its log during the run): it
  then switches workspaces instantly and the slide was never recorded
- there is no recording, or it is much shorter than the scenario: the recorder was refused, or stopped

Every analyzer and measures.py refuse a run with an `invalid.txt`, so it shows as `not measured`, never as numbers.
"""
import csv
import subprocess
import sys
from pathlib import Path

LINGERED = 0.25  # seconds on screen from which a window counts
SHORT = 0.8      # the share of the scenario's length under which a recording is too short


def intruders(run):
    try:
        rows = list(csv.DictReader((run / "intruders.csv").read_text().splitlines()))
    except OSError:
        return []
    found = []
    for r in rows:
        seconds = float(r["last"]) - float(r["first"])
        if r["at_start"] == "true" or seconds >= LINGERED:
            title = f" \"{r['name']}\"" if r["name"] else ""
            when = "was on screen when the run began" if r["at_start"] == "true" else f"came up during the run for {seconds:.1f} s"
            found.append(f"a window of {r['owner']}{title}, {float(r['width']):.0f} by {float(r['height']):.0f} at layer {r['layer']}, {when}")
    return found


def recording(run):
    """The recording against the scenario's length, from the first event to the last."""
    video = run / "screen.mp4"
    if not video.exists() or video.stat().st_size < 10_000:
        return ["there is no recording: the recorder was refused the screen, or never started"]
    try:
        times = [float(r["time"]) for r in csv.DictReader((run / "events.csv").read_text().splitlines())]
        probe = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(video)],
                               capture_output=True, text=True, timeout=30)
        seconds = float(probe.stdout.strip())
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return ["the recording could not be read"]
    if times and seconds < SHORT * (max(times) - min(times)):
        return [f"the recording is {seconds:.1f} s long and the scenario took {max(times) - min(times):.1f} s"]
    return []


def scuttle_grant(run):
    try:
        said = (run / "scuttle-said.log").read_text(errors="replace")
    except OSError:
        return []
    if "needs Screen Recording" in said:
        return ["scuttle has no Screen Recording grant, so it switched workspaces instantly instead of sliding "
                "(System Settings > Privacy & Security > Screen & System Audio Recording, then run this again)"]
    return []


def problems(run):
    return intruders(run) + scuttle_grant(run) + recording(run)


def invalid(run):
    """The reasons a run was found invalid, none if it was not."""
    try:
        return [line for line in (Path(run) / "invalid.txt").read_text().splitlines() if line]
    except OSError:
        return []


def refuse(run):
    """For an analyzer: exits 1, saying why, if the run was found invalid."""
    found = invalid(run)
    if found:
        sys.exit(f"{run}: not counted: " + "; ".join(found))


def main():
    run = Path(sys.argv[1])
    if "--read" in sys.argv:
        return refuse(run)
    found = problems(run)
    if not found:
        (run / "invalid.txt").unlink(missing_ok=True)
        return
    (run / "invalid.txt").write_text("\n".join(found) + "\n")
    for f in found:
        print(f"scripts/anim: this run is not counted: {f}", file=sys.stderr)
    sys.exit(1)


if __name__ == "__main__":
    main()
