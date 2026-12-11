#!/usr/bin/env python3
"""Unregister missing OneClick and RClick apps or this checkout's Xcode builds."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess


LSREGISTER = (
    "/System/Library/Frameworks/CoreServices.framework/Versions/Current/"
    "Frameworks/LaunchServices.framework/Support/lsregister"
)
APP_IDS = {"cn.wflixu.oneclick", "cn.wflixu.rclick"}
EXTENSION_IDS = {f"{identifier}.findersyncext" for identifier in APP_IDS}
PROJECT_PATH = Path(__file__).resolve().parent.parent / "OneClick.xcodeproj"
RECORD_SEPARATOR = re.compile(r"(?m)^-{20,}$")
BUNDLE_ID = re.compile(r"(?m)^identifier:[ \t]+(\S+)[ \t]*$")
BUNDLE_PATH = re.compile(r"(?m)^path:[ \t]+(.+) \(0x[0-9a-fA-F]+\)[ \t]*$")


def is_missing(path):
    # lstat preserves dangling symlinks and distinguishes missing paths from denied access.
    try:
        path.lstat()
    except (FileNotFoundError, NotADirectoryError):
        return True
    return False


def is_project_build(app, installed_app):
    # Xcode puts info.plist beside Build/Products/<configuration>/OneClick.app.
    if app.parent.parent.parts[-2:] != ("Build", "Products"):
        return False
    derived_data = app.parents[3]
    if derived_data.parent.name.startswith(".local-build."):
        # Each build.sh invocation owns and cleans up its own temporary build.
        return False
    if app.resolve() == installed_app or (not is_missing(app) and app.samefile(installed_app)):
        return False
    try:
        with (derived_data / "info.plist").open("rb") as contents:
            metadata = plistlib.load(contents)
    except (FileNotFoundError, NotADirectoryError, ValueError):
        return False
    workspace = metadata.get("WorkspacePath") if isinstance(metadata, dict) else None
    if not isinstance(workspace, str):
        return False
    return Path(workspace).resolve() in {
        PROJECT_PATH, PROJECT_PATH / "project.xcworkspace",
    }


def registered_app_paths():
    records = subprocess.check_output([LSREGISTER, "-dump"], text=True, errors="surrogateescape")
    targets = set()
    for record in RECORD_SEPARATOR.split(records):
        identifier = BUNDLE_ID.search(record)
        if identifier is None:
            continue
        bundle_id = identifier[1].lower()
        if bundle_id not in APP_IDS and bundle_id not in EXTENSION_IDS:
            continue
        bundle_path = BUNDLE_PATH.search(record)
        if bundle_path is None:
            continue
        app = Path(bundle_path[1])
        if bundle_id in EXTENSION_IDS:
            if app.suffix.lower() != ".appex" or app.parent.parts[-2:] != ("Contents", "PlugIns"):
                continue
            # Launch Services removes an embedded extension through its containing app.
            # This also finds preview builds with a different app bundle ID.
            app = app.parents[2]
        if app.is_absolute() and app.suffix.lower() == ".app":
            targets.add(app)
    return targets


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="List app paths without unregistering them")
    parser.add_argument("--keep-installed", type=Path, metavar="APP",
                        help="Unregister Xcode builds of this checkout, preserving the installed app at APP")
    args = parser.parse_args()

    try:
        installed_app = args.keep_installed.resolve(strict=True) if args.keep_installed else None

        def matches(app):
            if installed_app is None:
                return is_missing(app)
            return is_project_build(app, installed_app)

        paths = sorted(app for app in registered_app_paths() if matches(app))
        if not paths:
            if args.keep_installed is None:
                print("No stale OneClick or RClick extension registrations found.")
            return
        for path in paths:
            if args.dry_run:
                print(f"Would unregister {path}")
            elif matches(path):
                print(f"Unregistering {path}", flush=True)
                subprocess.run([LSREGISTER, "-u", path])
        if not args.dry_run:
            remaining = sorted(app for app in registered_app_paths() if matches(app))
            if remaining:
                details = "\n".join(map(str, remaining))
                parser.exit(1, f"Registrations remain:\n{details}\n")
            if installed_app is None:
                print("No stale OneClick or RClick extension registrations remain.")
    except (OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Could not clean extension registrations: {error}\n")


if __name__ == "__main__":
    main()
