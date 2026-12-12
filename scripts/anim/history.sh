#!/usr/bin/env bash
# Records every animation with each of several releases in turn, round after round, to see how the measures changed
# from release to release. history.py reads what it leaves.
# Usage: scripts/anim/history.sh <out dir> <rounds> <tag>...
#   scripts/anim/history.sh build/anim-history/today 3 v0.12 v0.13 v0.23
# A round is every animation with every release, the releases alternating within an animation so that whatever else
# the Mac does falls on all of them alike. A run that is already there is kept, so a session that stopped can go on.
# Each release is downloaded once into build/anim-baseline/<tag>. They all run with the default config and the
# harness's settings (config.py), not yours: an older release doesn't know every key of a newer config.
# Takes over the screen for about half a minute a run, on workspaces 3, 4 and 5, which must be empty; don't touch the
# mouse or keyboard meanwhile. Afterwards the scuttle that was running before is started again.
# ANIMATIONS: which to record, of anim.sh's. Default: glide more fullscreen slide-windows slide-more.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
root="$(cd "$here/../.." && pwd)"
out="${1:?usage: history.sh <out dir> <rounds> <tag>...}"; rounds="${2:?rounds}"; shift 2
mkdir -p "$out"; out="$(cd "$out" && pwd)"
animations="${ANIMATIONS:-glide more fullscreen slide-windows slide-more}"

for tag in "$@"; do
  dir="$root/build/anim-baseline/$tag"
  if [[ ! -d "$dir/scuttle.app" ]]; then
    mkdir -p "$dir"
    gh release download "$tag" -R ahacop/scuttle --pattern scuttle.app.zip --dir "$dir" --clobber || exit 1
    ditto -x -k "$dir/scuttle.app.zip" "$dir"
  fi
done

running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
trap restore EXIT

: > "$out/base.toml"
export ANIM_BASE_CONFIG="$out/base.toml" ANIM_BIN="$out/bin" NO_ANALYZE=1
for round in $(seq "$rounds"); do
  for animation in $animations; do
    unset FULLSCREEN OTHER; set=""
    case "$animation" in
      glide)      scenario=scenario.txt ;;
      more)       scenario=scenario-more.txt ;;
      swap)       scenario=scenario-swap.txt ;;
      fullscreen) scenario=scenario-fullscreen.txt ; export FULLSCREEN=1 ;;
      slide)      scenario=scenario-slide.txt ;      set="animations.workspace-switch=slide" ;;
      slide-windows) scenario=scenario-slide.txt ;   set="animations.workspace-switch=slide" ; export OTHER=4 ;;
      slide-more) scenario=scenario-slide-more.txt ; set="animations.workspace-switch=slide" ; export OTHER=4 ;;
      *) echo "unknown animation '$animation'" >&2; exit 2 ;;
    esac
    for tag in "$@"; do
      dir="$out/$animation/$tag-$round"
      [[ -f "$dir/done" ]] && continue
      if ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q '<true/>'; then
        echo "the screen is locked; stopping" >&2; exit 75
      fi
      echo "==> $(date +%H:%M:%S) round $round of $rounds: $animation, $tag"
      mkdir -p "$out/$animation"
      if APP="$root/build/anim-baseline/$tag/scuttle.app" CONFIG_SET="$set" "$here/run.sh" "$dir" "$here/$scenario" \
          >"$out/$animation/log-$tag-$round.txt" 2>&1; then
        touch "$dir/done"
      else
        echo "    failed: $out/$animation/log-$tag-$round.txt"
        pkill -f "bin/animtest" || true
      fi
      sleep 1
    done
  done
done
