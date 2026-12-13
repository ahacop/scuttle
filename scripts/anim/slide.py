#!/usr/bin/env python3
"""Measures what the display showed as scuttle slid between workspaces: the `workspace` and `move-window-to-workspace
--follow` lines of scenario-slide.txt and scenario-slide-more.txt, between the test windows' workspace 5 and others.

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
- bare: with windows on both workspaces (run.sh's `OTHER`), the most of the screen that showed neither's on any
  frame, in percent of what windows cover at rest: the wallpaper where a window should be. The black between the
  two workspaces reads 3 to 5. Anything over FLASH is a failure

The slide is a picture of the screen, so where it starts and ends it must be the screen. Read at 192 by 80, in
percent of the screen:

- seam: how much changed between the command and the first frame that moved, as the slide's picture of the
  workspace being left came up over it. A picture taken without the windows' shadows read 3 to 4, and one with
  them 0
- pop: how much differs between the first frame on which the slide stood still and the screen a second later, as
  the picture of the arriving workspace gave way to it. The same shadows coming back read 3 to 4
- settle: milliseconds from that still frame to the last frame that changed: how long after the slide the screen
  went on changing, as when an app drawn inactive under the slide redraws itself active
- stall: frames on which the slide stood still midway and then moved on. The Space changing under the slide holds
  the screen for a frame on some switches, right after the slide's first

Over SEAM or POP is a failure, unless the switch is the first to its workspace: that slides to a picture put
together from the windows one by one, which has neither their shadows nor scuttle's borders.

A `workspace` line followed by another within INTERRUPTS seconds is only shown: it is not let slide all the way.
Nor is the one after it held to sliding: it takes the display on from wherever the first left it. Either fails if
scuttle refused it, as any switch does: a switch back while the first still slid was once answered with an error
and left the display on the workspace the first was going to.
`move-window-to-workspace --follow` changes the screen before it slides: the window goes, and the columns it left
close up while the picture of the workspace it arrives at is put together again with the window in it. Its slide
is taken to be the run of frames that changed the most, there is no `seam` to read, and `pop` is the most of the
screen that changed once the slide was over. It must slide, and over APPEARED it fails: the window was not in the
picture slid to, and appeared as the slide gave way, as it once did. That picture is put together, so not POP.

- jolt: frames on which the menu bar stood sideways of where it is before and after, and how far. It is one frame
  of the Dock's own sideways Space transition, which the instant switch draws on most switches: two Spaces side by
  side, with every window shown on all Spaces drawn on both. It is the flash seen partway through a slide, and any
  fails: every release from 0.12 to 0.22 showed it on five to eight switches in ten, and 0.23, which keeps the
  slide's panel in a Space above the desktops and the menu bar under a picture of itself, on none.

and `slide-<n>-<workspace>.png` in the run directory: the 24 frames from two before the first change, 6 by 4.

Usage: slide.py <run dir> [--json]. Exits 1 if any switch flashed, jolted or cut, the first to a workspace included: scuttle
puts together an image of a workspace it hasn't shown yet.
"""
import csv
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import analyze  # noqa: E402
import valid  # noqa: E402

W, H = 96, 54
COLOURS = [(0xd8, 0x1b, 0x60), (0x00, 0xa6, 0x51), (0xff, 0x8f, 0x00)]  # run.sh's windows A, B and C
OTHERS = [(0xfd, 0xd8, 0x35), (0xe0, 0xe0, 0xe0)]  # D and E, on the other workspace with run.sh's OTHER
NEAR = 90        # how far, summed over red, green and blue, a pixel may be from a window's colour after compression
CHANGED = 0.004  # the share of the screen that must differ for a frame to count as changed
DIFFERS = 48     # how far apart, summed over the three channels, two pixels are when they differ
WINDOW = 1.5     # seconds after the command in which the switch is looked for
FLASH = 15       # the most the cover may go back, in percent of the full cover
FW, FH = 192, 80  # the frames seam, pop and settle are read from: fine enough for a shadow or a border to show
FINE = 30        # how far apart, summed over the three channels, two of their pixels are when they differ
EARLY = 4        # frames before the command's own from which the screen is read: the same few frames the other way.
                 # A slide that had begun by the frame its command was put in was read as a seam, its first eased
                 # step being the screen "changing as the slide came up"
GUARD = 8        # frames before the next command that are not read: the recording is matched to the trace to within
                 # a few frames, and what the next command did showed up to four frames before where it was put. A
                 # window it took away was then read as the slide's picture giving way to a screen without it
