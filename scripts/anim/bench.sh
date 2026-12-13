#!/usr/bin/env bash
# Records the scenario several times and prints each measure's mean and range across the runs.
# Usage: scripts/anim/bench.sh <out dir> [runs, default 3] [scenario]
# With APP set, scuttle is restarted from it (with its logs on) before every run.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
out="$1"; runs="${2:-3}"; scenario="${3:-${SCENARIO:-$here/scenario.txt}}"
mkdir -p "$out"
export ANIM_BIN="${ANIM_BIN:-$out/bin}"
for i in $(seq "$runs"); do
  # With APP set every run restarts scuttle, so each has its own logs: a scuttle left running would write every
  # run's steps to the first run's log, and the later runs would be measured by the earlier ones'.
  "$here/run.sh" "$out/run$i" "$scenario" >/dev/null 2>&1
  sleep 1
done
python3 "$here/compare.py" "$out"/run*
