#!/usr/bin/env bash
# Records one of scuttle's animations with this build and measures it with that animation's own analyzer, so work on
# one animation doesn't wait on recordings of the others. Fails if the analyzer finds a failure.
# Usage: scripts/anim/anim.sh <animation> [runs, default 1]
#
#   glide       windows gliding to their tiles: presets, maximize, a retarget, a swap, a window opening
#               (scenario.txt; analyze.py, borders included)
#   more        the rest of what moves windows on one display (scenario-more.txt; analyze.py)
#   swap        the column swap alone, six times (scenario-swap.txt; analyze.py)
#   fullscreen  switching to and from a window in macOS's native full screen (scenario-fullscreen.txt; switch.py)
#   slide       `workspace-switch = 'slide'` between workspace 4, empty, and 5 (scenario-slide.txt; slide.py)
#   slide-windows  the same with windows on workspace 4 too, as a switch between two workspaces in use is
#               (scenario-slide.txt with OTHER=4; slide.py)
#   slide-more  the rest of what slides: two workspaces away, `workspace prev` and `next`, a switch while one
#               still slides, `move-window-to-workspace --follow` (scenario-slide-more.txt with OTHER=4; slide.py).
#               Workspace 3 must be empty too
#
# Takes over the screen for about 15 to 30 seconds a run, on workspace 5 (and 4 for `slide`), which must be empty; don't
# touch the mouse or keyboard meanwhile. Afterwards the scuttle that was running before is started again.
# PROFILE and RESIZE are passed to run.sh. To compare with the last release under every condition, use check.sh.
#
# HEAD_APP: the build to record. Default: build/scuttle.app, bundled here first, signed with your Developer ID so the
#   Accessibility grant carries over. `slide` needs Screen Recording too: macOS asks the first time, and the switches cut
#   until it is granted and scuttle reopened, which the next run does.
# OUT: where the runs go. Default: build/anim/<animation>-<date>.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
root="$(cd "$here/../.." && pwd)"
animation="${1:?usage: anim.sh <glide|more|swap|fullscreen|slide|slide-windows|slide-more> [runs]}"
runs="${2:-1}"

case "$animation" in
  glide)      scenario=scenario.txt ;            analyzers="analyze.py" ;;
  more)       scenario=scenario-more.txt ;       analyzers="analyze.py" ;;
  swap)       scenario=scenario-swap.txt ;       analyzers="analyze.py" ;;
  fullscreen) scenario=scenario-fullscreen.txt ; analyzers="switch.py" ; export FULLSCREEN=1 ;;
  slide)      scenario=scenario-slide.txt ;      analyzers="slide.py"
              export CONFIG_SET="animations.workspace-switch=slide ${CONFIG_SET:-}" ;;
  slide-windows) scenario=scenario-slide.txt ;   analyzers="slide.py" ; export OTHER=4
              export CONFIG_SET="animations.workspace-switch=slide ${CONFIG_SET:-}" ;;
  slide-more) scenario=scenario-slide-more.txt ; analyzers="slide.py" ; export OTHER=4
              export CONFIG_SET="animations.workspace-switch=slide ${CONFIG_SET:-}" ;;
  *) echo "unknown animation '$animation': glide, more, swap, fullscreen, slide, slide-windows or slide-more" >&2; exit 2 ;;
esac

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
  APP="$HEAD_APP" NO_ANALYZE=1 "$here/run.sh" "$dir" "$here/$scenario" >"$out/log-run-$i.txt" 2>&1 \
    || { cat "$out/log-run-$i.txt"; exit 1; }
  for analyzer in $analyzers; do python3 "$here/$analyzer" "$dir" || status=1; done
  sleep 1
done
echo "==> $out"
exit "$status"
