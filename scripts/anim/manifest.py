#!/usr/bin/env python3
"""What a recording was made of and under, and whether one can be made at all.

    manifest.py check <scenario> <workspace>...   before a recording: exits 1, saying why, if the measures would
                                                  be wrong (see `check`)
    manifest.py write <run dir> <scenario>        `manifest.json` in the run directory

The manifest is what tells one run directory from another months later, and why two runs of one build differ: the
build (its path, version and a hash of its binary), the harness's commit, the Mac, its display, its power and load
when the run began, and everything run.sh was asked (ANIMATION, PROFILE, RESIZE, CONFIG_SET, APP_ENV, ANIM_ORDER and
any SCUTTLE_* variable). measures.py reads the analyzer from it; report.py shows it and says where two builds were
not recorded alike.
"""
import ctypes
import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import time
from pathlib import Path

here = Path(__file__).parent


def out(*command):
    try:
        return subprocess.run(command, capture_output=True, text=True, timeout=10).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def display():
    """The main display's mode: its size in points and pixels and its refresh rate, 0 where macOS gives none."""
    try:
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGMainDisplayID.restype = ctypes.c_uint32
        cg.CGDisplayCopyDisplayMode.restype = ctypes.c_void_p
        cg.CGDisplayCopyDisplayMode.argtypes = [ctypes.c_uint32]
        cg.CGDisplayModeGetRefreshRate.restype = ctypes.c_double
        cg.CGDisplayModeGetRefreshRate.argtypes = [ctypes.c_void_p]
        for name in ("CGDisplayModeGetWidth", "CGDisplayModeGetHeight", "CGDisplayModeGetPixelWidth", "CGDisplayModeGetPixelHeight"):
            getattr(cg, name).restype = ctypes.c_size_t
            getattr(cg, name).argtypes = [ctypes.c_void_p]
        mode = cg.CGDisplayCopyDisplayMode(cg.CGMainDisplayID())
        return dict(width=cg.CGDisplayModeGetWidth(mode), height=cg.CGDisplayModeGetHeight(mode),
                    pixel_width=cg.CGDisplayModeGetPixelWidth(mode), pixel_height=cg.CGDisplayModeGetPixelHeight(mode),
                    hz=cg.CGDisplayModeGetRefreshRate(mode), displays=len(out("scuttle", "list-monitors").splitlines()) or None)
    except (OSError, AttributeError):
        return {}


def can_record():
    """Whether the app this runs under (the terminal, or whatever started it) may record the screen. Without the
    grant ffmpeg records the wallpaper and the menu bar and no window, and macOS puts up its prompt."""
    try:
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
        return bool(cg.CGPreflightScreenCaptureAccess())
    except (OSError, AttributeError):
        return True


def signature(app):
    """How a bundle is signed: its team id, `adhoc`, or None if codesign can't say."""
    said = subprocess.run(["codesign", "-dv", "--verbose=2", app], capture_output=True, text=True).stderr
    if "Signature=adhoc" in said:
        return "adhoc"
    team = re.search(r"^TeamIdentifier=(\S+)", said, re.M)
    return team[1] if team and team[1] != "not" else None


def reduce_motion():
    return out("defaults", "read", "com.apple.universalaccess", "reduceMotion") == "1"


def workspaces_of(scenario):
    """The workspaces a scenario names, which it switches to or moves a window to."""
    found = set()
    for line in Path(scenario).read_text().splitlines():
        m = re.match(r"\s*(?:workspace|move-window-to-workspace)\s+(\d+)", line)
        if m:
            found.add(m[1])
    return found


