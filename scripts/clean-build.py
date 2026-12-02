#!/usr/bin/env python3
"""Remove Xcode build caches and test results from this checkout's .build directory."""

import argparse
import os
from pathlib import Path
import plistlib
import shutil


ROOT = Path(__file__).resolve().parent.parent
BUILD_DIR = ROOT / ".build"
# DerivedData records absolute paths, including the old checkout and project names.
PROJECT_PATHS = {
    str(directory / name)
    for directory in (ROOT, ROOT.with_name("RClick"))
    for name in ("OneClick.xcodeproj", "RClick.xcodeproj")
}
DERIVED_DATA_DIRS = {
    "Build", "CompilationCache.noindex", "Index.noindex", "Logs",
    "ModuleCache.noindex", "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex", "TestResults",
}


def metadata(path):
    if not path.is_file() or path.is_symlink():
        return {}
    try:
        with path.open("rb") as contents:
            value = plistlib.load(contents)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return {}
    return value if isinstance(value, dict) else {}


def cleanup_paths():
    for current, directories, _ in os.walk(BUILD_DIR):
        directory = Path(current)
        workspace = metadata(directory / "info.plist").get("WorkspacePath")
        is_project_cache = isinstance(workspace, str) and os.path.realpath(workspace) in PROJECT_PATHS
        children = sorted(directories)
        directories.clear()
        for name in children:
            path = directory / name
            # Skip active build staging, packages, app bundles and archived builds.
            if path.is_symlink() or name.startswith(".") or name == "packages":
                continue
            if path.suffix in {".app", ".appex", ".xcarchive"}:
                continue
            if path.suffix == ".xcresult":
                if directory == BUILD_DIR and "rootId" in metadata(path / "Info.plist"):
                    yield path
                continue
            if is_project_cache and name in DERIVED_DATA_DIRS:
                yield path
            else:
                directories.append(name)


def main():
    parser = argparse.ArgumentParser(prog="./build.sh clean", description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="List paths without removing them")
    args = parser.parse_args()
    if BUILD_DIR.is_symlink():
        parser.exit(1, "错误：.build 是符号链接，已取消清理。\n")

    for path in cleanup_paths():
        print(path.relative_to(ROOT), flush=True)
        if not args.dry_run:
            try:
                shutil.rmtree(path)
            except FileNotFoundError:
                pass
            except OSError as error:
                parser.exit(1, f"清理失败：{error}\n")


if __name__ == "__main__":
    main()
