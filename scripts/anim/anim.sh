#!/usr/bin/env bash
# Records one of scuttle's animations with this build and measures it with that animation's own analyzer, so work on
# one animation doesn't wait on recordings of the others. Fails if the analyzer finds a failure.
# Usage: scripts/anim/anim.sh <animation> [runs, default 1]
#
# An animation is one of animations.py's (run it for the list): one behaviour each (presets, retarget, resize, scroll,
# swap, open, float, scuttle-fullscreen, drag, fullscreen, slide, slide-windows) or several at once (glide, more,
# slide-more). A path to a scenario file of your own is recorded too, and measured by analyze.py.
#
# Takes over the screen for about 15 to 30 seconds a run, on workspace 5 (and 4 for `slide`), which must be empty; don't
# touch the mouse or keyboard meanwhile. Afterwards the scuttle that was running before is started again.
# PROFILE and RESIZE are passed to run.sh. To compare two builds on one animation, use ab.sh with ANIMATION; with the
# last release under every condition, check.sh.
#
# HEAD_APP: the build to record. Default: build/scuttle.app, bundled here first, signed with your Developer ID so the
#   Accessibility grant carries over. `slide` needs Screen Recording too: macOS asks the first time, and the switches cut
#   until it is granted and scuttle reopened, which the next run does.
# OUT: where the runs go. Default: build/anim/<animation>-<date>.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
root="$(cd "$here/../.." && pwd)"
animation="${1:?usage: anim.sh <animation> [runs]; scripts/anim/animations.py lists them}"
runs="${2:-1}"

eval "$(python3 "$here/animations.py" shell "$animation")"
export CONFIG_SET="$animation_config ${CONFIG_SET:-}" ANIM_ANALYZER="$analyzer"

out="${OUT:-$root/build/anim/$animation-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"
if [[ -z "${HEAD_APP:-}" ]]; then
  identity="${IDENTITY:-$(security find-identity -v -p codesigning \
    | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application:.*/\1/p' | head -1)}"
  (cd "$root" && IDENTITY="${identity:--}" scripts/bundle.sh >/dev/null)
  HEAD_APP="$root/build/scuttle.app"
fi
echo "==> $animation with $HEAD_APP"

# The scuttle running now, started again at the end however this exits.
running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
trap restore EXIT

export ANIM_BIN="$out/bin"
status=0
for i in $(seq "$runs"); do
  dir="$out/run-$i"
  echo "==> run $i of $runs"
  APP="$HEAD_APP" NO_ANALYZE=1 "$here/run.sh" "$dir" "$scenario" >"$out/log-run-$i.txt" 2>&1 \
    || { code=$?; cat "$out/log-run-$i.txt"; exit "$code"; }
  python3 "$here/$analyzer" "$dir" || status=1
  sleep 1
done
echo "==> $out"
exit "$status"
