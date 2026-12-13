#!/usr/bin/env bash
# Benches this build against the last release, alternating them, and fails if this build animates clearly worse.
# Usage: scripts/anim/check.sh [runs of each under each condition, default 3]
# Three parts, about 25 minutes with three runs; `runs` of 5 or more also lets one command fail the check (check.py):
#   1. `glide` under six conditions, both builds: 36 runs of about 25 seconds, a quarter of an hour
#   2. `more`, the rest of what moves windows on one display, under MORE_CONDITIONS (default `ideal:glide
#      ideal:instant`), both builds: 12 runs, six minutes. MORE_CONDITIONS="" skips it
#   3. this build alone sliding between workspaces (anim.sh's slide, slide-windows and slide-more, two minutes),
#      failing on what slide.py fails. SLIDES="" skips that, or names others
# Takes over the screen meanwhile, on workspaces 3, 4 and 5, which must be empty; don't touch the mouse or keyboard.
# Afterwards the scuttle that was running before is started again. Leaves `report.html` beside the runs of parts 1
# and 2: the measures, each command's frames build under build, and its edges' paths (report.py).
#
# HEAD_APP: the build to check. Default: build/scuttle.app, bundled here first, signed with your Developer ID so the
#   Accessibility grant carries over.
# BASE_APP: what to compare with. Default: the latest GitHub release, downloaded once into build/anim-baseline/<tag>.
# OUT: where the runs go. Default: build/anim-check/<date>.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
root="$(cd "$here/../.." && pwd)"
runs="${1:-3}"
out="${OUT:-$root/build/anim-check/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"

if [[ -z "${HEAD_APP:-}" ]]; then
  identity="${IDENTITY:-$(security find-identity -v -p codesigning \
    | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application:.*/\1/p' | head -1)}"
  (cd "$root" && IDENTITY="${identity:--}" scripts/bundle.sh >/dev/null)
  HEAD_APP="$root/build/scuttle.app"
fi
if [[ -z "${BASE_APP:-}" ]]; then
  tag="$(gh release view -R ahacop/scuttle --json tagName --jq .tagName)"
  base_dir="$root/build/anim-baseline/$tag"
  if [[ ! -d "$base_dir/scuttle.app" ]]; then
    rm -rf "$base_dir"; mkdir -p "$base_dir"
    gh release download "$tag" -R ahacop/scuttle --pattern scuttle.app.zip --dir "$base_dir"
    ditto -x -k "$base_dir/scuttle.app.zip" "$base_dir"
  fi
  BASE_APP="$base_dir/scuttle.app"
fi
echo "==> head $HEAD_APP"
echo "==> base $BASE_APP"

# The scuttle running now, started again at the end however this exits.
running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
trap restore EXIT

export ANIM_BIN="$out/bin"
failed=0
# compare <animation> <out dir> <conditions>: both builds `runs` times under each condition, then check.py.
compare() {
  local animation="$1" dir_out="$2" conditions="$3" shown="${4:-}" i condition side sides dir
  mkdir -p "$dir_out"
  eval "$(python3 "$here/animations.py" shell "$animation")"
  for i in $(seq "$runs"); do
    # Alternating, so whatever else the Mac does in the meantime falls on both builds alike, and the one that goes
    # first changing every round, so going first does too.
    sides="base head"; (( i % 2 == 0 )) && sides="head base"
    for condition in $conditions; do
      for side in $sides; do
        app="$BASE_APP"; [[ $side == head ]] && app="$HEAD_APP"
        dir="$dir_out/$side-${condition/:/-}-$i"
        echo "==> $animation, run $i of $runs: $side, $condition"
        APP="$app" PROFILE="${condition%%:*}" RESIZE="${condition#*:}" ANIM_ANALYZER="$analyzer" NO_ANALYZE=1 \
          ANIM_ORDER="round $i, $side of '$sides'" "$here/run.sh" "$dir" "$scenario" >"$dir_out/log-${dir##*/}.txt" 2>&1 \
          || { code=$?; cat "$dir_out/log-${dir##*/}.txt"; exit "$code"; }
        sleep 1
      done
    done
  done
  for condition in $conditions; do
    echo "== $animation, $condition"
    python3 "$here/check.py" --base "$dir_out/base-${condition/:/-}"-[0-9]* --head "$dir_out/head-${condition/:/-}"-[0-9]* \
      ${shown:+--shown "$shown"} || failed=1
  done
  python3 "$here/report.py" "$dir_out" || true
}
# Each condition is a kind of test window and a resize setting (run.sh's PROFILE and RESIZE): a build that only
# animates well with windows that do all they are asked at once is not better.
compare glide "$out" "${CONDITIONS:-ideal:glide ideal:instant slow:glide shared:glide grid:glide minimum:glide}"
# The strip scrolling, resize, balance, scuttle's fullscreen, floating, a window closing and the drags: none of
# them was compared with the release while only `glide` was.
more="${MORE_CONDITIONS-ideal:glide ideal:instant}"
# `stray` and `orphans` are only shown for it: the 0.24 release reads 58 and 2 there, with a floating window and the
# drags' placeholders on screen, which borders.py takes for border pieces. Whether any of that is a border astray
# has not been looked into; `pstray`, read from the recording, is held as everywhere.
[[ -n "$more" ]] && compare more "$out/more" "$more" stray,orphans
unset ANIMATION
# The slide between workspaces is held to what must not happen (slide.py: a flash, a seam, a pop, a cut, a refused
# switch), not to the release: this build alone, once each. A slide that had got worse went out in a release while
# only the glides were checked.
for animation in ${SLIDES-slide slide-windows slide-more}; do
  echo "== $animation"
  HEAD_APP="$HEAD_APP" OUT="$out/$animation" "$here/anim.sh" "$animation" 1 || { [[ $? == 76 ]] && exit 76; failed=1; }
done
exit $failed
