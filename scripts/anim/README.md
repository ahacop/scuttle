# Animation harness

Records scuttle animating three test windows and measures how smooth it was.

```sh
APP=$PWD/build/scuttle.app scripts/anim/bench.sh /tmp/anim/mine 3
```

To record one animation with this build and measure only it, with its own analyzer:

```sh
just anim resize       # `just anim resize 3` for three runs; scripts/anim/animations.py lists them all
```

`anim.sh` bundles and signs `build/scuttle.app`, records the animation's scenario with `run.sh` and runs that
animation's analyzer, failing if it finds a failure. Use it while working on one animation. To compare two builds
on one animation, `ANIMATION=resize scripts/anim/ab.sh ...` (below); `check.sh` (`just anim-check`) compares with the
last release before a release.

`animations.py` is the one list of what can be recorded: every script reads it, so a new animation is an entry
there and a scenario file. One behaviour each, so that work on resizing records resizing and nothing else:

| animation | what it records | analyzer |
|---|---|---|
| `presets` | `switch-preset-column-width` and `maximize-column` | `analyze.py` |
| `retarget` | a second width command 80 ms into the first's glide | `analyze.py` |
| `resize` | `resize width` in steps, three in a row as a key held, `balance-sizes` | `analyze.py` |
| `scroll` | the strip scrolling as focus moves to a column out of view | `analyze.py` |
| `swap` | `move left` and `right` | `analyze.py` |
| `open` | a window opening and closing | `analyze.py` |
| `float` | `layout floating` and `tiling` | `analyze.py` |
| `scuttle-fullscreen` | scuttle's own `fullscreen`, on and off | `analyze.py` |
| `drag` | a window's edge dragged, and a window dragged onto another column | `analyze.py` |
| `fullscreen` | switching to and from a window in macOS's native full screen (`FULLSCREEN=1`) | `switch.py` |
| `slide` | `workspace-switch = 'slide'` between workspace 4, empty, and 5 | `slide.py` |
| `slide-windows` | the same with windows on workspace 4 too (`OTHER=4`) | `slide.py` |

and three that take several at once, which the release check and the history are recorded with:

| animation | scenario | analyzer |
|---|---|---|
| `glide` | `scenario.txt`: presets, maximize, a retarget, a swap, a window opening | `analyze.py`, borders included |
| `more` | `scenario-more.txt`: scroll, resize, balance, scuttle's fullscreen, floating, a close, the drags | `analyze.py` |
| `slide-more` | `scenario-slide-more.txt`, with `OTHER=4` | `slide.py` |

A path to a scenario file of your own is taken wherever a name is, and measured by `analyze.py`.

`bench.sh` runs `run.sh` several times and prints each measure's mean and range. `run.sh` on its own makes one
recording and prints a table per command. Each run takes over the screen for about 20 seconds on workspace 5,
which must be empty, and returns to the workspace it started on. Don't touch the mouse or keyboard meanwhile.

- `animtest.swift`: the test app. Windows of a solid colour with stripes and their width written in them, logging
  every draw. It can be made less obliging than a plain window: see the profiles below.
- `animbench.swift`: sends the scenario's commands through scuttle's socket and samples the window server's frame
  of every test window, and of each of scuttle's border pieces under its own id, every 4 ms or so.
- `scenario.txt`: what to do: preset widths, maximize, a second command while the first still glides, focus, move,
  and opening a fourth window (`open <label> <colour>`).
- `config.py`: the config scuttle records with: yours, with border colours nothing else on screen has, gaps wide
  enough to keep neighbours' borders apart, and the `resize` setting of the run.
