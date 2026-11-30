#!/usr/bin/env python3
"""Prepare a GitHub Release from VERSION and verify its packaged assets."""

import argparse
from pathlib import Path
import re
import subprocess
import sys

from build import DEFAULT_BUILD_DIR, ROOT, checksum, current_version, package_names, script


INSTALL_NOTES = """Apple Silicon (arm64), macOS 27 or later.

This build uses ad-hoc signing and is not notarized by Apple.
Download the DMG and drag OneClick to Applications. If macOS blocks the
first launch, follow [Apple's instructions](https://support.apple.com/en-gb/102445)
to allow it in System Settings → Privacy & Security → Open Anyway.
Then enable OneClick's Finder extension in System Settings.

This edition stores settings separately from Developer ID builds.
"""


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def plan(before):
    if not re.fullmatch(r"[0-9a-f]{40}", before):
        raise ValueError("--before must be the push event's previous commit SHA.")
    subprocess.run(script("version.py", "check"), cwd=ROOT, check=True)
    version = current_version()
    tag = f"v{version}"
    if before != "0" * 40 and git("ls-tree", "--name-only", before, "--", "VERSION"):
        if git("show", f"{before}:VERSION") == version:
            print("VERSION is unchanged.", file=sys.stderr)
            print("publish=false")
            return

    if git("tag", "--list", tag) and git("rev-parse", f"refs/tags/{tag}^{{commit}}") != git("rev-parse", "HEAD"):
        print(f"Tag {tag} already records a different commit. Use a new version for another release.", file=sys.stderr)
        print("publish=false")
        return

    print(f"publish=true\ntag={tag}")


def assets(build_dir):
    names = package_names(current_version())
    files = []
    for name in names:
        package = build_dir / "packages" / name
        digest = package.with_name(name + ".sha256")
        if digest.read_text(encoding="ascii") != checksum(package):
            raise ValueError(f"SHA-256 mismatch for {package}.")
        files.extend((package, digest))
    notes = build_dir / "release-notes.md"
    notes.write_text(INSTALL_NOTES, encoding="utf-8")
    print(f"notes={notes}\nfiles<<EOF")
    for file in files:
        print(file)
    print("EOF")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    planner = commands.add_parser("plan", help="Determine whether a push needs a release")
    planner.add_argument("--before", required=True, help="Commit before the push")
    verifier = commands.add_parser("assets", help="Verify packages and emit outputs for GitHub Actions")
    verifier.add_argument("--build-dir", type=Path, default=DEFAULT_BUILD_DIR)
    args = parser.parse_args()
    try:
        if args.command == "plan":
            plan(args.before)
        else:
            assets(args.build_dir.resolve())
    except subprocess.CalledProcessError as error:
        parser.exit(error.returncode, f"Release error: {error.cmd[0]} exited with status {error.returncode}.\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"Release error: {error}\n")


if __name__ == "__main__":
    main()
