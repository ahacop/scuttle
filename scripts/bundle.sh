#!/usr/bin/env bash
# Builds build/scuttle.app and signs it with a stable identity, so the Accessibility grant survives rebuilds.
# Usage: scripts/bundle.sh [--debug]
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION_SET="${VERSION:+1}"
VERSION="${VERSION:-0.0}"
BUILD="${BUILD:-1}"
# IDENTITY is the signing identity (security find-identity -p codesigning). Default: your Developer ID Application
# certificate, if the keychain has one. macOS knows a build signed with it by its bundle id and team, so the
# Accessibility and Screen Recording grants given once hold for every rebuild, wherever the bundle lies. Without one
# the build is signed ad hoc (-), which works, but macOS takes every rebuild for a new app, drops the grants and asks
# again: nothing unattended can use such a build.
if [[ -z "${IDENTITY:-}" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application:.*/\1/p' | head -1)"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY=-
    echo "bundle.sh: no Developer ID Application identity found; signing ad hoc, so macOS will ask for this build's grants again" >&2
  fi
fi
SIGN_FLAGS="${SIGN_FLAGS:-}"  # release packaging adds --options runtime --timestamp
CONFIG=release
[[ "${1:-}" == "--debug" ]] && CONFIG=debug

BUILD_FLAGS=(-c "$CONFIG" --jobs 4)
if [[ "$CONFIG" == release ]]; then
  # Apple silicon only: Intel Macs are no longer supported, and stay on 0.13.
  BUILD_FLAGS+=(--arch arm64)
fi
swift build "${BUILD_FLAGS[@]}"

# Spotlight offers every scuttle.app it finds as an app to open. It skips folders named *.noindex and doesn't follow
# links, so build/ is a link to one. A build/ that is already a folder is left as it is.
[[ -e build ]] || { mkdir -p build.noindex && ln -s build.noindex build; }
APP=build/scuttle.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)/scuttle" "$APP/Contents/MacOS/scuttle"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"
# Only release packaging sets VERSION. Local builds drop the Sparkle feed, so they never offer to replace
# themselves with the latest release.
if [[ -z "${VERSION_SET:-}" ]]; then
  plutil -remove SUFeedURL "$APP/Contents/Info.plist"
fi

# The app icon: Resources/Scuttle.icon (Icon Composer) compiled into Assets.car and an icns fallback.
ICON_OUT="$(mktemp -d)"
xcrun actool "$PWD/Resources/Scuttle.icon" --compile "$ICON_OUT" --platform macosx --minimum-deployment-target 27.0 \
  --app-icon Scuttle --include-all-app-icons --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null
mkdir -p "$APP/Contents/Resources"
cp "$ICON_OUT/Assets.car" "$ICON_OUT/Scuttle.icns" "$APP/Contents/Resources/"
plutil -replace CFBundleIconFile -string Scuttle "$APP/Contents/Info.plist"
plutil -replace CFBundleIconName -string Scuttle "$APP/Contents/Info.plist"
rm -rf "$ICON_OUT"

# Sparkle.framework from the resolved SwiftPM artifact; the linker rpath finds it here.
SPARKLE_SRC="$(find .build/artifacts -maxdepth 6 -path '*macos-arm64_x86_64/Sparkle.framework' | head -1)"
[[ -n "$SPARKLE_SRC" ]] || { echo 'Sparkle.framework not found in .build/artifacts' >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_SRC" "$APP/Contents/Frameworks/Sparkle.framework"

if [[ "$CONFIG" == release ]]; then
  scripts/check-arch.sh "$APP"
fi

# Sign inside out: Sparkle's helpers, the framework, then the app.
sign() { codesign --force $SIGN_FLAGS --sign "$IDENTITY" "$1"; }
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
for item in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate Sparkle; do
  sign "$SPARKLE/Versions/Current/$item"
done
sign "$SPARKLE"
sign "$APP"
echo "built $APP ($CONFIG, $VERSION build $BUILD)"
