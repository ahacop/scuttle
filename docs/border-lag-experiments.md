# Border lag: what was tried

A focus border is a set of scuttle's own windows placed around a window that another app owns. While scuttle
glides a window, `BorderTracker` reads where the window server has it, half a display frame into every frame, and
moves the border there. On most frames the border is within a point or two of its window. On a few it is a whole
step off for one frame: the first frame after a window opens, the fastest frames of a column swap, and the last
frame of a glide that changes width.

In December 2026 seven other designs were built and recorded against the tracker to remove those frames. None was
kept. This page says what each was, what it measured and why it failed, so that none is built again without a new
reason. Everything was recorded on macOS 27.2.1 with System Integrity Protection on, from commit `fbe628c`, with
`scripts/anim/ab.sh`, three alternating runs of each build under `resize = 'instant'` and `resize = 'glide'`.

## The measures

All are from the screen recording (`pixels.py`); `scripts/anim/README.md` defines them.

| Name here | Measure | Meaning |
|---|---|---|
| Border gap | `pbord`, `pbmax` | Points between a border and its window's edge, mean and worst |
| Start delay | `plat` | Milliseconds from a command to the first frame on which an edge moves |
| Stutter | `pstall` | Frames on which a window on its way did not move |
| Slips | `pslip` | Stutters never made up for |
| Freezes | `pfreeze` | Frames on which nothing on its way moved |
| Stray pieces | `stray` | Border pieces where their window never asked them to be |

The baseline moved between sessions: the mean border gap of the unchanged build was 0.7 to 2.5 points and its worst
frame 24 to 183. Compare a result only with the baseline of its own table.

## Why the problem is hard

The window and its border reach the screen by two routes with nothing tying them into one screen update. The
experiments ran into this from three sides:

- **A read is the past.** If the app moves its window after the tracker read it and before the display shows the
  frame, the border is a frame behind.
- **A prediction is the future.** A border moved when the animator writes a frame is on screen one display frame
  before the app's move of the window is.
- **Timing is a race.** Placing later, earlier or from another thread changes how often the race is lost, not
  whether it can be.

The only designs that remove the race are a hold on screen updates around both moves (experiment 2) and moving the
window and the border in one window-server transaction (experiment 7). Both work as described and both cost more
than they gain.

## Facts found on the way

These were tested in small programs outside scuttle and hold whatever the design.

- `SLSAddWindowToWindowMovementGroup` and `SLSAddWindowToWindowOrderingGroup` return success for a window of
  another process, and the grouped window does not follow it. Within one process a group is carried only by a
  "with group" move, not by `-[NSWindow setFrameOrigin:]`.
- `SLSSetWindowParent` and `SLSSetChameleonParentWindow` also return success across processes and do nothing.
- `SLSDisableUpdate` on scuttle's main connection holds other apps' window moves off the screen until
  `SLSReenableUpdate`. A hold on a connection made with `SLSNewConnection` holds nothing.
- `SLSReenableUpdate` blocks its caller until the display's next frame: 13.5 ms on average, 15 at most.
- Window-server calls from a second thread on scuttle's main connection block for 15 ms at a time and now and then
  for 510 ms. The comment at the top of `BorderTracker.swift` is right.
- Any process can move another app's window with `SLSMoveWindow` or `SLSTransactionMoveWindowWithGroup`, with no
  Dock privileges, through its main connection or a new one. One transaction that moves another app's window and
  one of scuttle's reads back with both moved, and takes about 0.1 ms.
- **An app is not told of such a move.** An AppKit app gets no `NSWindowDidMoveNotification`, `window.frame`
  keeps the old origin, and the app's next resize puts the window back at that origin.
- `CGWindowListCopyWindowInfo`, which `animbench` samples positions with, did not report these moves while a glide
  ran. Log measures of such a build (`stray`, `gap`, `torn`, `hz`) are wrong; only the screen-recording measures
  count.

## The experiments

### 1. Movement group

The border joins its window's movement group, so the window server carries it along.

Dead before any recording: the border followed 0 of 4 moves of another process's window. See the facts above.

### 2. Frame hold

Screen updates are held from the start of each display frame and released once the tracker has placed the borders,
so a window's move and its border's show together.

With the release on the main thread it was worse on everything, because the release blocks for most of a frame:

| `resize = 'instant'` | Current | Hold |
|---|---|---|
| Border gap, mean | 0.8 | 2.0 |
| Border gap, worst | 29 | 124 |
| Time placing borders, ms a run | 42 | 836 |
| Main thread busy | 12% | 42% |

With the hold and the release on a queue of their own:

| `resize = 'instant'` | Current | Hold |
|---|---|---|
| Border gap, mean | 1.2 (0.8–2.1) | 0.6 (0.3–0.7) |
| Border gap, worst | 53 | 33, ranges overlap |
| Slips | 34 (26–42) | 50 (41–63) |

Under `resize = 'glide'` nothing changed beyond the spread. This is the only experiment that moved the mean gap the
right way without breaking something, and it left the worst frames where they were. Not kept: a smaller mean of an
already small gap is not worth slips that are probably worse.

A hold that waits until each window is confirmed at the frame asked for was not built. It would make the whole
screen wait for the slowest app, which is added latency.

### 3. Early handover

Borders go to the tracker when scuttle starts a glide, not at their windows' first move event two or three frames
in.

It did not fix the frame it was built for: the first tracker placement still came about 29 ms after the animator's
first step. It did cut stutter under `resize = 'instant'` in three separate rounds:

| Round | Stutter | Freezes |
|---|---|---|
| 1 | 68 → 56 | 25 → 17 |
| 2 | 76 → 60 | 28 → 19 |
| 3 | 67 → 56 | 23 → 16 |