MOVING = 5       # percent of the screen that changes on a frame of the slide itself
STILL = 0.02     # percent of the screen below which a frame did not change: three pixels
INTERRUPTS = 0.35  # seconds within which the next switch comes before this one could be over
RESUMES = 3      # frames within which a slide that stood still moves on, if it had not ended
SEAM = 1.5       # the most the screen may change, in percent, as the slide's picture comes up
APPEARED = 40   # as POP, for a switch that takes a window along: more is the window appearing after the slide
POP = 1.5        # the most the slide's last picture may differ from the screen it gives way to, in percent
BAR_W, BAR_H = 480, 3  # the menu bar's strip, read for sideways shifts
BAR_PX = 24      # the menu bar's height in the recording's pixels, at the top of the screen


def frames_of(run):
    """Every frame at a steady 60 a second, as (r, g, b) tuples row by row."""
    video = subprocess.run(["ffmpeg", "-v", "error", "-i", str(run / "screen.mp4"), "-vf", f"fps=60,scale={W}:{H}",
                            "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    size = W * H * 3
    return [[tuple(video[i + 3 * p:i + 3 * p + 3]) for p in range(W * H)] for i in range(0, len(video) - size + 1, size)]


def fine_frames_of(run):
    """Every frame at a steady 60 a second, FW by FH, as its bytes: red, green and blue of each pixel."""
    video = subprocess.run(["ffmpeg", "-v", "error", "-i", str(run / "screen.mp4"), "-vf", f"fps=60,scale={FW}:{FH}",
                            "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    size = FW * FH * 3
    return [video[i:i + size] for i in range(0, len(video) - size + 1, size)]


def share(a, b):
    """The percent of the pixels of two fine frames that differ."""
    if a == b:
        return 0.0
    differ = sum(abs(a[i] - b[i]) + abs(a[i + 1] - b[i + 1]) + abs(a[i + 2] - b[i + 2]) > FINE for i in range(0, len(a), 3))
    return 100 * differ / (len(a) // 3)


def seams(fine, first, end, fps=60, moved=False):
    """Where the slide's pictures meet the screen: `seam`, `pop` and `settle` for the switch whose command fell in
    frame `first`, the next command's in `end`. All None if nothing moved.
    `moved`: a window is taken along, and the screen changes before the slide: the window goes, and the columns it
    left close up while the arriving workspace's picture is put together. The slide is then the last of what
    moved, read back from its end, and there is no `seam` to read."""
    first = max(first - EARLY, 1)
    last = min(first + int(WINDOW * fps), end - 1 - GUARD, len(fine) - 1)
    # steps[k]: how much frame k differs from the one before it.
    steps = {k: share(fine[k - 1], fine[k]) for k in range(first + 1, last + 1)}
    start = next((k for k in sorted(steps) if steps[k] > MOVING), None)
    if start is None:
        return dict(seam=None, pop=None, settle=None, stall=0)
    if moved:
        moving = [k for k in sorted(steps) if steps[k] > MOVING]
        # What moved comes in runs, two still frames or more between them: the window going and its columns closing
        # up, the slide, and whatever the screen does once it is over. The slide is the run that changed the most.
        # A later run is the screen it gave way to moving on: the window taken along appearing, when the picture
        # slid to was from before it came, or the columns still finding their places.
        runs = [[moving[0]]]
        for k in moving[1:]:
            runs[-1].append(k) if k - runs[-1][-1] <= 2 else runs.append([k])
        most = max(range(len(runs)), key=lambda i: sum(steps[k] for k in runs[i]))
        popped = max([0.0] + [steps[k] for run in runs[most + 1:] for k in run])
        moving = runs[most]
        final = moving[-1]
        # Back through the slide: a frame that stood still between two that moved is a stall, two are the wait
        # before it.
        k, stalls = final, 0
        while steps.get(k - 1, 0) > MOVING or steps.get(k - 2, 0) > MOVING:
            stalls += steps.get(k - 1, 0) <= STILL
            k -= 1
        still = next((k for k in range(final + 1, last + 1) if steps[k] <= STILL), None)
        if still is None:
            return dict(seam=None, pop=None, settle=None, stall=stalls)
        later = [k for k in range(still + 1, last + 1) if steps[k] > STILL]
        return dict(seam=None, pop=round(max(popped, share(fine[still], fine[last])), 2),
                    settle=round((later[-1] - still) * 1000 / fps) if later else 0, stall=stalls)
    before = fine[max(first - 1, 0)]
    seam = max((share(before, fine[k]) for k in range(first, start)), default=0.0)
    # The slide runs for as long as every frame changes; the first that doesn't is its last picture, standing still.
    # Unless it moves on within RESUMES frames: then the slide stood still midway, a stall.
    still, stalls = start, 0
    while still <= last:
        if steps[still] > STILL:
            still += 1
        elif any(steps.get(k, 0) > MOVING for k in range(still + 1, still + 1 + RESUMES)):
            stalls += 1
            still += 1
        else:
            break
    if still > last:
        return dict(seam=round(seam, 2), pop=None, settle=None, stall=stalls)
    later = [k for k in range(still + 1, last + 1) if steps[k] > STILL]
    return dict(seam=round(seam, 2), pop=round(share(fine[still], fine[last]), 2),
                settle=round((later[-1] - still) * 1000 / fps) if later else 0, stall=stalls)


def menu_bars_of(run):
    """The top BAR_PX rows of every frame at a steady 60 a second, as grey strips BAR_W by BAR_H."""
    video = subprocess.run(["ffmpeg", "-v", "error", "-i", str(run / "screen.mp4"), "-vf",
                            f"fps=60,crop=iw:{BAR_PX}:0:0,scale={BAR_W}:{BAR_H},format=gray", "-f", "rawvideo", "-"],
                           capture_output=True, check=True).stdout
    size = BAR_W * BAR_H
    return [video[i:i + size] for i in range(0, len(video) - size + 1, size)]


def sideways(bar, before):
    """How far, in percent of the screen's width, `bar` stands sideways of `before`: the shift that matches it best,
    0 if none matches clearly better than standing still."""
    def mismatch(shift):
        total = count = 0
        for y in range(BAR_H):
            row, ref = bar[y * BAR_W:(y + 1) * BAR_W], before[y * BAR_W:(y + 1) * BAR_W]
            for x in range(max(0, shift), min(BAR_W, BAR_W + shift)):
                total += abs(row[x] - ref[x - shift])
                count += 1
        return total / count if count > BAR_W * BAR_H // 4 else float("inf")
    still = mismatch(0)
    best = min(range(-BAR_W * 3 // 4, BAR_W * 3 // 4 + 1, 2), key=mismatch)
    return round(100 * best / BAR_W) if best and mismatch(best) < still / 2 and still > 4 else 0


def is_window(pixel, colours=COLOURS):
    return any(sum(abs(a - b) for a, b in zip(pixel, c)) < NEAR for c in colours)


def cover(frame, colours=COLOURS):
    """The share of the screen the test windows cover, and their top edge as a share of the height (None if absent)."""
    rows = [sum(is_window(frame[y * W + x], colours) for x in range(W)) for y in range(H)]
    top = next((y for y, n in enumerate(rows) if n > W // 10), None)
    return sum(rows) / (W * H), None if top is None else top / H


def differing(a, b):
    return sum(sum(abs(x - y) for x, y in zip(p, q)) > DIFFERS for p, q in zip(a, b)) / (W * H)


def measure(frames, first, end, full, other=0, fps=60):
    """`first`: the frame the command fell in; `end`: the next command's, where this switch's frames stop; `full`:
    the cover on the windows' workspace; `other`: the cover of the other workspace's windows on theirs, 0 without."""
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
    # The most of the screen that showed neither workspace's windows.
    bare = None
    # Only between two workspaces with windows: one of them empty shows the wallpaper as it should.
    if other and full and max(cover(frames[k], OTHERS)[0] for k in (span[0], span[-1])) > other / 2:
        bare = round(max(0, max(100 * (1 - c / full - cover(frames[k], OTHERS)[0] / other) for k, (c, _) in zip(span, readings))))
    return dict(wait=round((changed[0] - first) * 1000 / fps), ms=round((changed[-1] - changed[0] + 1) * 1000 / fps),
                frames=len(changed), cover=shares, flash=flash, arriving=arriving, bare=bare,
                top=[None if t is None else round(100 * t) for _, t in readings], at=changed[0])


def switches_workspace(command):
    """Whether a scenario line switches the workspace on screen."""
    return command.startswith("workspace ") or (command.startswith("move-window-to-workspace ") and "--follow" in command)


def main():
    run = Path(sys.argv[1])
    valid.refuse(run)
    events, trace, _, _ = analyze.load(run)
    video = analyze.recording(run, trace, sorted(trace))
    if not video:
        sys.exit("no recording to read, or it could not be matched to the trace")
    frames = frames_of(run)
    # The windows' full cover: on their workspace, before the first switch away.
    switches = [(n, t0, c) for n, (t0, c) in enumerate(events) if switches_workspace(c)]
    if not switches:
        sys.exit("no `workspace` lines in the scenario")
    full = cover(frames[max(video[1](switches[0][1]), 0)])[0]
    bars = menu_bars_of(run)
    fine = fine_frames_of(run)
    replies = [r.get("reply") or "" for r in csv.DictReader((run / "events.csv").read_text().splitlines())]
    rows, seen, failed = [], set(), []
    starts = [max(video[1](t0), 0) for _, t0, _ in switches] + [len(frames)]
    # The other workspace's windows at their fullest, as some switch away from them began; none without OTHER.
    other = max(cover(frames[min(k, len(frames) - 1)], OTHERS)[0] for k in starts[:-1])
    if other < 0.05:
        other = 0
    for i, (n, t0, command) in enumerate(switches):
        target = command.split()[1]
        row = measure(frames, starts[i], starts[i + 1], full, other) or dict(wait=None, ms=0, frames=0, cover=[], flash=0,
                                                                            arriving=None, top=[], at=None, bare=None)
        row.update(seams(fine, starts[i], starts[i + 1], moved=command.startswith("move-window")))
        # Marked in the table: the first switch to a workspace slides to an image scuttle put together. `prev` and
        # `next` name no workspace, and scenarios use them once every workspace has been shown.
        row.update(n=n, command=command, first=target.isdigit() and target not in seen,
                   # Another switch before this one could be over: it is not held to sliding all the way.
                   interrupted=i + 1 < len(switches) and switches[i + 1][1] - t0 < INTERRUPTS,
                   # The window comes along: the arriving workspace's picture is from before it had it, and the
                   # windows left behind move as the slide starts. Held to sliding, and to the window being in
                   # the picture slid to (APPEARED); that picture is put together, so not to POP.
                   moved=command.startswith("move-window"))
        # The menu bar on each frame of the switch, against the frame before the command.
        last = min(starts[i + 1], len(bars)) - 1
        before = bars[max(starts[i] - 1, 0)]
        row["jolt"] = [s for s in (sideways(bars[k], before) for k in range(starts[i], min(starts[i] + 30, last + 1))) if s]
        seen.add(target)
        rows.append(row)
        # The switch after one it interrupted takes the display on from wherever that left it, without a slide.
        row["retarget"] = i > 0 and rows[-2]["interrupted"]
        held = not row["interrupted"] and not row["moved"] and not row["retarget"]
        if replies[n].startswith("error"):
            failed.append(f"{command} (switch {n}) was refused: {replies[n]}")
        if row["flash"] > FLASH and held:
            failed.append(f"{command} (switch {n}) flashed: the cover went back {row['flash']}% of the way")
        if row["jolt"]:
            failed.append(f"{command} (switch {n}) flashed the Dock's own switch: the menu bar stood "
                          f"{max(row['jolt'], key=abs)}% of the width sideways on {len(row['jolt'])} frame(s)")
        if row["frames"] <= 1 and not row["interrupted"] and not row["retarget"]:
            failed.append(f"{command} (switch {n}) cut instead of sliding")
        if (row["bare"] or 0) > FLASH and held:
            failed.append(f"{command} (switch {n}) showed the wallpaper: {row['bare']}% of the windows' cover was bare")
        if (row["seam"] or 0) > SEAM and held:
            failed.append(f"{command} (switch {n}) has a seam: {row['seam']}% of the screen changed as the slide came up")
        if (row["pop"] or 0) > POP and held and not row["first"]:
            failed.append(f"{command} (switch {n}) popped: {row['pop']}% of the screen changed as the slide gave way")
        if (row["pop"] or 0) > APPEARED and row["moved"]:
            failed.append(f"{command} (switch {n}) slid to a workspace without the window: {row['pop']}% of the screen "
                          "changed once the slide was over")
        if row["at"] is not None:
            out = run / f"slide-{n}-{command.split()[-1].lstrip('-') if row['moved'] else target}.png"
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(run / "screen.mp4"), "-vf",
                            f"fps=60,select='between(n,{row['at'] - 2},{row['at'] + 21})',scale=640:-1,tile=6x4",
                            "-frames:v", "1", str(out)], check=True)
    if "--json" in sys.argv:
        print(json.dumps(rows))
        for f in failed:
            print(f"FAIL {f}", file=sys.stderr)
    else:
        def shown(value):
            return "-" if value is None else value
        print(f"{'command':<22}{'wait':>6}{'ms':>6}{'frames':>8}{'flash':>7}{'bare':>6}{'seam':>7}{'pop':>7}{'settle':>8}{'stall':>7}{'jolt':>6}"
              "  cover (% of the windows' full cover) / top (% of the height)")
        for r in rows:
            note = "  (first visit)" if r["first"] else "  (interrupted)" if r["interrupted"] else "  (after an interrupted switch)" if r["retarget"] else "  (window moved)" if r["moved"] else ""
            print(f"{r['command'].replace('move-window-to-workspace', 'move-to'):<22}{shown(r['wait']):>6}{r['ms']:>6}{r['frames']:>8}{r['flash']:>7}{shown(r['bare']):>6}"
                  f"{shown(r['seam']):>7}{shown(r['pop']):>7}{shown(r['settle']):>8}{r['stall']:>7}{len(r['jolt']):>6}"
                  f"  {' '.join(map(str, r['cover']))}{note}")
            print(f"{'':<90}  {' '.join('-' if t is None else str(t) for t in r['top'])}")
        for f in failed:
            print(f"FAIL {f}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
