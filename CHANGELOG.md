# Changelog

## Unreleased

- A window that can't be seen gets no border. Before, a window on screen but fully transparent had an empty ring drawn around it, and a window fading out as it closed kept its border for about 200 ms after it was gone from view.
- The border of the focused window no longer flickers while a floating window of another app is behind it. scuttle kept trying to raise the floating window, which macOS doesn't allow over the front window of another app, about 22 times a second.

## 0.25

- Window sizes are animated by default: `[animations] resize` is now `'glide'` unless you set it. A window changing width grows or shrinks as it moves, instead of taking its new size at once. Set `resize = 'instant'` for how it was, which is smoother with apps that are slow to redraw.
- With `resize = 'glide'`, the edge between two neighbouring windows no longer shakes while they change size. In about four changes in ten, the two windows took their new sizes on alternate frames instead of together. scuttle now moves them a little later in each frame, where they keep up with each other.
- `scuttle debug screen-recording` says whether scuttle can record the screen, and has macOS ask for the permission if it can't.

## 0.24

- A new app icon: the crab is redrawn, with its own versions for the dark, clear and tinted appearances.
- The overview no longer opens with each window's app icon, blown up, in place of the window. This happened the first time it was opened after scuttle started: the icons showed for a moment and faded into the pictures of the windows. Now a window is plain until its picture is in, and pictures no longer fade in each time they are taken again. Without Screen Recording a window is still shown as its app's icon, at a steady size.

## 0.23

- With `workspace-switch = 'slide'`, a slide no longer flashes part of the way through. In about one switch in three, the screen showed for a single frame either the desktop cut in two and shifted sideways, menu bar included, or the workspace arriving without its windows, and then the slide carried on. That frame was macOS drawing its own switch between Spaces over scuttle's slide. The clock and the other menu bar items stand still while a slide lasts.
- A workspace slide takes 350 ms, set with the new `[animations] workspace-switch-duration-ms`, instead of `duration-ms` (200). A whole display's height in the time a window takes to move one column was too fast to follow.
- A workspace slide moves at an even pace, and the two workspaces meet with no black bar between them. Before, the slide covered two thirds of the distance in its first three frames and crept the rest, so the workspace arriving seemed to be there already, and the black bar was the last thing to leave, under the menu bar.

## 0.22

- With `workspace-switch = 'slide'`, windows keep their shadows while a workspace slides. Before, the shadows went out as the slide began and came back as it ended, so the wallpaper in the gaps and scuttle's borders flashed lighter for as long as the slide lasted. The slide also starts about 30 ms sooner after the key.
- With `workspace-switch = 'slide'`, `move-window-to-workspace --follow` slides to the workspace with the window already in its column. Before, the slide showed the workspace as it was before the window came, and the window appeared when the slide ended. The slide now starts about 80 ms later after this command, while the picture with the window is made. A workspace you moved a window to without following also shows that window when you later slide to it.
- Switching to another workspace while a slide is still on its way goes to the workspace asked for last. Before, the second switch could be refused, leaving you on the workspace the first was going to.

## 0.21

- Activating a menu bar app, such as Private Internet Access, no longer switches you to another workspace. `follow-app-activation` follows only apps with a Dock icon, the ones you pick with Cmd-Tab or the Dock. Before, launching such an app or clicking its menu bar icon could take you to whichever workspace its window was last on.
- A workspace switch that macOS drops no longer blocks the ones after it. Before, every later switch on that display showed the workspace for a moment and snapped back, sometimes for minutes, until something else moved the display. Now scuttle gives up on the dropped switch after 5 seconds.

## 0.20

- Floating windows stay above the columns of their workspace. Before, clicking or focusing a column brought it up over any floating window it overlapped, so a window such as Finder's copy progress was lost behind it; now scuttle raises the floating window again. Floating windows of the app you are using are left for that app to arrange: while Finder is in front, clicking one of its windows can still cover its copy progress window, which comes back on top when you switch to another app.

## 0.19