Start delay did not change (38 → 41, 37 → 41, 28 → 34 ms, all within the spread). Under `resize = 'glide'` the
result was mixed and stray border pieces appeared in two rounds of three (1.0 and 2.0 a run). Their cause was not
found.

Not kept, because of the stray pieces. The drop in stutter is real and unexplained. The likeliest cause, untested,
is that a border drawn and handed over mid-glide holds screen updates while windows are moving, and drawn at the
start it does not. Whoever picks this up should find the stray pieces first.

### 4. Start burst

With the early handover, borders are also placed every 2 ms for the first 1/60 s of a glide.

The window-open frame stayed. While a window opens, the main thread is busy for 74 ms in one event handler and
10 ms in the next, just when the neighbours take their first step, so nothing on the main thread can place a border
then. Border jitter went from 1.2 to 3.5 under `instant`, and under `glide` the worst gap went from 66 (25–104) to
119 (102–154).

### 5. Tracker on its own thread

The tracker's display link and its placements run on a thread of their own, so a busy main thread cannot delay
them.

| | `instant`, current | `instant`, own thread | `glide`, current | `glide`, own thread |
|---|---|---|---|---|
| Border gap, mean | 0.7 (0.5–0.9) | 0.5 (0.4–0.6) | | |
| Border gap, worst | 24 | 24 | 42 (33–48) | 26 (24–31) |
| Stutter | 67 (60–77) | 82 (62–106) | | |
| Freezes | 23 (23–24) | 31 (16–46) | 8.7 (7–11) | 32 (30–34) |
| Glide length, ms | | | 239 | 275 |
| Time placing borders, ms a run | | | 152 | 1554 |

Dead: two threads on one connection. And the window-open frame was still 14 to 24 points off with placements made
a few milliseconds before it, which is what showed that a read cannot fix that frame at any time of asking.

### 6. Predictor

On every step the animator hands the frames it is about to write to the tracker, which moves the borders there at
once from the animation thread. The half-frame read stays as a correction.

| | `instant`, current | `instant`, predictor | `glide`, current | `glide`, predictor |
|---|---|---|---|---|
| Border gap, mean | 2.5 (2.5–2.6) | 5.4 (4.0–6.5) | 4.0 (2.6–4.9) | 3.8 (3.0–4.9) |
| Border gap, worst | 183 | 241 | 158 | 197 |
| Stutter | 44 (34–49) | 44 (22–84) | 31 (25–36) | 160 (120–187) |
| Freezes | 13 (12–15) | 20 (8–39) | 8 (5–12) | 45 (36–58) |
| Longest animation step, ms | 0.15 | 374 | 0.18 | 540 |
| Stray pieces | 0 | 2.7 | 0 | 4.7 |

Dead for two reasons. The border was exactly one step ahead of its window through a column swap, 146 to 160 points:
a border move sent with the animator's write shows a frame before the window's. And border calls from the
animation thread blocked it for up to 554 ms.

Start delay read 39 → 27 ms. That is the border's edge moving a frame early and tripping the measure, not windows
starting sooner.

A predictor that places the border at the previous step's frame would be right about the timing, and is what the
read already gives.

### 7. Direct glide

A glide's steps move the windows through the window server, not through their apps, each with its border in the
same transaction, on a second connection that only the animation thread uses.

First version, every step's position moved directly:

- The column-swap gap of 60 to 160 points was gone, stutter of windows that only move halved (12 → 6 frames), and
  Accessibility writes fell from 420 to 106 a run.
- Windows snapped back to where they started, mid-glide: 20 to 28 jumps of 40 points or more a run against 6 to
  11. Freezes went from 15 to 27 frames. It looked worse to the eye, too.

The cause is the fact above: the app does not know its window moved, and puts it back as it resizes.

Second version, only steps that keep a window's size moved directly, the rest through the app as now:

| | `instant`, current | `instant`, direct | `glide`, current | `glide`, direct |
|---|---|---|---|---|
| Jumps back of 40+ points, a run | 8–10 | 30–33 | 8–9 | 20–25 |
| Freezes | 19 (14–24) | 35 (31–39) | 15 (8–20) | 29 (26–31) |
| Start delay, ms | 33 (27–38) | 54 (50–60) | 34 (33–35) | 39 (35–42) |
| Border gap, mean | 1.9 (1.0–2.7) | 3.0 (2.8–3.2) | 2.3 (1.7–3.1) | 3.5 (1.6–4.8) |
| Longest animation step, ms | 2.3 | 30 | 0.15 | 18 |

Still worse. Likely causes, neither confirmed: a window's first step goes through its app, whose answer lands a
frame or more later and drags the window back from where direct moves have taken it since; and a few transactions
a run block the animation thread for 18 to 35 ms, perhaps while the main thread holds screen updates to redraw a
border.

Dropped rather than tuned. Whatever is fixed, an app does not know where its window is until the glide ends, and
everything it does meanwhile starts from the wrong place.

## Not tried

- **A render-server overlay** that draws the border from the animator's plan. The border and the window would
  still be on separate clocks.
- **A picture of the window glided in its place.** The window is frozen for the length of the glide, which is
  added latency.
- **A filled plate behind the window**, and **the window's own shadow as its border**. Neither was looked at.
- **Borders on a connection and thread of their own**, created there and never touched from the main thread. It
  would take the cost out of experiment 5 and leave the read in place, so it cannot fix the frames a read cannot.
- **Hiding a border while its window glides.** It cannot lag, and it shows less, which the rules in
  `.claude/skills/anim-perf/SKILL.md` do not count as a gain.
- **Dock injection**, to make the window server treat scuttle as the owner of every window. It needs System
  Integrity Protection partly off.
