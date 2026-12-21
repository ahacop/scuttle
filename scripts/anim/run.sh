#!/usr/bin/env bash
# Records scuttle animating three test windows on workspace 5, then analyzes it.
# Usage: scripts/anim/run.sh <out dir> [scenario file] [draw delay ms]. SCENARIO names the scenario too, which is how
# ab.sh and check.sh are given one: scenario.txt by default, scenario-more.txt for the rest of what scuttle animates.
# Takes over the screen for about 15 seconds and returns to the workspace it started on.
#
# PROFILE says what the test windows are like (default `ideal`), since a change that suits an app that does all it
# is asked at once can be wrong for one that doesn't:
#   ideal    three apps, one window each, drawn at once
#   slow     each redraw takes 25 ms, so a new size shows late and writes queue up behind it
#   grid     the first window only takes widths in steps of 120 points, as a terminal does
#   minimum  the first window refuses to be narrower than 40% of the screen
#   shared   the three windows belong to one app, which takes their frames one after another
# FULLSCREEN=1 adds a fourth window, F, in macOS's native full screen, for scenarios that switch to it and back with
# `activate` (scenario-fullscreen.txt); switch.py measures those. macOS puts the full-screen Space after the last
# workspace's. WORKSPACE is the workspace the test windows are put on, 5 by default: an earlier one, which must be
# empty too, leaves Spaces between them and F.
# OTHER=<n> puts two more windows, D and E, on workspace n, which must be empty too, so that a switch between it and
# the test windows' workspace has windows on both sides (scenario-slide.txt; slide.py then measures `bare`).
# RESIZE is `[animations] resize`: glide (default) or instant. CONFIG_SET adds settings, as config.py takes them.
# NO_ANALYZE=1 records without measuring. ANIM_SKIP_PREFLIGHT=1 records where manifest.py's check would refuse.
# A run with a window over it that is none of its own (a permission prompt, say), without scuttle's Screen Recording
# grant or without a recording exits 76 and leaves an invalid.txt saying why; nothing measures it. See valid.py.
# Every run leaves a manifest.json: the build, the Mac, its display and load, and all that was asked here.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
out="$1"; scenario="${2:-${SCENARIO:-$here/scenario.txt}}"; delay="${3:-0}"
mkdir -p "$out"
# scuttle is started by `open`, in another directory, and writes its logs here.
out="$(cd "$out" && pwd)"
bin="${ANIM_BIN:-$out/bin}"
mkdir -p "$bin"
profile="${PROFILE:-ideal}"
workspace="${WORKSPACE:-5}"
[[ "$profile" == slow && "$delay" == 0 ]] && delay=25
for tool in animtest animbench; do
  [[ "$bin/$tool" -nt "$here/$tool.swift" ]] || swiftc -O "$here/$tool.swift" -o "$bin/$tool"
done
# Listing devices always exits non-zero, so its status is ignored.
screen="$( (ffmpeg -hide_banner -f avfoundation -list_devices true -i "" 2>&1 || true) | sed -n 's/.*\[\([0-9]*\)\] Capture screen 0.*/\1/p' | head -1)"
# A drag takes about a second of its own.
seconds="$(awk '/^sleep/{s+=$2} /^drag/{s+=1} END{print int(s+3)}' "$scenario")"

# With APP set to a scuttle.app (such as build/scuttle.app), restart scuttle from it with its animation log on.
if [[ -n "${APP:-}" ]]; then
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  # Quitting restores windows first and can wait a second or more on an app that doesn't answer: a scuttle
  # started before the old one is gone exits as already running.
  for _ in $(seq 50); do pgrep -f "scuttle.app/Contents/MacOS/scuttle" >/dev/null || break; sleep 0.1; done
  sleep 0.8
  # Yours, with the borders and gaps the recording is read by: see config.py.
  python3 "$here/config.py" "$out/scuttle.toml" "animations.resize=${RESIZE:-glide}" ${CONFIG_SET:-}
  open --env SCUTTLE_CONFIG="$out/scuttle.toml" --env SCUTTLE_ANIM_LOG="$out/scuttle.log" --env SCUTTLE_BORDER_LOG="$out/borders.log" --env SCUTTLE_AX_LOG="$out/ax.log" --env SCUTTLE_EVENT_LOG="$out/events.log" ${APP_ENV:-} "$APP"
  for _ in $(seq 50); do scuttle version >/dev/null 2>&1 && scuttle list-workspaces >/dev/null 2>&1 && break; sleep 0.2; done
  sleep 1.5
fi
# Nothing is recorded where the measures would be wrong: Reduce Motion, a display not at 60 Hz, or windows already
# on a workspace the run uses. See manifest.py.
if [[ -z "${ANIM_SKIP_PREFLIGHT:-}" ]]; then
  python3 "$here/manifest.py" check "$scenario" "$workspace" ${OTHER:-} || exit 1
