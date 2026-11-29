#!/usr/bin/env python3
"""Measures what the display showed as scuttle slid between workspaces: the `workspace` lines of scenario-slide.txt,
between workspace 4, empty, and workspace 5, the test windows'.

Every frame of the recording is scaled down to 96 by 54 and read for the test windows' colours. For each switch, from
the frame the command fell in to 1.5 s later:

- wait: milliseconds from the command to the first frame that changed, looked for until the next command
- ms, frames: from that frame to the last one that changed, and how many changed. A cut is 1 frame
- cover: how much of the screen the test windows covered on each frame that changed, as a share of how much they
  cover once on their workspace. Arriving it should only grow and leaving only shrink
- flash: the most the cover went back against that, in the same share. The wallpaper showing for a frame before the
  windows came back read 100. Anything over FLASH is a failure
- top: the top edge of the windows on each frame, as a share of the screen's height: a slide counts evenly from one
  side to the other, a cut jumps

and `slide-<n>-<workspace>.png` in the run directory: the 24 frames from two before the first change, 6 by 4.

Usage: slide.py <run dir> [--json]. Exits 1 if any switch flashed, or if a switch other than the first to a
workspace cut.
"""
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import analyze  # noqa: E402

W, H = 96, 54
COLOURS = [(0xd8, 0x1b, 0x60), (0x00, 0xa6, 0x51), (0xff, 0x8f, 0x00)]  # run.sh's windows A, B and C
NEAR = 90        # how far, summed over red, green and blue, a pixel may be from a window's colour after compression
CHANGED = 0.004  # the share of the screen that must differ for a frame to count as changed
DIFFERS = 48     # how far apart, summed over the three channels, two pixels are when they differ
WINDOW = 1.5     # seconds after the command in which the switch is looked for
FLASH = 15       # the most the cover may go back, in percent of the full cover


def frames_of(run):
    """Every frame at a steady 60 a second, as (r, g, b) tuples row by row."""
    video = subprocess.run(["ffmpeg", "-v", "error", "-i", str(run / "screen.mp4"), "-vf", f"fps=60,scale={W}:{H}",
                            "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    size = W * H * 3
    return [[tuple(video[i + 3 * p:i + 3 * p + 3]) for p in range(W * H)] for i in range(0, len(video) - size + 1, size)]


def is_window(pixel):
    return any(sum(abs(a - b) for a, b in zip(pixel, c)) < NEAR for c in COLOURS)


def cover(frame):
    """The share of the screen the test windows cover, and their top edge as a share of the height (None if absent)."""
    rows = [sum(is_window(frame[y * W + x]) for x in range(W)) for y in range(H)]
    top = next((y for y, n in enumerate(rows) if n > W // 10), None)
    return sum(rows) / (W * H), None if top is None else top / H


def differing(a, b):
    return sum(sum(abs(x - y) for x, y in zip(p, q)) > DIFFERS for p, q in zip(a, b)) / (W * H)


def measure(frames, first, end, full, fps=60):
    """`first`: the frame the command fell in; `end`: the next command's, where this switch's frames stop; `full`:
    the cover on the windows' workspace."""
    last = min(first + int(WINDOW * fps), end - 1, len(frames) - 1)
    changed = [k for k in range(first + 1, last + 1) if differing(frames[k - 1], frames[k]) > CHANGED]
    if not changed:
        return None
    span = range(changed[0] - 1, changed[-1] + 1)
    readings = [cover(frames[k]) for k in span]
    shares = [round(100 * c / full) if full else 0 for c, _ in readings]
    arriving = shares[-1] > shares[0]
    # The most the cover went back against the way it was going.
    flash, best = 0, shares[0]
    for s in shares:
        best = max(best, s) if arriving else min(best, s)
        flash = max(flash, best - s if arriving else s - best)
    return dict(wait=round((changed[0] - first) * 1000 / fps), ms=round((changed[-1] - changed[0] + 1) * 1000 / fps),
                frames=len(changed), cover=shares, flash=flash, arriving=arriving,
                top=[None if t is None else round(100 * t) for _, t in readings], at=changed[0])


def main():
    run = Path(sys.argv[1])
    events, trace, _, _ = analyze.load(run)
    video = analyze.recording(run, trace, sorted(trace))
    if not video:
        sys.exit("no recording to read, or it could not be matched to the trace")
    frames = frames_of(run)
    # The windows' full cover: on their workspace, before the first switch away.
    switches = [(n, t0, c) for n, (t0, c) in enumerate(events) if c.startswith("workspace ")]
    if not switches:
        sys.exit("no `workspace` lines in the scenario")
    full = cover(frames[max(video[1](switches[0][1]), 0)])[0]
    rows, seen, failed = [], set(), []
    starts = [max(video[1](t0), 0) for _, t0, _ in switches] + [len(frames)]
    for i, (n, t0, command) in enumerate(switches):
        target = command.split()[1]
        row = measure(frames, starts[i], starts[i + 1], full) or dict(wait=None, ms=0, frames=0, cover=[], flash=0,
                                                                     arriving=None, top=[], at=None)
        # The first switch to a workspace cuts: scuttle has no image of it yet.
        row.update(n=n, command=command, first=target not in seen)
        seen.add(target)
        rows.append(row)
        if row["flash"] > FLASH:
            failed.append(f"{command} (switch {n}) flashed: the cover went back {row['flash']}% of the way")
        if not row["first"] and row["frames"] <= 1:
            failed.append(f"{command} (switch {n}) cut instead of sliding")
        if row["at"] is not None:
            out = run / f"slide-{n}-{target}.png"
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(run / "screen.mp4"), "-vf",
                            f"fps=60,select='between(n,{row['at'] - 2},{row['at'] + 21})',scale=640:-1,tile=6x4",
                            "-frames:v", "1", str(out)], check=True)
    if "--json" in sys.argv:
        print(json.dumps(rows))
    else:
        print(f"{'command':<14}{'wait':>6}{'ms':>6}{'frames':>8}{'flash':>7}  cover (% of the windows' full cover) / top (% of the height)")
        for r in rows:
            wait = "-" if r["wait"] is None else r["wait"]
            note = "  (first visit)" if r["first"] else ""
            print(f"{r['command']:<14}{wait:>6}{r['ms']:>6}{r['frames']:>8}{r['flash']:>7}  {' '.join(map(str, r['cover']))}{note}")
            print(f"{'':<41}  {' '.join('-' if t is None else str(t) for t in r['top'])}")
        for f in failed:
            print(f"FAIL {f}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
