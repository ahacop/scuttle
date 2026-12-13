# scuttle

A scrolling tiling window manager for macOS, in Swift (SwiftPM). The manual is in `docs/`; read the page for a
feature before describing or testing it. `docs/concepts.md`, `docs/columns.md` and `docs/commands.md` say what
exists.

## What scuttle does and does not do

Check claims about features against this list and the docs, not against other tiling window managers.

- A workspace is a native Space. A tiled workspace is a **strip of columns**, niri style.
- **One window per column, each as tall as the display.** There are no stacked windows, no rows within a column
  and no window heights to change. Nothing moves or resizes vertically within a workspace.
- "Workspaces are stacked top to bottom" is about `workspace next/prev` (Alt-J/K). It is not window stacking.
- A window is **tiled, floating or fullscreen**. `fullscreen` is scuttle's own: the window covers the workspace
  (or `fullscreen-width` of it) and stays on it. **macOS native full screen is not a layout**: by default such a
  window is left on its full-screen Space, outside every workspace, with no column until it comes back. With
  `block-native-fullscreen = true` it is put back on its workspace and shown with `fullscreen` instead.
- `overview` shows every workspace on the focused display zoomed out, one row each, to pick a window from. It is a
  scuttle panel drawn from scuttle's model and ScreenCaptureKit images, not Mission Control.
- Width is the only size a command changes: `switch-preset-column-width`, `maximize-column`, `resize width ±n`,
  `balance-sizes`, and dragging a window's left or right edge.
- Columns are reordered with `move left|right` and by dragging a window onto another column.
- `focus left|right` moves between columns and scrolls the strip just enough to show the focused one, or centers it
  as `[scrolling] center-focused-column` says (`never`, `always`, `on-overflow`, `on-overflow-stop-at-ends`). Columns
  scrolled out of view hang over the display's edge, since macOS can't clip windows.
- Other things that move windows: a window opening or closing (neighbours make or fill room), `layout
  floating|tiling`, `move-window-to-workspace`, `move-window-to-display`, a display connecting or disconnecting.
  Changes to a workspace that isn't visible are applied without animation.
- Switching workspaces is instant by default. With `[animations] workspace-switch = 'slide'`, `workspace` and
  `move-window-to-workspace --follow` slide vertically, drawn by scuttle from images of the two workspaces (needs
  Screen Recording), over `workspace-switch-duration-ms` (350), with the menu bar covered by a picture of itself
  meanwhile. A switch between a window in macOS native full screen and the workspace next to its Space
  slides, over about `duration-ms`. To or from any other workspace it is instant too.
- Animation: `[animations] duration-ms` (200) and `resize` (`'glide'` by default: sizes glide with positions, except
  changes of 16 points or less; `'instant'`: sizes snap, positions glide). Off with Reduce Motion.

## Working here

- `just build`, `just test` (Swift tests, `scripts/tests` and `scripts/tests-ffmpeg`), `IDENTITY=<hash>
  scripts/bundle.sh` for a signed bundle that keeps its Accessibility grant. CI runs `scripts/tests` and has no
  ffmpeg: a test that needs ffmpeg or ffprobe goes in `scripts/tests-ffmpeg`.
- Animation performance is measured with `scripts/anim` (see its README). Recordings take over the screen and need
  it unlocked and left alone. While working on one behaviour, record and measure only it with `just anim <name>`
  (`presets`, `retarget`, `resize`, `scroll`, `swap`, `open`, `float`, `scuttle-fullscreen`, `drag`, `fullscreen`,
  `slide`, `slide-windows`; `scripts/anim/animations.py` lists them), and compare two builds on it with
  `ANIMATION=<name> scripts/anim/ab.sh`, which leaves a `report.html` of numbers, paths and frames. `just anim-check`
  records this build and compares it with the last release's numbers, kept in `benchmarks/<setup>/<version>.json`
  (a setup is the Mac, its macOS, the display and the harness's `measures.VERSION`); `just anim-record <version>`
  records any release there, noting what doesn't apply to it, and `just anim-compare <version> <version>` compares
  two of them. A release does not run the check: it is recorded afterwards, for the record. After changing what a measure means, raise
  `measures.VERSION` in the same change.
- Before a session that records with nobody at the Mac, have the user run `just anim-ready` (or run it while they
  watch) until it prints `READY`: it makes macOS ask for Screen Recording then, not mid-session. A run that exits 76
  or has an `invalid.txt` did not run; report that, never its numbers.
- Before a change meant to make animations faster or smoother, read `.claude/skills/anim-perf/SKILL.md` (the
  `anim-perf` skill): the baseline, the A/B loop and the rules that keep the numbers honest.
- Commit and push only when asked.