fi
python3 "$here/manifest.py" write "$out" "$scenario"
# Where scuttle's own log stands now: what it says from here on is this run's (valid.py reads it for a refused grant).
said_from="$(stat -f %z "$HOME/Library/Logs/scuttle.log" 2>/dev/null || echo 0)"
orig="$(scuttle list-workspaces --focused)"
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; scuttle workspace "$orig" >/dev/null 2>&1 || true; }
trap cleanup EXIT
if [[ -n "${OTHER:-}" ]]; then
  # Two columns on the other workspace, in colours of their own, so a switch has windows to leave and to arrive at.
  scuttle workspace "$OTHER" >/dev/null; sleep 0.8
  for spec in "D #fdd835" "E #e0e0e0"; do
    set -- $spec
    "$bin/animtest" "$1" "$2" "$out/draw-$1.log" "$delay" & pids+=($!)
    sleep 0.9
  done
  for _ in $(seq 50); do
    [[ "$(scuttle list-windows --workspace "$OTHER" --format '%{app-name} %{window-layout}' | grep -c '^animtest tiling$')" == 2 ]] && break
    sleep 0.2
  done
fi
scuttle workspace "$workspace" >/dev/null; sleep 0.8
if [[ "$profile" == shared ]]; then
  "$bin/animtest" A,B,C "#d81b60,#00a651,#ff8f00" "$out/draw-{}.log" "$delay" & pids+=($!)
  sleep 2.7
else
  # pixels.py finds the windows in the recording by these colours.
  for spec in "A #d81b60" "B #00a651" "C #ff8f00"; do
    set -- $spec
    quirk=()
    [[ "$profile" == grid && "$1" == A ]] && quirk=(ANIMTEST_GRID=120)
    [[ "$profile" == minimum && "$1" == A ]] && quirk=(ANIMTEST_MIN_SHARE=0.4)
    # An empty array is unset to bash 3.2, which macOS ships.
    env ${quirk[@]+"${quirk[@]}"} "$bin/animtest" "$1" "$2" "$out/draw-$1.log" "$delay" & pids+=($!)
    sleep 0.9
  done
fi
echo "$profile ${RESIZE:-glide}" > "$out/profile.txt"
# New windows get up to a second to settle before they are tiled; wait until all three are.
for _ in $(seq 50); do
  [[ "$(scuttle list-windows --workspace "$workspace" --format '%{app-name} %{window-layout}' | grep -c '^animtest tiling$')" == 3 ]] && break
  sleep 0.2
done
scuttle list-windows --workspace "$workspace" --format '%{app-name} %{window-layout}'
if [[ -n "${FULLSCREEN:-}" ]]; then
  # It opens on the workspace, takes itself to a full-screen Space, and the display follows it there.
  ANIMTEST_FULLSCREEN=1 "$bin/animtest" F "#1565c0" "$out/draw-F.log" & pids+=($!)
  sleep 3
  scuttle workspace "$workspace" >/dev/null
  for _ in $(seq 25); do [[ "$(scuttle list-workspaces --focused)" == "$workspace" ]] && break; sleep 0.2; done
  sleep 1.2
fi
scuttle focus left >/dev/null || true; scuttle focus left >/dev/null || true; sleep 0.8

ffmpeg -hide_banner -loglevel error -y -f avfoundation -framerate 60 -pixel_format nv12 -capture_cursor 0 -i "$screen:none" -t "$seconds" \
  -c:v libx264 -preset ultrafast -crf 20 -pix_fmt yuv420p "$out/screen.mp4" &
ff=$!
sleep 0.6
ANIMTEST="$bin/animtest" "$bin/animbench" "$out" "$scenario"
wait "$ff" || true
cleanup; trap - EXIT
# A run that recorded something else than the animation is not measured, and the session stops here rather than
# record more of the same: a prompt nobody is there to answer stays up. See valid.py.
now="$(stat -f %z "$HOME/Library/Logs/scuttle.log" 2>/dev/null || echo 0)"
[[ "$now" -lt "$said_from" ]] && said_from=0
tail -c "+$((said_from + 1))" "$HOME/Library/Logs/scuttle.log" > "$out/scuttle-said.log" 2>/dev/null || true
python3 "$here/valid.py" "$out" || exit 76
# NO_ANALYZE=1 leaves the measuring to the caller, as anim.sh does with each animation's own analyzer.
if [[ -z "${NO_ANALYZE:-}" ]]; then
  python3 "$here/analyze.py" "$out"
  if grep -q '^activate' "$scenario"; then python3 "$here/switch.py" "$out"; fi
fi
