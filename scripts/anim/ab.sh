#!/usr/bin/env bash
# Records several builds or settings in turn and prints each one's measures across its runs, side by side.
# Usage: scripts/anim/ab.sh <out dir> <runs of each> <name>=<scuttle.app>[::<open flags>]...
#   scripts/anim/ab.sh /tmp/ab 3 base=build/ab/base/scuttle.app head=build/scuttle.app \
#     "untracked=build/scuttle.app::--env SCUTTLE_NO_BORDER_TRACKING=1"
# ANIMATION is what to record, one of animations.py's or a scenario file: `ANIMATION=resize` records only the resizes,
# `ANIMATION=slide-windows` the slide between workspaces, each measured by its own analyzer. Default `glide`.
# CONDITIONS lists what to record them under, as `<profile>:<resize>` (run.sh's PROFILE and RESIZE), default
# `ideal:glide`. A change is only better if it is no worse under any of them:
#   CONDITIONS="ideal:glide ideal:instant slow:glide shared:glide grid:glide minimum:glide" scripts/anim/ab.sh ...
# The builds take turns, and the turn order is reversed every other round (A B, B A, A B, ...): whatever the Mac does
# meanwhile, and whatever recording first or second does to a run, falls on all of them alike.
# Leaves `report.html` in the out directory: the measures, each command's frames build under build, and its edges'
# paths drawn over each other (report.py).
# Takes over the screen for about 25 seconds a run (workspace 5, which must be empty); don't touch the mouse or
# keyboard meanwhile. Afterwards the scuttle that was running before is started again.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
out="$1"; runs="$2"; shift 2
mkdir -p "$out"
conditions="${CONDITIONS:-ideal:glide}"
# SCENARIO, a scenario file, is what ANIMATION was before there were names.
eval "$(python3 "$here/animations.py" shell "${ANIMATION:-${SCENARIO:-glide}}")"
export CONFIG_SET="$animation_config ${CONFIG_SET:-}" ANIM_ANALYZER="$analyzer" NO_ANALYZE=1

running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
trap restore EXIT

export ANIM_BIN="$out/bin"
for i in $(seq "$runs"); do
  # Reversed every other round.
  order=("$@")
  if (( i % 2 == 0 )); then
    order=()
    for variant in "$@"; do order=("$variant" ${order[@]+"${order[@]}"}); done
  fi
  for condition in $conditions; do
    turn=0
    for variant in "${order[@]}"; do
      name="${variant%%=*}"; rest="${variant#*=}"
      app="${rest%%::*}"; flags=""; [[ "$rest" == *::* ]] && flags="${rest#*::}"
      dir="$out/$name-${condition/:/-}-$i"
      turn=$((turn + 1))
      echo "==> run $i of $runs: $name, $condition"
      APP="$(cd "$app" && pwd)" APP_ENV="$flags" PROFILE="${condition%%:*}" RESIZE="${condition#*:}" ANIM_ORDER="round $i, turn $turn" \
        "$here/run.sh" "$dir" "$scenario" >"$out/log-${dir##*/}.txt" 2>&1 || { code=$?; cat "$out/log-${dir##*/}.txt"; exit "$code"; }
      sleep 1
    done
  done
done
for condition in $conditions; do
  for variant in "$@"; do
    name="${variant%%=*}"
    echo "== $name, $condition"
    python3 "$here/compare.py" "$out/$name-${condition/:/-}"-[0-9]*
  done
done
echo
python3 "$here/table.py" "$out"
python3 "$here/report.py" "$out"