- `analyze.py`: measures for each command. From the trace, on a 60 Hz grid: stalls (frames where a moving edge
  stands still), reversals, torn frames (neighbours' gap off by more than 4 points), the worst gap, update rate,
  stale content, duration. From `borders.py`, every border piece against the window it belongs to, on all four
  sides: how far off, how much that swings, and pieces astray, missing or unsettled. From `pixels.py`, the same
  questions asked of the recording, frame by frame as the display showed them (the `p` measures). `compare.py`
  summarizes several runs.
- `sheet.py`: the frames of each command side by side in one picture, to look at.
- `switch.py`: for a scenario's `activate` lines, where no window of the trace moves and the whole screen changes:
  how long after the command the screen first changed, for how many frames, and where the full-screen window's
  edge was on each of them. A cut is one frame, 0 to 100; a slide counts across evenly. Run by run.sh after
  analyze.py; `switch-<n>-<label>.png` are its frames.
- `slide.py`: for a scenario's `workspace` lines with `[animations] workspace-switch = 'slide'`, between
  workspace 4, empty, and workspace 5, the test windows'. On every frame, how much of the screen the test windows
  cover and where their top edge is. Arriving the cover should only grow and leaving only shrink; any going back is
  a `flash` (the Space showing before the slide's panel did read 73 to 100), and over 15 fails. A switch other than
  the first to a workspace that cuts fails too. `slide-<n>-<workspace>.png` are its frames. `run.sh` takes
  `NO_ANALYZE=1` to leave the measuring to `anim.sh`. With windows on both workspaces (`OTHER`), `bare` is how
  much of the screen showed neither's. The slide is a picture of the screen, so where it starts and ends it must
  be the screen: `seam` is how much of the screen changed as the picture of the workspace being left came up over
  it, `pop` how much the last picture differs from the screen it gives way to, in percent of the screen at 192 by
  80, and over 1.5 either fails. A picture taken without the windows' shadows read 3 to 4 on both, which the
  cover never showed: it only counts the windows' colours. `settle` is how long after the slide the screen went on
  changing, and `stall` the frames on which the slide stood still midway; both are shown, not failed. `jolt` counts the
  frames on which the menu bar stood sideways of its place: the Dock's own Space switch showing through, which is
  the flash seen partway through a slide up to 0.22, and any fails. A switch
  that scuttle answered with an error fails.
- `store.py`, `record.sh` (`record.py`): the benchmarks kept of each release, by setup, and the command that
  records any version into them. See "The benchmarks kept of each release" below.
- `history.sh`, `history.py`: every animation recorded with each of several releases in turn, and each measure
  release by release, with how much its runs vary; `--html` writes it as a page of charts. See below.
- `table.py`: `ab.sh`'s runs side by side, a row per build under each condition, and with `--commands` per
  command: a change can help one kind of command and hurt another, which a run's totals hide.
- `animcal.swift`, `cal.sh`, `cal.py`: calibration. See below.
- `manifest.py`: before a recording, refuses to make one that would measure something else: no Screen Recording grant for the app it runs under (the
  recording would show no window), Reduce Motion on, a
  main display not at 60 Hz (the recording and every analyzer count 60 frames a second), or windows already on a
  workspace the run uses (`ANIM_SKIP_PREFLIGHT=1` records anyway). And `manifest.json` in every run directory: the
  bundle with its version and a hash of its binary, the harness's commit, the Mac, its display, power and load, and
  all that run.sh was asked. It is what tells one run directory from another months later.
- `valid.py`: whether a run can be counted at all, asked by run.sh of every run before anything measures it. A run
  is not counted when a window that is none of its own was on screen over it (macOS asking for Screen Recording, an
  alert, another app's window: animbench lists every such window in `intruders.csv`), when scuttle said it has no
  Screen Recording grant and so never slid, or when there is no recording. run.sh then exits 76, the script that
  called it stops there and prints why, and the run keeps an `invalid.txt` that every analyzer refuses. A prompt
  nobody is there to answer stays up, so the runs after it are not made at all. `ANIM_IGNORE_WINDOWS=<app>,<app>`
  lets an app's windows be.
- `measures.py`: a run's measures whatever its analyzer, in one shape, which `compare.py`, `table.py`, `report.py`
  and `history.py` read. A measure that could not be taken is `None` there and `-` or `not measured` in every table.
- `report.py`: `report.html` in an ab.sh or check.sh out directory. See "Looking" below.
- `awake.sh`: sourced by every script that records. It keeps the display awake while the script runs and refuses
  to start with the screen locked: a display asleep fires no display link, so nothing animates.

## What to trust

The trace is where the window server had each window when asked. The recording is what the display showed. They
differ: a pushed window that the trace has moving on every sample can show the same place for two frames and then
jump, and a border the trace has within a few points of its window can be hidden under the neighbour on screen.
When they disagree, the `p` measures are right. And look: `sheet.py <run> --top` puts sixteen frames of the top of
the screen one under the other, and a border drawn in the menu bar is plain there when no measure was written to
look for it. A measure only finds what someone thought to ask; before calling a change better, look at its frames.

A measure that could not be taken is missing, not 0. A recording that can't be matched to the trace, or a command
too short to read, leaves that run without `p` measures: analyze.py prints `-`, table.py leaves the run out of the
mean and says `2/3`, and check.py fails the head build with `not measured` rather than pass it unseen. `plat` and
`pdur` are missing too for a command that moved nothing on screen. Only the windows of the trace are read from the
recording: a wallpaper with some of window F's blue in it once read as a window on one frame in ten.

## Before leaving the Mac to record

`just anim-ready` (`ready.sh`), run while you are there. It is not a recording: no window opens and nothing moves.
The two apps that take the screen in a recording each take one picture of it: ffmpeg one frame, and
`build/scuttle.app`, opened as an app for a moment, one still (`scuttle debug screen-recording`). macOS asks when an
app takes the screen, so it asks now for what it would otherwise ask for in the middle of an unattended session: a
first request for Screen Recording, or its periodic "allow again?" for an app that records the screen. Answer what
comes up and run it again until it prints `READY`. Run it from the app the recordings will be started from, since
ffmpeg's grant is that app's. Every build signed with your Developer ID is one app to macOS (`scripts/bundle.sh`
signs with it by default), so the answer holds for rebuilds made while you are away and for the scuttle already
running; a build signed ad hoc is a new app each time and is refused. It cannot say when macOS will next ask again:
a prompt that falls due later still stops the session at that run, with the reason in `invalid.txt`.

## Looking

`ab.sh` and `check.sh` leave `report.html` beside their runs (`report.py <out dir>` writes it again). For each
condition: what was recorded, from the manifests, with a warning where the builds were not recorded alike or the
Mac was busy; every measure, a column per build; and for each command the path of the edge that travelled furthest,
as the display showed it, every run of every build drawn over the others, how far it moved on each frame (a stall
is a frame at zero, a frame shown twice and caught up a zero and then a spike), and sixteen frames of the recording
from the command on, one build's strip under the other's so that a column is one moment. For slides and
full-screen switches it draws the cover or the slide per frame and pairs the analyzers' own frame sheets. Hover a
chart for each run's reading on a frame.

Some things are bugs, not numbers, and fail a check whatever the build compared with does: a border piece somewhere
its window never asked it to be (`stray`, `pstray`), one off its window once the window has stopped (`unsettled`),
one left against no window (`orphans`).

The measures are also split by what was asked of a window: `pjitm` and `pstallm` for windows only moved, `pjits`
and `pstalls` for windows resized, whose apps must draw before a step shows. `pslip` counts stalls never made up
for (the window is a frame later from then on) and `pfreeze` frames on which nothing on its way moved at all, which
is the display or the window server, not one app. `plat` and `pdur` are the milliseconds from a command to the
first and the last frame that moved. A change of a few points long after a glide stopped (a shadow or a border
settling) is left out, or the still frames before it would count as stalls.

A window that opens is measured from scuttle's first step, not from the command. The scenario's new window is a
new process: it shows some 160 ms after the command, macOS zooms it open for another 90 ms, a point or two a
frame, and only then does its app answer Accessibility, so scuttle's glide starts some 250 ms after the command
however fast scuttle is. That wait is `pwait`; counted in, the zoom read as fifteen to thirty stalls. While it
waits for the app's first answer (`axWindow` in `classify`, 55 to 95 ms) scuttle's main thread is held, which
nothing on screen shows as long as no other window is animating.

## Scenarios

Each one-behaviour animation has a scenario of its own, `scenario-<name>.txt`, which repeats its commands a few
times: one command once in one run is a dozen frames. `scenario.txt`, the default, is width presets, maximize, a retarget mid-glide, a column swap and a window opening.
`scenario-more.txt` is the rest of what scuttle animates on one display: the strip scrolling as focus moves to a
column out of view, `resize width` in small steps and three in a row, `balance-sizes`, `fullscreen` on and off,
`layout floating` and `tiling`, a window closing, and the mouse dragging a window's edge and dragging a window
onto another column. `scenario-swap.txt` is the column swap alone, six times, for quick rounds on the command
that stutters most. `scenario-fullscreen.txt` is the one thing here that isn't windows moving: switching between
the tiled workspace and a window in macOS's native full screen by activating apps, as Cmd-Tab does. It needs
`FULLSCREEN=1`, which has run.sh add a fourth window, F, in full screen; `WORKSPACE=<n>` puts the tiled test
windows on that workspace instead of 5, which leaves the Spaces of the workspaces after it between them and F.
`switch.py` measures it. `scenario-slide.txt` switches between workspaces 4 and 5, which must both be empty, with the
slide on; `slide.py` measures it. With `OTHER=4`, run.sh puts two windows of other colours, D and E, on workspace 4
first, so the same scenario slides between two workspaces in use: an empty workspace hides whatever goes wrong with
windows on the arriving side. `scenario-slide-more.txt`, also with `OTHER=4` and with workspace 3 empty too, is the
rest of what slides: a workspace two away, `workspace prev` and `next`, a second switch 80 ms into the first, and
`move-window-to-workspace --follow`. The last is held to sliding and to arriving with the window in the picture slid
to (`APPEARED` in slide.py); the columns it left close up before its slide starts. Give one as run.sh's second argument, as `SCENARIO=` to bench.sh, or by name as `ANIMATION=` to ab.sh. The drags move the real pointer and press its button.

Every column is as tall as the display and holds one window, so there are no heights to test; macOS full screen
is not a layout of scuttle's, and only the switch to and from it is recorded. Not covered: a second display, other
refresh rates, a display at two pixels a point, the overview, the `center-focused-column` settings other than
`never`, and real apps. Real apps differ from the test windows in ways that show: Claude, an Electron app, draws
itself unfocused for five frames after a slide to its workspace gives way, however long the slide's last picture is
held over it, which the test windows don't (`settle` would show it). To look at a real setup, record the screen with
ffmpeg as run.sh does while sending `scuttle workspace` commands, and read the frames.

## Calibration

`scripts/anim/cal.sh <out dir> [kind...]` records glides whose smoothness is known, with scuttle stopped, and
`cal.py` reads them as `pixels.py` reads a run:

- `layer`: a layer the render server animates. It scores no stalls, so a stall in a run is not the recording's.
- `window[:delay ms]`: a window that moves itself on every display frame. No stalls either.
- `ax[:delay ms[:move|size|both|first|same[:draw ms]]]`: a window of another process moved through Accessibility on
  every display frame, as scuttle moves windows, `delay` ms into the frame. This is the floor for scuttle.

What it showed, on a 60 Hz display: a move written at the very start of a frame is as smooth as the window moving
itself. Written 1 to 16 ms into the frame, it loses about one frame per glide: the display shows one frame twice
and everything after it a frame later. So where in the frame the writes land matters more than how many there are,
and an app that is busy drawing when the frame starts, because its window is being resized, answers late and
lands anywhere.

## Kinds of window

A window that does all it is asked at once flatters a change that leans on that. `PROFILE` picks what the test
windows are like, and `RESIZE` the `[animations] resize` setting (`glide` or `instant`):

- `ideal`: three apps, one window each, drawn at once.
- `slow`: each redraw takes 25 ms, so a new size shows late and writes queue up behind it.
- `grid`: the first window only takes widths in steps of 120 points, as a terminal does.
- `minimum`: the first window refuses to be narrower than 40% of the screen.
- `shared`: the three windows belong to one app, which takes their frames one after another.

`ab.sh` and `check.sh` take them as `CONDITIONS="ideal:glide slow:glide ..."`. A change is better only if it is no
worse under any of them.

With `APP` set, scuttle is restarted from that bundle with its logs on: `SCUTTLE_ANIM_LOG` (each animation step's
timing and frames), `SCUTTLE_BORDER_LOG` (border work), `SCUTTLE_AX_LOG` (each Accessibility write) and
`SCUTTLE_EVENT_LOG` (each window-server event: how long it waited for the main thread and how long handling it
took). From them the analysis adds what the animation cost scuttle itself: the frame loop's rate, the border work,
the events by kind, the share of the animations' time the main thread was busy with all of that, and the
Accessibility writes by kind. The measures above say what the screen showed; these say where to look when it was
bad. A stall the logs don't explain is best found with `sample scuttle 12 -file out.txt` during a run: that is how
a window-server call on a background queue was found holding the main thread for half a second at a time.

How steps are timed and written is set through the environment too, so one bundle can be recorded against itself
(`Sources/scuttle/AnimationTuning.swift`). On by default, each with a way back to compare against:
`SCUTTLE_SNAP_RESIZE_WITHIN` (a size changing by no more than that many points is taken at once; 16, and 0 glides
every size), `SCUTTLE_STEP_WRITES` (a step writes only the position or size that changed; `all` writes size,
position, size to every resized window) and `SCUTTLE_STEP_DELAY_MS` (step that long into the frame: unset, 8 with
`resize = 'glide'` and 0 with `'instant'`; set, that many in both). Off by default, having shown no gain on
screen: `SCUTTLE_ALIGN_START=1` (skip a display link's first tick when it comes mid-frame) and
`SCUTTLE_RESIZE_LEAD` (frames ahead a gliding size is asked).

The delay is there because a glide written at the start of the frame comes out one of two ways, at random: both
of two neighbouring windows take a new size every frame, or they take them on alternate frames, 30 a second each,
and the edge between them shakes (`pjit` of a `maximize-column` near 10 one way and 50 to 200 the other, with
scuttle's own timings the same in both). Some four runs in ten came out the second way, which made medians of
three runs swing by a factor of three within an hour. In turns, ten runs each of `glide` under `ideal:glide`: no
delay `pjit` 14.7 (9 to 25), 4 ms 13.1, 8 ms 8.9 (6 to 10), 12 ms 9.2 with `plat` up from 37 to 51. Five runs each
of 0 against 8 ms: `minimum` 32.0 to 11.0, `shared` 53.6 to 18.7, `grid` 25.1 to 15.1, `slow` 52.8 to 52.2, and
`ideal:instant` 18.6 to 26.6, which is why `'instant'` has none.

More switches, each back to how it was before, for comparing: `SCUTTLE_TRACK_DELAY` (how far into a frame the
borders of moving windows are placed, as a share of it: 0.5, and 0 for the start of the frame),
`SCUTTLE_BORDER_STRETCH=0` (a border is reshaped and redrawn for every new width of its window instead of having
its runs stretched), `SCUTTLE_BORDER_RECOLOR=0` (a border that only changes colour is reshaped and placed again) and
`SCUTTLE_FOCUS_SHARE=0` (the workspaces and the borders each ask the window server for the focused window).

For the slide between workspaces: `SCUTTLE_SLIDE_CAPTURE=filter` takes the slide's images as up to 0.21, from the
display through a content filter, which leaves out the windows' shadows (`seam` and `pop` read 3 to 4 with it).

`APP_ENV` passes more to `open`, such as `APP_ENV="--env SCUTTLE_NO_BORDER_TRACKING=1"` to compare without border
tracking.

Runs vary with whatever else the Mac is doing, sometimes more than a change being measured. To compare builds or
settings, alternate them in one session (A, B, A, B, ...) rather than benching one and then the other. `ab.sh` does
that for any number of them, reversing the order every other round (A B, B A, ...) so that going first falls on
each alike, prints each one's measures and `table.py`'s side by side, and writes `report.html`:

```sh
scripts/anim/ab.sh /tmp/anim/ab 3 base=build/ab/base/scuttle.app head=build/scuttle.app \
  "untracked=build/scuttle.app::--env SCUTTLE_NO_BORDER_TRACKING=1"
ANIMATION=resize scripts/anim/ab.sh /tmp/anim/resize 3 base=build/ab/base/scuttle.app head=build/scuttle.app
ANIMATION=slide-windows scripts/anim/ab.sh /tmp/anim/slide 3 base=... head=...
```

`ANIMATION` is any of `animations.py`'s or a scenario file, measured by its own analyzer; without it, `glide`.

Build each bundle with `IDENTITY=<your Developer ID hash> scripts/bundle.sh` so the Accessibility permission carries
over, and copy it aside (`ditto build/scuttle.app build/ab/base/scuttle.app`) before building the next. Don't build
while a run records: the compiler takes the frames being measured.

## Regression checks

Two layers keep animations from getting worse:

- `Tests/ScuttleAppTests/AnimationSmoothnessTests.swift`, part of `swift test` and CI. They step the real Animator
  with a test clock instead of a display link and check the frames it asks for: every moving window gets a frame
  on every tick, in one batch; the ease ends on time, also after a second command mid-flight; edges never turn
  back; neighbouring columns keep their gap; a step of 40 windows stays far under a display frame. They don't see
  apps or the window server. `scripts/tests/test_anim_check.py` checks this harness's own measures on made-up traces.
- `just anim-check [runs]` (`check.sh`), on your Mac. It records this build alone, `runs` times (default 3), and
  compares it with what is kept of the latest release in `benchmarks/` (below): `glide` under each of six
  conditions and `more` under two, which is everything else that moves windows on one display. `check.py --store`
  compares the medians: a measure fails when this build is worse by more than both a share of the release's value
  and a fixed amount (the limits are at the top of `check.py`), latency and duration (`plat`, `pdur`) and slips and
  freezes among them. Each command is compared too, since a run's totals hide a change that helps one and hurts
  another: with three runs a command worse in every run is shown, and with five or more (`just anim-check 5`) it
  fails. Three runs of one build against three more of it come out that way once in twenty, which over the five
  hundred commands and measures of a check would fail every one. The slides between workspaces (`slide`,
  `slide-windows`, `slide-more`) are held to what `slide.py` fails, not to the release, which may do them too.
  `fullscreen` is recorded and fails nothing: `switch.py` has nothing it fails on. An animation the release did and
  this build can't fails. It exits non-zero on failure. A release does not run it: it is for when you want to
  know before one, such as after a refactor. About a quarter of an hour with three runs. Afterwards the scuttle that was running is started again. `BASE=<tag>` compares with
  another release, `HEAD_APP` checks another bundle.

## The benchmarks kept of each release

`benchmarks/<setup>/<version>.json`, in git (`store.py`). A release is recorded once on a setup and compared with
from then on, so a check records one build, not two. Nothing holds a release back on these numbers: after
`scripts/release.sh` has published one, `just anim-record vX.Y` records it and you commit the file, and
`just anim-compare v0.24 vX.Y` shows what got better or worse since.

- **The setup is part of the path**: the Mac's model, its macOS, the main display's size, rate and scale, and
  `measures.VERSION`, which goes up by hand when what a measure means changes. Numbers made on another setup are
  never compared with: there is simply no file there yet, and the release is recorded for it. Each entry also keeps
  its scenario's hash, and one made with another scenario is recorded again.
- **`just anim-record <version> [animation...]`** (`record.sh`) records any release, downloaded once into
  `build/anim-baseline/`, or with `--app` any bundle: every entry of the plan (`record.PLAN`, what the check
  compares) that has too few runs, or only the animations named. Entries that have their runs are left alone, so a
  session that stopped goes on where it was. `--fresh` adds another session beside those kept.
- **What doesn't apply is noted, not recorded.** Before anything is on screen the build is asked: its `help` for
  the scenario's commands, its `doctor` for the config the run needs. A release from before the slide gets
  `"status": "not applicable"` and the reason for `slide`, in a second. The same if it answers a command with an
  error in a first run.
- **Days differ.** Two builds recorded in turns share whatever the Mac was doing; a release recorded last month
  does not. So before it compares, the check makes one run of the release, kept nowhere, and sets it against the
  kept runs (`record.sh <version> --anchor`). If it lies outside what they span by more than the check allows a
  build to be worse, the Mac reads differently today: the release is recorded again, as a new session beside the
  old, and this build is compared with that session alone. How much the same build varies from day to day on this
  Mac has not been measured yet: `record.sh <version> --fresh` on a few days, then `store.py show <version>`.
- Every build runs with the harness's config alone, not yours, as a release reads its config strictly and two
  builds only compare under the same settings.
- `store.py` lists what is kept for this setup, `store.py show <version>` a release's entries.

To compare two builds in turns in one session, as the check did before the store, use `ab.sh`. `history.sh` still
records several releases in turns into `build/`; `record.sh` does that one release at a time into the store.

GitHub's macOS runners have no display to record and no Accessibility permission, so the second layer can't run
in CI.

Needs ffmpeg (`brew install ffmpeg`) and Screen Recording permission for the terminal running it. The recording
is `screen.mp4` in each run directory; to look at frames:

```sh
ffmpeg -ss 1.2 -i run1/screen.mp4 -vf "crop=1300:500:1500:500,scale=325:125,tile=4x6" -frames:v 1 sheet.png
```
