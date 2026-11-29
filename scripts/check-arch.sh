#!/usr/bin/env bash
# Fail before signing/notarizing unless scuttle is built for Apple silicon alone and every bundled Sparkle executable
# can run there. An Intel slice in scuttle's executable would have the appcast offer the update to Intel Macs again.
set -euo pipefail
app="${1:?Usage: scripts/check-arch.sh path/to/scuttle.app}"
archs="$(lipo -archs "$app/Contents/MacOS/scuttle")"
[[ "$archs" == arm64 ]] || { echo "scuttle is built for '$archs', not arm64 alone" >&2; exit 1; }
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
for binary in \
  "$sparkle/Sparkle" \
  "$sparkle/Autoupdate" \
  "$sparkle/Updater.app/Contents/MacOS/Updater" \
  "$sparkle/XPCServices/Downloader.xpc/Contents/MacOS/Downloader" \
  "$sparkle/XPCServices/Installer.xpc/Contents/MacOS/Installer"; do
  lipo "$binary" -verify_arch arm64
done
