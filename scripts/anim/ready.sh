#!/usr/bin/env bash
# Run this while you are at the Mac, before leaving it to record on its own: it makes macOS ask now for whatever it
# would otherwise ask for in the middle of an unattended session, and says whether both apps may take the screen.
# Usage: scripts/anim/ready.sh   (just anim-ready)
#
# Not a recording: no window opens, nothing moves and the running scuttle is left alone. Each of the two apps that
# take the screen in a recording takes one picture of it:
#   - the recorder: ffmpeg, one frame. macOS counts it as the app this is run from (the terminal, or Claude), so run
#     this from the app the recordings will be started from: a grant given to another app is not this one's
#   - scuttle: build/scuttle.app, opened as an app for a moment to run `scuttle debug screen-recording`. Every build
#     signed with your Developer ID is one app to macOS, so this stands for every rebuild, the releases compared with
#     and the scuttle already running
# macOS asks when an app takes the screen, not before: a first request, or its periodic "allow again?" for an app
# that records the screen. Answer what comes up and run this again until it prints READY.
#
# What it cannot do: tell when macOS will next ask again. That schedule is macOS's own, by app and by date, and its
# record is not readable. A prompt that falls due later still stops the session at that run (valid.py).
#
# HEAD_APP: the bundle to ask through. Default: build/scuttle.app, bundled here first.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
ready=1

# The recorder. Asking is what puts up macOS's first prompt; the frame is what its "allow again?" waits for.
if python3 -c "
import ctypes, sys
cg = ctypes.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
cg.CGRequestScreenCaptureAccess.restype = ctypes.c_bool
sys.exit(0 if cg.CGPreflightScreenCaptureAccess() or cg.CGRequestScreenCaptureAccess() else 1)"; then
  screen="$(ffmpeg -hide_banner -f avfoundation -list_devices true -i "" 2>&1 | sed -n 's/.*\[\([0-9]*\)\] Capture screen 0.*/\1/p' | head -1)"
  ffmpeg -hide_banner -loglevel error -y -f avfoundation -framerate 60 -capture_cursor 0 -i "${screen:-1}:none" \
    -frames:v 1 "$out/frame.png" >"$out/ffmpeg.log" 2>&1 &
  pid=$!
  for _ in $(seq 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  if [[ -s "$out/frame.png" ]]; then
    echo "recorder: ok"
  else
    echo "recorder: ffmpeg got no frame of the screen in 10 seconds: $(tail -1 "$out/ffmpeg.log" 2>/dev/null)"
    ready=0
  fi
else
  echo "recorder: the app this runs from has no Screen Recording grant. macOS has just asked, or lists the app under"
  echo "          System Settings > Privacy & Security > Screen & System Audio Recording. Allow it, reopen the app if"
  echo "          macOS says so."
  ready=0
fi

# scuttle, opened as the bundle so that macOS counts the picture as scuttle's and not as this app's.
if [[ -z "${HEAD_APP:-}" ]]; then
  (cd "$root" && scripts/bundle.sh >"$out/bundle.log" 2>&1) || { tail -5 "$out/bundle.log"; echo "NOT READY: the bundle could not be built"; exit 1; }
  HEAD_APP="$root/build/scuttle.app"
fi
if codesign -dv "$HEAD_APP" 2>&1 | grep -q "Signature=adhoc"; then
  echo "scuttle:  $HEAD_APP is signed ad hoc, so macOS takes every build for a new app; sign it with a Developer ID"
  ready=0
else
  : >"$out/scuttle.txt"
  open -n -W -g --stdout "$out/scuttle.txt" --stderr "$out/scuttle.txt" "$HEAD_APP" --args debug screen-recording
  if grep -q "^screen-recording: ok" "$out/scuttle.txt"; then
    echo "scuttle:  ok"
  else
    echo "scuttle:  $(grep "^screen-recording:" "$out/scuttle.txt" || echo "no answer from $HEAD_APP")"
    ready=0
  fi
fi

if [[ $ready == 1 ]]; then
  echo "READY: the recorder and scuttle each took a picture of the screen."
else
  echo "NOT READY: answer what macOS asked and run this again."
  exit 1
fi
