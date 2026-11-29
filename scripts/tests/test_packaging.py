"""Isolated packaging regressions: no Swift builds, signing keys, network, or installed app."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
BINARIES = [
    "Sparkle", "Autoupdate", "Updater.app/Contents/MacOS/Updater",
    "XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
    "XPCServices/Installer.xpc/Contents/MacOS/Installer",
]
MOCK = r'''#!/usr/bin/env python3
import json, os, pathlib, shutil, sys, zipfile
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
with open("commands.jsonl", "a") as log:
    log.write(json.dumps([name, *args]) + "\n")
if name == "swift":
    archs = [args[i + 1] for i, a in enumerate(args) if a == "--arch"]
    path = pathlib.Path(".build/out/" + "_".join(archs) if archs else ".build/native")
    if "--show-bin-path" in args:
        print(path.resolve())
    else:
        path.mkdir(parents=True, exist_ok=True)
        (path / "scuttle").write_text(" ".join(archs) or "arm64")
elif name == "lipo":
    if args[0] == "-archs":
        archs = pathlib.Path(args[1]).read_text().split()
        print(" ".join(archs))
    else:
        assert len(args) == 3 and args[1] == "-verify_arch", args
        archs = pathlib.Path(args[0]).read_text().split()
        sys.exit(0 if args[2] in archs else 1)
elif name == "plutil":
    import plistlib
    path = pathlib.Path(args[-1])
    info = plistlib.loads(path.read_bytes())
    if args[0] == "-remove":
        info.pop(args[1], None)
    else:
        info[args[1]] = args[3]
    path.write_bytes(plistlib.dumps(info))
elif name == "xcrun":
    if args[0] == "actool":
        out = pathlib.Path(args[args.index("--compile") + 1])
        for filename in ["Assets.car", "Scuttle.icns"]:
            (out / filename).touch()
    elif args[0] not in ["notarytool", "stapler"]:
        sys.exit(2)
elif name == "ditto":
    if args[0] == "-c":
        source, target = map(pathlib.Path, args[-2:])
        with zipfile.ZipFile(target, "w") as archive:
            for path in source.rglob("*"):
                if path.is_file():
                    archive.write(path, path.relative_to(source.parent))
    elif args[0] == "-x":
        with zipfile.ZipFile(args[-2]) as archive:
            archive.extractall(args[-1])
        if os.environ.get("INTEL_ARCHIVE"):
            (pathlib.Path(args[-1]) / "scuttle.app/Contents/MacOS/scuttle").write_text("arm64 x86_64")
    else:
        shutil.copytree(args[0], args[1])
elif name == "git":
    print("123")
elif name == "sign_update":
    print("A" * 86 + "==")
elif name not in ["codesign", "spctl"]:
    sys.exit("Unexpected command: " + name)
'''


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="scuttle-packaging-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        shutil.copytree(ROOT / "scripts", self.root / "scripts")
        (self.root / "Resources/Scuttle.icon").mkdir(parents=True)
        (self.root / "Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "0.0", "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "15.0", "SUFeedURL": "https://example.com/appcast.xml",
        }))
        (self.root / "CHANGELOG.md").write_text("# Changelog\n")
        self.framework = self.root / ".build/artifacts/sparkle/Sparkle/macos-arm64_x86_64/Sparkle.framework/Versions/Current"
        for binary in BINARIES:
            path = self.framework / binary
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("arm64 x86_64")
        mock_bin = self.root / "mock-bin"
        mock_bin.mkdir()
        for name in ["swift", "lipo", "plutil", "xcrun", "ditto", "codesign", "spctl", "git"]:
            path = mock_bin / name
            path.write_text(MOCK)
            path.chmod(0o755)
        signer = self.root / ".build/artifacts/sparkle/Sparkle/bin/sign_update"
        signer.parent.mkdir(parents=True)
        signer.write_text(MOCK)
        signer.chmod(0o755)
        self.env = {**os.environ, "PATH": f"{mock_bin}:{os.environ['PATH']}",
                    "DEVELOPER_ID_APPLICATION": "Test identity", "VERSION": "0.24"}

    def run_script(self, script, *args):
        return subprocess.run(["bash", f"scripts/{script}", *args], cwd=self.root,
                              env=self.env, text=True, capture_output=True)

    def commands(self):
        return [json.loads(line) for line in (self.root / "commands.jsonl").read_text().splitlines()]

    def test_release_builds_for_apple_silicon_alone_with_matching_lookup_flags(self):
        result = self.run_script("bundle.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        builds = [cmd for cmd in self.commands() if cmd[0] == "swift"]
        self.assertEqual(builds, [
            ["swift", "build", "-c", "release", "--jobs", "4", "--arch", "arm64"],
            ["swift", "build", "-c", "release", "--jobs", "4", "--arch", "arm64", "--show-bin-path"],
        ])
        # scuttle's executable read once, each of Sparkle's five checked for arm64.
        self.assertEqual(len([c for c in self.commands() if c[0] == "lipo"]), 6)

    def test_debug_stays_native(self):
        result = self.run_script("bundle.sh", "--debug")
        self.assertEqual(result.returncode, 0, result.stderr)
        builds = [cmd for cmd in self.commands() if cmd[0] == "swift"]
        self.assertTrue(all("--arch" not in cmd and "debug" in cmd for cmd in builds))
        self.assertFalse(any(cmd[0] == "lipo" for cmd in self.commands()))

    def test_every_sparkle_binary_without_arm64_fails_before_signing(self):
        for binary in BINARIES:
            path = self.framework / binary
            for missing in [False, True]:
                with self.subTest(binary=binary, missing=missing):
                    if missing:
                        path.unlink()
                    else:
                        path.write_text("x86_64")
                    (self.root / "commands.jsonl").write_text("")
                    result = self.run_script("bundle.sh")
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(any(cmd[0] == "codesign" for cmd in self.commands()))
                    path.write_text("arm64 x86_64")

    def test_validator_rejects_a_main_executable_with_an_intel_slice(self):
        app = self.root / "check.app/Contents/MacOS"
        app.mkdir(parents=True)
        shutil.copytree(self.framework, app.parent / "Frameworks/Sparkle.framework/Versions/Current")
        (app / "scuttle").write_text("arm64")
        result = self.run_script("check-arch.sh", str(app.parent.parent))
        self.assertEqual(result.returncode, 0, result.stderr)
        for archs in ["arm64 x86_64", "x86_64"]:
            with self.subTest(archs=archs):
                (app / "scuttle").write_text(archs)
                self.assertNotEqual(self.run_script("check-arch.sh", str(app.parent.parent)).returncode, 0)

    def test_package_checks_archive_before_an_apple_silicon_cask(self):
        result = self.run_script("package-release.sh", "0.24")
        self.assertEqual(result.returncode, 0, result.stderr)
        cask = (self.root / "dist/scuttle.rb").read_text()
        self.assertIn("depends_on arch: :arm64", cask)
        self.assertNotIn("@VERSION@", cask)
        commands = self.commands()
        # Bundling, the signed app and the unpacked archive: Sparkle's five binaries each time.
        self.assertEqual(len([c for c in commands if c[0] == "lipo" and "-verify_arch" in c]), 15)
        self.assertIn(["codesign", "--verify", "--strict", "--verbose=1", "build/scuttle.app"], commands)
        self.assertTrue(any(c[:2] == ["xcrun", "notarytool"] for c in commands))
        self.assertTrue(any(c[:2] == ["xcrun", "stapler"] for c in commands))
        self.assertTrue(any(c[0] == "spctl" for c in commands))
        # Intel Macs are not offered it.
        self.assertEqual(ET.parse(self.root / "dist/appcast.xml").findtext(
            ".//{http://www.andymatuschak.org/xml-namespaces/sparkle}hardwareRequirements"), "arm64")

    def test_an_archive_with_an_intel_slice_fails_before_sparkle_signing_and_cask(self):
        self.env["INTEL_ARCHIVE"] = "1"
        result = self.run_script("package-release.sh", "0.24")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "dist/scuttle.rb").exists())
        self.assertFalse(any(c[0] == "sign_update" for c in self.commands()))

    def test_appcast_keeps_architecture_safeguard(self):
        app = self.root / "build/scuttle.app/Contents/MacOS"
        app.mkdir(parents=True)
        shutil.copy(self.root / "Resources/Info.plist", app.parent / "Info.plist")
        dist = self.root / "dist"
        dist.mkdir()
        (dist / "scuttle.app.zip").write_bytes(b"archive")
        (dist / "signature.txt").write_text("A" * 86 + "==")
        for archs, expected in [("arm64", "arm64"), ("arm64 x86_64", None), ("x86_64", None)]:
            with self.subTest(archs=archs):
                (app / "scuttle").write_text(archs)
                result = subprocess.run(["python3", "scripts/appcast.py", "0.0"],
                                        cwd=self.root, env=self.env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                requirement = ET.parse(dist / "appcast.xml").findtext(
                    ".//{http://www.andymatuschak.org/xml-namespaces/sparkle}hardwareRequirements")
                self.assertEqual(requirement, expected)


    def test_only_versioned_builds_keep_the_update_feed(self):
        for version, keeps in [("0.24", True), (None, False)]:
            with self.subTest(version=version):
                env = dict(self.env)
                env.pop("VERSION", None)
                if version:
                    env["VERSION"] = version
                result = subprocess.run(["bash", "scripts/bundle.sh", "--debug"], cwd=self.root,
                                        env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                info = plistlib.loads((self.root / "build/scuttle.app/Contents/Info.plist").read_bytes())
                self.assertEqual("SUFeedURL" in info, keeps)

if __name__ == "__main__":
    unittest.main()
