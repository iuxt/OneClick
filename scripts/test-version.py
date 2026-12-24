#!/usr/bin/env python3
"""Exercise version commands in an isolated project copy."""

from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent


class ReleaseGuidanceTests(unittest.TestCase):
    def test_upgrade_guidance_covers_last_rclick_release(self):
        # v3.0.1 still used RClickDatabase.sqlite. CI may have a shallow checkout.
        for name, cutoff in (("README.md", "v3.0.1 or earlier"),
                             ("docs/releasing.md", "v3.0.1 或更早版本")):
            with self.subTest(name=name):
                paragraphs = (ROOT / name).read_text().split("\n\n")
                self.assertTrue(any(cutoff in p and "v3.0.2" in p for p in paragraphs))

    def test_current_guides_do_not_advertise_retired_ipc_or_folder_grants(self):
        for name in ("README.md", "CONTRIBUTING.md", "SECURITY.md", "docs/archives.md"):
            with self.subTest(name=name):
                content = " ".join((ROOT / name).read_text().lower().split())
                for term in ("distributednotificationcenter", "per-folder authorization", "bookmark service"):
                    self.assertNotIn(term, content, f"{name} still advertises {term}")


class VersionCommandTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        for name in ("scripts/version.py", "build.sh", "OneClick.xcodeproj/project.pbxproj",
                     "OneClick/Info.plist", "FinderSyncExt/Info.plist"):
            destination = self.root / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, destination)
        self.version = self.root / "VERSION"
        self.version.write_bytes(b"2.3.9\n")
        self.project = self.root / "OneClick.xcodeproj/project.pbxproj"
        text = self.project.read_text()
        # Use a fixed fixture version independent of future repository bumps.
        module = runpy.run_path(str(self.root / "scripts/version.py"))
        entries = module["project_versions"](text)
        for start, end, _, _ in reversed(entries):
            text = text[:start] + "2.3.9" + text[end:]
        self.project.write_text(text)
        self.original = text

    def command(self, *args):
        return subprocess.run(
            ["bash", str(self.root / "build.sh"), *args],
            cwd="/", capture_output=True, text=True,
        )

    def version_command(self, *args):
        return subprocess.run(
            [str(self.root / "scripts/version.py"), *args],
            cwd="/", capture_output=True, text=True,
        )

    def test_version_is_read_only(self):
        for result in (self.version_command(), self.version_command("get"), self.command("version")):
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "2.3.9\n")
        self.assertEqual(self.project.read_text(), self.original)
        self.assertEqual(self.version.read_bytes(), b"2.3.9\n")

    def test_bumps_only_app_and_extension_versions(self):
        for command, expected in (
            ("bump-patch", "2.3.10"),
            ("bump-version", "2.3.10"),
            ("bump-minor", "2.4.0"),
            ("bump-major", "3.0.0"),
        ):
            with self.subTest(command=command):
                self.project.write_text(self.original)
                self.version.write_bytes(b"2.3.9\n")
                result = self.command(command)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, expected + "\n")
                self.assertEqual(
                    self.project.read_text(),
                    self.original.replace("MARKETING_VERSION = 2.3.9;",
                                          f"MARKETING_VERSION = {expected};"),
                )
                self.assertEqual(self.command("version").stdout, expected + "\n")
                self.assertEqual(self.version.read_bytes(), (expected + "\n").encode())

    def test_invalid_project_does_not_write(self):
        for replacement, count in (("2.4.0", 1), ("02.3.9", 4), ("2.3", 4)):
            with self.subTest(replacement=replacement):
                invalid = self.original.replace("MARKETING_VERSION = 2.3.9;",
                                                f"MARKETING_VERSION = {replacement};", count)
                self.project.write_text(invalid)
                result = self.command("bump-version")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.project.read_text(), invalid)
                self.assertEqual(self.version.read_bytes(), b"2.3.9\n")

    def test_check_and_sync_preserve_line_endings(self):
        original = self.original.encode().replace(b"\n", b"\r\n")
        self.project.write_bytes(original)
        self.version.write_bytes(b"3.0.0\r\n")
        self.assertEqual(self.version_command("get").stdout, "3.0.0\n")
        self.assertNotEqual(self.version_command("check").returncode, 0)
        self.assertEqual(self.project.read_bytes(), original)

        result = self.version_command("sync")
        self.assertEqual(result.returncode, 0, result.stderr)
        synchronized = original.replace(b"MARKETING_VERSION = 2.3.9;", b"MARKETING_VERSION = 3.0.0;")
        self.assertEqual(self.project.read_bytes(), synchronized)
        self.assertEqual(self.version.read_bytes(), b"3.0.0\r\n")
        self.assertEqual(self.version_command("check").returncode, 0)

        result = self.version_command("bump-patch")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.version.read_bytes(), b"3.0.1\r\n")
        self.assertEqual(self.project.read_bytes(), synchronized.replace(b"MARKETING_VERSION = 3.0.0;",
                                                                        b"MARKETING_VERSION = 3.0.1;"))

    def test_rejects_overflow_without_writing(self):
        project = self.original.replace("MARKETING_VERSION = 2.3.9;", "MARKETING_VERSION = 2.3.65534;")
        self.project.write_text(project)
        self.version.write_bytes(b"2.3.65534\n")
        self.assertNotEqual(self.version_command("bump-patch").returncode, 0)
        self.assertEqual(self.version.read_bytes(), b"2.3.65534\n")
        self.assertEqual(self.project.read_text(), project)
        self.version.write_bytes(b"65535.0.0\n")
        self.assertNotEqual(self.version_command("get").returncode, 0)
        self.assertEqual(self.project.read_text(), project)

    def test_sync_rejects_invalid_plist_without_writing(self):
        plist = self.root / "FinderSyncExt/Info.plist"
        plist.write_bytes(b"invalid")
        self.version.write_bytes(b"3.0.0\n")
        self.assertNotEqual(self.version_command("sync").returncode, 0)
        self.assertEqual(self.project.read_text(), self.original)
        self.assertEqual(self.version.read_bytes(), b"3.0.0\n")
        self.assertEqual(plist.read_bytes(), b"invalid")

    def test_release_outputs(self):
        for suffix in ("", "-alpha.0", "-beta.2", "-rc.1"):
            with self.subTest(suffix=suffix):
                result = self.version_command("release", "v2.3.9" + suffix)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout,
                                 f"version=2.3.9{suffix}\napp_version=2.3.9\n"
                                 f"prerelease={str(bool(suffix)).lower()}\n")
        self.assertEqual(self.project.read_text(), self.original)

    def test_invalid_release_tags(self):
        for tag in ("v2.3.10", "v2.3.10-rc.1", "2.3.9", "v02.3.9", "v2.03.9",
                    "v2.3.09", "v2.3.9-rc.01", "v2.3.9-preview.1", "v2.3.9+build.1",
                    "v2.3.9\n"):
            with self.subTest(tag=tag):
                result = self.version_command("release", tag)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")

    def test_invalid_command_arguments(self):
        for args in (("unknown",), ("version", "extra"), ("bump-major", "extra")):
            with self.subTest(args=args):
                self.assertNotEqual(self.command(*args).returncode, 0)
                self.assertEqual(self.project.read_text(), self.original)


if __name__ == "__main__":
    unittest.main()