def check(scenario, workspaces):
    """What would make a recording measure something else than the animation: the reasons, none if all is well.

    - no Screen Recording grant for the app this runs under: the recording would show no window
    - a bundle signed ad hoc: macOS has no grants for it and puts up its prompts
    - Reduce Motion: scuttle animates nothing with it on
    - a display that isn't at 60 Hz: the recording is 60 frames a second and every analyzer counts in those frames
    - windows on a workspace the run uses: they are tiled with the test windows, or slide with them
    """
    problems = []
    if not can_record():
        problems.append("the app running this has no Screen Recording grant, so the recording would show no window "
                        "(System Settings > Privacy & Security > Screen & System Audio Recording)")
    app = os.environ.get("APP")
    if app and signature(app) == "adhoc":
        problems.append(f"{app} is signed ad hoc, so macOS takes it for a new app and asks for Accessibility and Screen "
                        "Recording again, with nobody there to answer; build it with scripts/bundle.sh and a Developer ID")
    if reduce_motion():
        problems.append("Reduce Motion is on, so scuttle animates nothing (System Settings > Accessibility > Display)")
    hz = display().get("hz") or 0
    if hz and round(hz) != 60:
        problems.append(f"the main display is at {hz:.0f} Hz; the recording and every measure count 60 frames a second")
    for workspace in sorted(set(workspaces) | workspaces_of(scenario)):
        listed = subprocess.run(["scuttle", "list-windows", "--workspace", workspace, "--format", "%{app-name}"],
                                capture_output=True, text=True)
        apps = sorted(set(listed.stdout.split("\n")) - {""})
        if listed.returncode == 0 and apps:
            problems.append(f"workspace {workspace} must be empty and has windows of {', '.join(apps)}")
    return problems


def app_of(path):
    """A scuttle.app: its path, its version and build, and a hash of its binary, which is what tells two bundles of
    one version apart."""
    app = dict(path=path)
    try:
        info = plistlib.loads((Path(path) / "Contents/Info.plist").read_bytes())
        app.update(version=info.get("CFBundleShortVersionString"), build=info.get("CFBundleVersion"), signed=signature(path))
        binary = Path(path) / "Contents/MacOS/scuttle"
        app.update(sha256=hashlib.sha256(binary.read_bytes()).hexdigest()[:16],
                   built=time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(binary.stat().st_mtime)))
    except (OSError, plistlib.InvalidFileException):
        pass
    return app


def running_app():
    for line in out("ps", "-axo", "command=").splitlines():
        m = re.match(r"(/.*scuttle\.app)/Contents/MacOS/scuttle$", line)
        if m:
            return m[1]
    return None


def manifest(scenario):
    env = os.environ
    root = here.parent.parent
    git = lambda *a: out("git", "-C", str(root), *a)  # noqa: E731
    power = out("pmset", "-g", "batt").splitlines()
    return dict(
        time=time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        animation=env.get("ANIMATION") or Path(scenario).stem.removeprefix("scenario-"),
        analyzer=env.get("ANIM_ANALYZER") or None,
        scenario=dict(path=str(Path(scenario).resolve()), sha256=hashlib.sha256(Path(scenario).read_bytes()).hexdigest()[:16]),
        app=app_of(env.get("APP") or running_app() or ""),
        harness=dict(commit=git("rev-parse", "--short", "HEAD"), dirty=bool(git("status", "--porcelain", "--", "scripts/anim")),
                     tree_dirty=bool(git("status", "--porcelain"))),
        mac=dict(model=out("sysctl", "-n", "hw.model"), macos=out("sw_vers", "-productVersion"),
                 build=out("sw_vers", "-buildVersion"), cores=os.cpu_count()),
        display=display(),
        power=dict(source=power[0].split("'")[1] if power and "'" in power[0] else None,
                   low_power=bool(re.search(r"lowpowermode\s+1", out("pmset", "-g")))),
        load=os.getloadavg()[0],
        reduce_motion=reduce_motion(),
        asked=dict(profile=env.get("PROFILE", "ideal"), resize=env.get("RESIZE", "glide"),
                   workspace=env.get("WORKSPACE", "5"), other=env.get("OTHER"), fullscreen=bool(env.get("FULLSCREEN")),
                   config_set=env.get("CONFIG_SET", "").split(), app_env=env.get("APP_ENV", ""),
                   order=env.get("ANIM_ORDER"),
                   scuttle_env={k: v for k, v in sorted(env.items()) if k.startswith("SCUTTLE_")}),
    )


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "check":
        problems = check(sys.argv[2], sys.argv[3:])
        for p in problems:
            print(f"scripts/anim: {p}", file=sys.stderr)
        if problems:
            print("scripts/anim: not recording; ANIM_SKIP_PREFLIGHT=1 records anyway", file=sys.stderr)
        sys.exit(1 if problems else 0)
    if len(sys.argv) == 4 and sys.argv[1] == "write":
        (Path(sys.argv[2]) / "manifest.json").write_text(json.dumps(manifest(sys.argv[3]), indent=1) + "\n")
        return
    sys.exit(__doc__)


if __name__ == "__main__":
    main()
