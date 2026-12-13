build:
    swift build --jobs 4

# The Swift tests, the script tests CI runs too, and those that need ffmpeg, which CI does not run.
test:
    swift test --jobs 4
    python3 -m unittest discover -s scripts/tests -v
    python3 -m unittest discover -s scripts/tests-ffmpeg -v

bundle *flags:
    scripts/bundle.sh {{flags}}

# Debug bundle, replace any running scuttle, and run attached so logs stream here (fut's run extension uses this).
run: kill
    scripts/bundle.sh --debug
    ./build/scuttle.app/Contents/MacOS/scuttle

kill:
    pkill -f "scuttle.app/Contents/MacOS/scuttle" || true

# Build, sign, notarize and zip a release into dist/, with its appcast and cask, without publishing. See RELEASING.md.
package version:
    scripts/package-release.sh {{quote(version)}}

# Prepare, test, package, tag and publish a GitHub release from a clean, pushed main. The version defaults
# to the latest tag plus 0.1.
release version="":
    scripts/release.sh {{quote(version)}}

vm-install: bundle
    scripts/vm-install.sh

# Symlink the bundled CLI into ~/.local/bin so `scuttle <command>` works from any shell.
install: bundle
    mkdir -p ~/.local/bin
    ln -sf "$PWD/build/scuttle.app/Contents/MacOS/scuttle" ~/.local/bin/scuttle
    ls -l ~/.local/bin/scuttle

# Serve the manual at http://localhost:4000, on every interface, and rebuild it as docs/ changes.
docs:
    cd docs && jekyll serve --livereload --host 0.0.0.0

# Record this build animating and fail if it is clearly worse than the last release, whose numbers are kept in
# benchmarks/. Takes over the screen for about a quarter of an hour. See scripts/anim/README.md.
anim-check runs="3":
    scripts/anim/check.sh {{runs}}

# What got better or worse between two recorded releases on this Mac, from their kept numbers: just anim-compare v0.24 v0.25
anim-compare base head:
    -python3 scripts/anim/check.py --store "benchmarks/$(python3 scripts/anim/store.py key)/{{base}}.json" "benchmarks/$(python3 scripts/anim/store.py key)/{{head}}.json"

# Record one animation with this build and measure it with its own analyzer: presets, retarget, resize, scroll,
# swap, open, float, scuttle-fullscreen, drag, fullscreen, slide, slide-windows, or glide, more, slide-more for
# several at once (scripts/anim/animations.py lists them).
# About 15 to 30 seconds a run. See scripts/anim/README.md.
anim animation runs="1":
    scripts/anim/anim.sh {{animation}} {{runs}}

# Record a release's benchmarks into benchmarks/ for this Mac, macOS and display: `just anim-record v0.24`, or
# with animations after it. What doesn't apply to that release is noted as such and not recorded.
anim-record +args:
    scripts/anim/record.sh {{args}}

# Run while you are at the Mac, before leaving it to record on its own: the recorder and scuttle each take one
# picture of the screen, so that macOS asks now for any Screen Recording approval it would otherwise ask for
# mid-session. Not a recording: nothing moves. Prints READY when both may take the screen.
anim-ready:
    scripts/anim/ready.sh

# Fuzz the debug build in the Tart VM: random actions, layout invariants checked after each. See scripts/fuzz.py.
fuzz seed="1" steps="150": build
    scripts/vm-fuzz.sh {{seed}} {{steps}}
