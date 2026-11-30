#!/usr/bin/env python3
"""Read and synchronize the release version from the repository's VERSION file."""

import argparse
from contextlib import ExitStack
import fcntl
import os
from pathlib import Path
import plistlib
import re
import stat
import tempfile
from xml.parsers.expat import ExpatError


ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "VERSION"
PROJECT = ROOT / "OneClick.xcodeproj/project.pbxproj"
APP_TARGETS = ("OneClick", "FinderSyncExt")
MAX_COMPONENT = 65534
NUMBER = r"(?:0|[1-9][0-9]*)"
VERSION = rf"{NUMBER}\.{NUMBER}\.{NUMBER}"
TAG = rf"v(?P<version>(?P<app_version>{VERSION})(?:-(?:alpha|beta|rc)\.{NUMBER})?)"
CONFIGURATION = re.compile(
    r"^\t\t[^\r\n]+ = \{\r?\n\t\t\tisa = XCBuildConfiguration;\r?\n.*?^\t\t\};",
    re.MULTILINE | re.DOTALL,
)
APP_PLIST = re.compile(r"(?m)^\t{4}INFOPLIST_FILE = (OneClick|FinderSyncExt)/Info\.plist;\r?$")
CONFIGURATION_NAME = re.compile(r"(?m)^\t{3}name = (Debug|Release);\r?$")
MARKETING_VERSION = re.compile(r"(?m)^\t{4}MARKETING_VERSION = ([^;\r\n]+);\r?$")
BUMP_INDEX = {"bump-major": 0, "bump-minor": 1, "bump-patch": 2}


def version_parts(version, location):
    if not re.fullmatch(VERSION, version):
        raise ValueError(f"{location}: expected major.minor.patch without leading zeros, got {version!r}.")
    numbers = version.split(".")
    if any(len(number) > 5 or int(number) > MAX_COMPONENT for number in numbers):
        raise ValueError(f"{location}: version components must be between 0 and {MAX_COMPONENT}.")
    return [int(number) for number in numbers]


def project_versions(text):
    """Find the four app/extension version fields without reformatting the project."""
    entries = []
    seen = set()
    for configuration in CONFIGURATION.finditer(text):
        block = configuration.group()
        target = APP_PLIST.search(block)
        if target is None:
            continue
        target = target[1]
        name = CONFIGURATION_NAME.search(block)
        if name is None or (target, name[1]) in seen:
            raise ValueError(f"Expected one Debug and one Release configuration for {target}.")
        label = f"{target} {name[1]}"
        seen.add((target, name[1]))
        matches = list(MARKETING_VERSION.finditer(block))
        if len(matches) != 1:
            raise ValueError(f"{label}: expected exactly one MARKETING_VERSION.")
        match = matches[0]
        version_parts(match[1], label)
        entries.append((configuration.start() + match.start(1), configuration.start() + match.end(1), match[1], label))
    if seen != {(target, name) for target in APP_TARGETS for name in ("Debug", "Release")}:
        raise ValueError("Expected Debug/Release versions for OneClick and FinderSyncExt.")
    return entries


def check_plists():
    for target in APP_TARGETS:
        path = ROOT / target / "Info.plist"
        try:
            plist = plistlib.loads(path.read_bytes())
        except (plistlib.InvalidFileException, ExpatError, ValueError) as error:
            raise ValueError(f"{target}/Info.plist is invalid: {error}") from error
        if not isinstance(plist, dict) or plist.get("CFBundleShortVersionString", "$(MARKETING_VERSION)") != "$(MARKETING_VERSION)":
            raise ValueError(f"{target}/Info.plist: CFBundleShortVersionString must come from MARKETING_VERSION.")


def check_versions(current, entries):
    mismatches = [f"{label} is {version}" for _, _, version, label in entries if version != current]
    if mismatches:
        details = ", ".join(mismatches)
        raise ValueError(f"VERSION is {current}, but {details}. Run ./scripts/version.py sync.")


def release_outputs(tag, current):
    match = re.fullmatch(TAG, tag)
    if not match:
        raise ValueError("Expected vX.Y.Z or vX.Y.Z-{alpha,beta,rc}.N without leading zeros.")
    if match["app_version"] != current:
        raise ValueError(f"Tag version {match['app_version']} does not match VERSION ({current}).")
    return (
        f"version={match['version']}\n"
        f"app_version={current}\n"
        f"prerelease={str('-' in match['version']).lower()}\n"
    )


def replace_manifests(changes):
    """Stage updates and rollback copies before replacing any manifest."""
    with ExitStack() as cleanup:
        def stage(path, contents):
            with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as handle:
                staged = Path(handle.name)
                cleanup.callback(staged.unlink, missing_ok=True)
                handle.write(contents.encode("utf-8"))
                os.fchmod(handle.fileno(), stat.S_IMODE(path.stat().st_mode))
            return staged

        files = [(path, stage(path, replacement), stage(path, original))
                 for path, original, replacement in changes if original != replacement]
        replaced = []
        try:
            for path, updated, backup in files:
                os.replace(updated, path)
                replaced.append((path, backup))
        except (OSError, KeyboardInterrupt):
            for path, backup in reversed(replaced):
                os.replace(backup, path)
            raise


def run(command, tag):
    source = SOURCE.read_bytes().decode("utf-8")
    current = source.removesuffix("\r\n") if source.endswith("\r\n") else source.removesuffix("\n")
    parts = version_parts(current, "VERSION")
    if command in {"get", "version"}:
        print(current)
        return

    project = PROJECT.read_bytes().decode("utf-8")
    entries = project_versions(project)
    check_plists()
    if command != "sync":
        check_versions(current, entries)
    if command == "check":
        return
    if command == "release":
        print(release_outputs(tag, current), end="")
        return

    version = current
    if command != "sync":
        index = BUMP_INDEX["bump-patch" if command == "bump-version" else command]
        parts[index] += 1
        parts[index + 1:] = [0] * (2 - index)
        version = ".".join(map(str, parts))
        version_parts(version, "New version")

    updated = project
    for start, end, _, _ in reversed(entries):
        updated = updated[:start] + version + updated[end:]
    replace_manifests([(PROJECT, project, updated), (SOURCE, source, version + source[len(current):])])
    print(version)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=(
        "get", "check", "sync", *BUMP_INDEX, "release", "version", "bump-version",
    ), nargs="?", default="get", help="Version command (default: get)")
    parser.add_argument("tag", nargs="?", help="Release tag (release command only)")
    args = parser.parse_args()
    if (args.command == "release") != (args.tag is not None):
        parser.error("Only release requires a tag argument.")

    try:
        directory = os.open(ROOT, os.O_RDONLY)
        try:
            writing = args.command in {*BUMP_INDEX, "bump-version", "sync"}
            fcntl.flock(directory, fcntl.LOCK_EX if writing else fcntl.LOCK_SH)
            run(args.command, args.tag)
        finally:
            os.close(directory)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Version error: {error}\n")


if __name__ == "__main__":
    main()
