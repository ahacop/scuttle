#!/usr/bin/env bash
# Benches this build and fails if it animates clearly worse than the last release, whose numbers are kept
# (benchmarks/, store.py) and not recorded again.
# Usage: scripts/anim/check.sh [runs under each condition, default 3]   (just anim-check)
#   1. the release: recorded only where the store has too few runs of it for this setup (a new Mac, macOS or
#      display, a changed scenario or measure). Otherwise one run of it, kept nowhere, is set against its kept runs:
#      if the Mac reads differently today, another session of the release is recorded and compared with instead
#   2. this build, every entry of record.py's plan: `glide` under six conditions, `more` under two, the three
#      slides and the switch to native full screen. Twelve entries of about half a minute, `runs` times: a quarter
#      of an hour with three
#   3. check.py --store: each animation against the release's, the slides held to what slide.py fails
# `runs` of 5 or more also lets one command fail the check (check.py).
# Takes over the screen meanwhile, on workspaces 3, 4 and 5, which must be empty; don't touch the mouse or keyboard.
# Afterwards the scuttle that was running before is started again. A run a window got in the way of ends it with
# exit 76. Both builds run with the harness's config alone, not yours (record.py).
#
# HEAD_APP: the build to check. Default: build/scuttle.app, bundled here first.
# BASE: the release to compare with. Default: the latest on GitHub.
# RECORD_AS: a version to keep this build's numbers under if the check passes, as release.sh does for the release
#   it is about to cut: benchmarks/<setup>/<RECORD_AS>.json.
# OUT: where this build's numbers and the report go. Default: build/anim-check/<date>.
# To record two builds in turns instead, as this did before the store, use ab.sh.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/awake.sh"
root="$(cd "$here/../.." && pwd)"
runs="${1:-3}"
out="${OUT:-$root/build/anim-check/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out"

if [[ -z "${HEAD_APP:-}" ]]; then
  (cd "$root" && scripts/bundle.sh >/dev/null) || exit 1
  HEAD_APP="$root/build/scuttle.app"
fi
base="${BASE:-$(gh release view -R ahacop/scuttle --json tagName --jq .tagName)}" || exit 1
[[ -n "$base" ]] || { echo "no release to compare with" >&2; exit 1; }
base_file="$(python3 -c "import sys; sys.path.insert(0, '$here'); import store; print(store.path('$base'))")"
echo "==> head $HEAD_APP"
echo "==> base $base, kept in $base_file"

# The scuttle running now, started again at the end however this exits.
running="$(ps -axo command= | sed -n 's|^\(/.*scuttle\.app\)/Contents/MacOS/scuttle$|\1|p' | head -1)"
restore() {
  pkill -f "scuttle.app/Contents/MacOS/scuttle" || true
  pkill -f "bin/animtest" || true
  sleep 0.8
  [[ -n "$running" ]] && open "$running"
}
trap restore EXIT
export ANIM_KEEP_SCUTTLE=1

session=()
if [[ -f "$base_file" ]]; then
  "$here/record.sh" "$base" --anchor
  status=$?
  if [[ $status == 3 ]]; then
    echo "==> recording $base again today, to compare with that"
    "$here/record.sh" "$base" --runs "$runs" --fresh || exit $?
    session=(--base-session last)
  elif [[ $status != 0 ]]; then
    exit $status
  fi
fi
# What the store lacks of the release for this setup: all of it the first time, nothing most times.
"$here/record.sh" "$base" --runs "$runs" || exit $?

echo "==> this build"
"$here/record.sh" head --app "$HEAD_APP" --as "${RECORD_AS:-head}" --file "$out/head.json" --runs "$runs" || exit $?

python3 "$here/check.py" --store "$base_file" "$out/head.json" ${session[@]+"${session[@]}"} | tee "$out/check.txt"
status=${PIPESTATUS[0]}
python3 "$here/report.py" --store "$base_file" "$out/head.json" "$out" || true
if [[ $status == 0 && -n "${RECORD_AS:-}" ]]; then
  kept="$(dirname "$base_file")/$RECORD_AS.json"
  cp "$out/head.json" "$kept"
  echo "==> kept as $kept"
fi
exit "$status"