- Windows keep their columns, widths and places when the Mac wakes. Waking, macOS swaps the displays out and back, with a moment between when there are none, and scuttle took every window out of its column then: they came back as new columns at the default width, so a full-width window was narrowed.

## 0.17

- `[display.<pattern>.scrolling]` sets `column-width` and `preset-column-widths` for one display, so that new windows can open wider on a laptop screen than on a large display. For example, `[display.built-in.scrolling]` with `column-width = 1` and `preset-column-widths = [0.66667, 1]` makes new columns fill the laptop screen and lets `switch-preset-column-width` step between two thirds and the whole width there. When a workspace moves to a display with another `column-width`, as when a display is disconnected, or after a config reload changes it, the columns still at the old default width take the new one. Columns given a width of their own keep it.
- `maximize-column` on a column that has never been narrower than the display, as where new columns open at the whole width, now narrows it to the widest preset narrower than the display. Before, it did nothing.

## 0.16

- A window coming back from macOS full screen, such as a browser leaving a full-screen video, goes back where its column was, between the same neighbours and at the same width. Before, it came back as a new column at the default width, right of the focused one.

## 0.15

- `[scrolling] center-focused-column` chooses where focusing a column scrolls the strip, as niri's option of the same name. `'never'`, the default, scrolls just far enough to show it, as before. `'always'` puts the focused column in the middle of the display, the first and last too. `'on-overflow'` centers a column that doesn't fit on the display beside its neighbour on the side focus came from, and otherwise scrolls just far enough; like niri, it can center the first or last column, leaving empty space beside it. `'on-overflow-stop-at-ends'` does the same but never scrolls past either end of the strip.

## 0.14

- scuttle is built for Apple silicon only. 0.13 was the last release for Intel Macs: Check for Updates no longer offers them a new version, and Homebrew installs it on Apple silicon alone.
- scuttle needs macOS 27 or later. 0.13 was the last release for macOS 15–26: Check for Updates no longer offers a new version there. Desktop setup in Mission Control is gone, with the **Desktop Setup…** menu item and its first-run explanation: scuttle creates and removes the Spaces for your workspaces itself.
- `[swipe] space-switch` is removed. It had no effect on macOS 27, where macOS always gets the whole swipe. The config is read strictly, so a config that sets it is an error until the line is dropped.

## 0.13

- The menu has an About scuttle item, with the version beside it, just above Check for Updates. It opens macOS's About panel with the version, the build and a link to the manual.

## 0.12

- `overview` (`mod-o` in the default config) shows every workspace on the focused display zoomed out, one row each, top to bottom, as in niri. It opens on the current workspace, centred, with the rows above and below fading away from it. Each row is its workspace as it is on screen, with the columns out of view shown faintly past its edges and counted. Arrows or `h` `j` `k` `l` move between windows and rows, scrolling a row sideways to show a column out of view, and Return switches to the window's workspace and focuses it; Esc, `mod-o` again or a click outside the rows closes it. It fades in and out, unless animations are off. Window images need Screen Recording; without it, windows show as their apps' icons.
- Workspaces can slide vertically when you switch between them, as in niri: set `[animations] workspace-switch = 'slide'`. The workspace being left slides out and the one arriving slides in, over `duration-ms`, while the menu bar and the Dock stay put. macOS has no such animation, so scuttle draws it from images of the two workspaces, which needs Screen Recording; macOS asks the first time. Until scuttle has it, the switch is instant. A workspace not yet on screen since scuttle started slides in as an image scuttle puts together from its windows over your desktop.

## 0.11

