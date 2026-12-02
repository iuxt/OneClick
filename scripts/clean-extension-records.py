#!/usr/bin/env python3
"""Unregister OneClick and RClick Finder extensions whose app bundles are missing."""

import argparse
from pathlib import Path
import re
import subprocess


LSREGISTER = (
    "/System/Library/Frameworks/CoreServices.framework/Versions/Current/"
    "Frameworks/LaunchServices.framework/Support/lsregister"
)
APP_IDS = {"cn.wflixu.oneclick", "cn.wflixu.rclick"}
EXTENSION_IDS = {f"{identifier}.findersyncext" for identifier in APP_IDS}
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


def stale_app_paths():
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
        if app.is_absolute() and app.suffix.lower() == ".app" and is_missing(app):
            targets.add(app)
    return targets


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="List stale app paths without unregistering them")
    args = parser.parse_args()

    try:
        paths = stale_app_paths()
        if not paths:
            print("No stale OneClick or RClick extension registrations found.")
            return
        for path in sorted(paths):
            if args.dry_run:
                print(f"Would unregister {path}")
            elif is_missing(path):
                print(f"Unregistering {path}", flush=True)
                subprocess.run([LSREGISTER, "-u", path])
        if not args.dry_run:
            remaining = stale_app_paths()
            if remaining:
                details = "\n".join(str(path) for path in sorted(remaining))
                parser.exit(1, f"Stale registrations remain:\n{details}\n")
            print("No stale OneClick or RClick extension registrations remain.")
    except (OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Could not clean extension registrations: {error}\n")


if __name__ == "__main__":
    main()
