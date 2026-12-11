#!/usr/bin/env python3
''':'
exec python3 "$0" "$@"
':'''
# The opening block also supports `bash scripts/build.py`.

import argparse
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BUILD_DIR = ROOT / ".build/release"
APP = "OneClick"
EXTENSION = "FinderSyncExt"
DERIVED_DATA = Path("DerivedData")
BUILT_APP = DERIVED_DATA / "Build/Products/Release" / f"{APP}.app"
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Support/lsregister"


def script(name, *args):
    return [sys.executable, str(ROOT / "scripts" / name), *args]


def current_version():
    return subprocess.check_output(script("version.py", "get"), cwd=ROOT, text=True).strip()


def package_names(version):
    stem = f"{APP}-v{version}"
    return f"{stem}.dmg", f"{stem}.app.zip"


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return f"{digest.hexdigest()}  {path.name}\n"


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def run_logged(log_path, *args):
    with log_path.open("w") as log, subprocess.Popen(
        args, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace",
    ) as process:
        for line in process.stdout:
            log.write(line)
            print(line, end="", flush=True)
        status = process.wait()
        if status:
            raise subprocess.CalledProcessError(status, args)


def build_app(work_dir, log_path, version):
    derived_data = work_dir / DERIVED_DATA
    update_public_key = os.environ.get("ONECLICK_UPDATE_PUBLIC_KEY", "")
    run_logged(
        log_path, "/usr/bin/env", "-u", "GITLAB_TOKEN", "-u", "ONECLICK_UPDATE_SIGNING_KEY", "xcodebuild",
        "build", "-project", "OneClick.xcodeproj", "-scheme", APP,
        "-configuration", "Release", "-derivedDataPath", derived_data,
        "-destination", "generic/platform=macOS", "ARCHS=arm64", "MACOSX_DEPLOYMENT_TARGET=27.0",
        "CODE_SIGNING_ALLOWED=NO", "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) RC_LOCAL_BUILD",
        f"CURRENT_PROJECT_VERSION={datetime.now(timezone.utc):%Y%m%d%H%M}", f"MARKETING_VERSION={version}",
        f"ONECLICK_UPDATE_PUBLIC_KEY={update_public_key}",
    )
    app = work_dir / BUILT_APP
    extension = app / f"Contents/PlugIns/{EXTENSION}.appex"
    for bundle, executable in ((app, APP), (extension, EXTENSION)):
        run("lipo", "-verify_arch", "arm64", bundle / "Contents/MacOS" / executable)
        with (bundle / "Contents/Info.plist").open("rb") as plist:
            info = plistlib.load(plist)
            if info.get("CFBundleShortVersionString") != version:
                raise ValueError(f"{bundle.name} does not have release version {version}.")
            if bundle == app and info.get("OneClickUpdatePublicKey", "") != update_public_key:
                raise ValueError("The packaged app does not contain the configured update public key.")
    run(*script("verify-archive-document-types.py", app))

    signing_dir = work_dir / "Signing"
    run(*script("local-entitlements.py", ROOT, signing_dir))
    for bundle in (app, extension):
        (bundle / "Contents/embedded.provisionprofile").unlink(missing_ok=True)
    for helper in ("7zz", "pigz", "oneclick-pgp"):
        run("codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", "-",
            "--entitlements", "Vendor/7zip/7zz.entitlements", app / "Contents/Helpers" / helper)
    for bundle, name in ((extension, EXTENSION), (app, APP)):
        run("codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", "-",
            "--entitlements", signing_dir / f"{name}.entitlements", bundle)
    run("codesign", "--verify", "--deep", "--strict", "--verbose=2", app)
    run(*script("verify-runtime-entitlements.py", app))
    return app


def unregister_build_app(app):
    # Xcode registers its build product even when it is only used for packaging.
    extension = app / f"Contents/PlugIns/{EXTENSION}.appex"
    for bundle, tool, option in (
        (extension, "/usr/bin/pluginkit", "-r"),
        (app, LSREGISTER, "-u"),
    ):
        if not bundle.is_dir():
            continue
        try:
            run(tool, option, bundle)
        except (OSError, subprocess.CalledProcessError) as error:
            print(f"Warning: Could not unregister {bundle}: {error}", file=sys.stderr)


def package_app(build_dir, app, version):
    packages = build_dir / "packages"
    packages.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=build_dir, prefix=".package-") as directory:
        staging = Path(directory)
        contents = staging / "dmg-contents"
        contents.mkdir()
        run("ditto", app, contents / app.name)
        (contents / "Applications").symlink_to("/Applications", target_is_directory=True)
        dmg, archive = (staging / name for name in package_names(version))
        run_logged(build_dir / "package.log", "hdiutil", "create", "-volname", APP,
                   "-srcfolder", contents, "-format", "UDZO", dmg)
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
        for artifact in (dmg, archive):
            artifact.with_name(artifact.name + ".sha256").write_text(checksum(artifact), encoding="ascii")
        for artifact in (dmg, archive):
            for path in (artifact, artifact.with_name(artifact.name + ".sha256")):
                os.replace(path, packages / path.name)
    print(f"Packages: {packages}")


def main():
    parser = argparse.ArgumentParser(description="Build and package the OneClick macOS release.")
    parser.add_argument("--build-dir", type=Path, default=DEFAULT_BUILD_DIR, help="Build and package directory")
    parser.add_argument("--no-check", action="store_true", help="Skip the version consistency check")
    args = parser.parse_args()
    try:
        if not args.no_check:
            run(*script("version.py", "check"))
        version = current_version()
        build_dir = args.build_dir.resolve()
        build_dir.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="oneclick-release-") as directory:
            work_dir = Path(directory)
            try:
                app = build_app(work_dir, build_dir / "build.log", version)
                package_app(build_dir, app, version)
            finally:
                unregister_build_app(work_dir / BUILT_APP)
    except subprocess.CalledProcessError as error:
        parser.exit(error.returncode, f"Build error: {error.cmd[0]} exited with status {error.returncode}.\n")
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Build error: {error}\n")


if __name__ == "__main__":
    main()