- The config is read strictly, and the forms older versions accepted are errors now instead of warnings. `[gaps] inner` must be a number, not `{ horizontal, vertical }`. Gaps and `[borders] width` must be 0 or more, and the width must be a finite number. `[workspace-to-display]` keys are plain numbers: `1`, not `01` or `+1`. With no warnings left, the menu bar no longer has a "Config warning" item. `scuttle doctor` still warns about missing bindings and `[workspace.N]` tables past the last workspace.
- A VMware Fusion window is tiled like any other. VMware fixes its window's size while its guest has the keyboard, so a window opened then, or found then when scuttle started, was taken for one that cannot be resized and left floating. In a glide it now takes its new size at the start, as other windows do, where it used to move at its old size and change at the end. While scuttle is in front for the few milliseconds it takes to resize it, the focused window is still the VMware one: a second command of the same binding no longer finds nothing focused, the border keeps its colour, and `focus-changed` does not run.
- A command scuttle does not know, in a binding, a `[[rules]]` `run` or a hook, is a config error now, shown with its key and line like any other. Before, the config loaded and the command was skipped when it would have run, and only `scuttle doctor` said so.
- `[swipe] vertical` is gone. A column holds one window, so a swipe up or down never had a window to focus and was always passed to macOS; it still is.
- A window's border goes as soon as the window starts to minimize, instead of staying on screen until the Dock's animation ended. A window coming back from the Dock gets its border when it arrives, not before.
- An app that is slow to answer as one of its windows opens holds up scuttle's key bindings for half a second at most. Before, scuttle could wait a second on each of the window's details it reads, several seconds in all.

## 0.10

- A new Safari window no longer covers part of the column on its right. Safari tells macOS how narrow its windows go only once another app is active, so in 0.9 its column was laid out too narrow until then. A window that refuses a size, and whose limits macOS does not have yet, is now asked once more for a smaller size at once: if it comes back the same, that is its minimum, and its neighbours make room right away.

## 0.9

- A column is never narrower than its window's minimum size or wider than its maximum, from the first time the window is placed. scuttle reads both from macOS, which most apps tell their limits. Until now a minimum was only worked out after the window had refused two different sizes, and overlapped its neighbour until then; a maximum was not known at all, and left a gap. Apps that tell macOS nothing are still found out the old way. `debug-state` lists the limits under `size-limits`.
- A new window wider than a column is shown whole. The strip was scrolled for the width a column has by default, before the window's minimum width was known, and the window's right edge was left off the display.
- `[gaps] inner` is one number, the gap between columns. The table form `{ horizontal = 8, vertical = 6 }` still loads, with a warning that `vertical` does nothing: it was the gap between windows stacked in a column, and a column holds one window.
- `debug-state` lists each workspace's columns under `layouts`. The key was `trees`.
- A window that was minimized when scuttle started is tiled when it is restored. It could be floated for good: for a quarter of a second after it leaves the Dock, macOS still describes it as a dialog.
- `maximize-column` and the other width commands work on a VMware Fusion window while its guest has the keyboard. VMware fixes the window's size then, and the command did nothing. scuttle now activates itself for a moment (about 20 ms), resizes the window and activates VMware again.
- Minimum window sizes are no longer saved by app. A size one window once refused to go below was applied to every window of its app from then on, in every session: a VMware window held at nearly the display's width for a moment left every VMware window that wide, and `maximize-column` with nothing to do. A minimum is now one window's, until it closes or scuttle quits. The saved file is removed.
- Switching between a window in macOS full screen and a workspace that isn't next to its Space is instant again. In 0.8 it slid past every workspace in between. The switch still slides when the two are next to each other.

## 0.8

- Quitting or disabling scuttle no longer hides a window on another window's full-screen Space. A window first seen in macOS full screen was "put back" there on quit even after it had left full screen, where it sat under the full-screen window and had no column when scuttle started again. A window in full screen is now left alone, and is put back once it is out.
- Switching between a workspace and a window in macOS full screen slides across instead of cutting from one to the other in a single frame, with Cmd-Tab, the Dock and the `workspace` commands. The slide takes about `[animations] duration-ms`, and is off with animations off or Reduce Motion on. On macOS 27 and later.
- Cmd-Tab away from an app in macOS full screen switches at once. It used to wait a quarter of a second first.

## 0.7

- macOS full screen is left alone by default: a window put in it (with the green button or Control-Command-F) goes to a Space of its own, as it does without scuttle, and gets a column again when it leaves full screen. Until now such a window was put back on its workspace and shown with scuttle's `fullscreen`. Set `block-native-fullscreen = true` to keep that behaviour.

