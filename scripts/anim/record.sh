#!/usr/bin/env bash
# Records a build's benchmarks into benchmarks/<setup>/<version>.json: see record.py for what it takes.
# Usage: scripts/anim/record.sh <version|head> [--runs N] [--fresh] [--anchor] [animation...]   (just anim-record v0.24)
# Takes over the screen for about half a minute a run, on workspaces 3, 4 and 5, which must be empty; don't touch the
# mouse or keyboard meanwhile. Afterwards the scuttle that was running before is started again.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  pkill -f "bin/animtest" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
[[ -z "${ANIM_KEEP_SCUTTLE:-}" ]] && trap restore EXIT
python3 "$here/record.py" "$@"