## 0.6

- Borders hide when a click on the wallpaper reveals the desktop, as they do for Mission Control, and return with the windows. They used to stay up, and macOS slid each side of a border off to a different edge of the screen.
- Borders stay on their windows while they animate: a border is placed half a display frame after its window was moved instead of at the start of the frame, when the window had often not moved yet. On screen a moving window's border is now 1 to 6 points off on average, where it was 5 to 17.
- A border no longer trails behind as a thin line when its window changes width: its top and bottom are stretched to the window's width on every frame and redrawn once the window has arrived, instead of being redrawn on every frame.
- Much less work while windows animate, about a third of what 0.5 did, so commands and key presses during an animation are handled sooner.
- Dragging a tiled window by its title bar no longer freezes scuttle for about a second the first time the outlines of its tile and of the tile under the pointer show: borders kept still meanwhile, and a drop made then took a second to act.

## 0.5

- Smoother column swaps and small width changes: a window whose size changes by 16 points or less takes its new size at once while it glides, instead of being redrawn on every frame for a difference too small to see.
- Less work while windows animate: keeping borders on moving windows takes about half the time it did, so commands and key presses during an animation are handled sooner.
- A change of focus redraws the two borders that change colour in place, and asks the window server which window has focus once instead of twice.

## 0.4

- Borders keep up with moving windows: while a window animates, its border is placed on every frame where the window is, instead of trailing it by several frames.
- Smoother animations: they run at the display's full frame rate, take the configured `duration-ms` instead of trailing on for twice as long, and neighbouring columns no longer pull apart while they move.
- A border no longer flashes in the menu bar while its window is resized.
- Commands no longer wait up to half a second when they follow an animation closely, and borders stay closer to moving windows.
- **Edit Config…** in the menu opens the config file in your text editor.
- Borders stay visible and resize with their windows during animations, instead of disappearing until the window arrives.
- `scuttle version` prints the app's version when run through Homebrew's `scuttle` command, instead of `dev (0)`.

## 0.3

- Columns that fit on the display start at the left edge instead of being centered, so the first column stays in place when a width change makes the strip fit.

## 0.2

- New setting `[modifiers] mod`: the modifier for every default binding, `alt` by default. In a binding, `mod` stands for it, as in `mod-h`. With `mod = 'ctrl-alt'`, `mod-h` is Control-Option-H. The default bindings in new configs are written with `mod`. Bindings written with `alt` are unchanged, so existing configs work as before.
- The manual at [ahacop.github.io/scuttle](https://ahacop.github.io/scuttle/) is rewritten, and has a light, dark and system theme switch.

## 0.1

Forked from [dinky](https://github.com/mikker/Dinky) 0.30 and renamed scuttle.

- Scrolling is the only layout. The dwindle, fixed and master layouts, `workspace-layout`, `swap-with-master`, `default-layout`, per-workspace `layout`, `[master]` and drag-to-split (`[drag] split-trigger`, `split-delay-ms`) are gone.
- `switch-preset-column-width` (Alt-R) steps the focused column through `[scrolling] preset-column-widths`, niri's thirds by default.
- `maximize-column` (Alt-F) widens the focused column to the whole display and back. `fullscreen` moves to Alt-Shift-F, `layout floating tiling` to Alt-V.
- A lone column keeps its width, centred, instead of filling the display. `column-width` defaults to `0.5`.
- Fewer default bindings: Ctrl-Left/Right (macOS's own Space switching is back), Alt-6…9 and Alt-Shift-6…9 (past the 5 default workspaces) and Alt-Shift-N (`move-window-to-display next`) are gone. Add them to `[bindings]` to keep them.
- Releases are signed, notarized and published at [ahacop/scuttle](https://github.com/ahacop/scuttle/releases). Install with `brew install --cask ahacop/tap/scuttle`; Check for Updates in the menu installs new versions.
