#!/usr/bin/env python3
"""Prepare a GitHub Release from VERSION and verify its packaged assets."""

import argparse
from base64 import b64encode
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from zipfile import BadZipFile, ZipFile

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


def sign_update_manifest(package, version, digest, public_key, private_key):
    with ZipFile(package) as archive:
        info = plistlib.loads(archive.read("OneClick.app/Contents/Info.plist"))
    bundle_identifier = "cn.wflixu.oneclick"
    if (info.get("CFBundleIdentifier") != bundle_identifier
            or info.get("CFBundleShortVersionString") != version
            or info.get("OneClickUpdatePublicKey") != public_key):
        raise ValueError("The update package does not match the app, version and public key being published.")

    key_data = private_key.encode("ascii")
    derived_public_key = subprocess.check_output(
        ["/usr/bin/openssl", "ec", "-pubout", "-param_enc", "named_curve", "-outform", "DER", "-passin", "pass:"],
        input=key_data, stderr=subprocess.DEVNULL
    )
    # SubjectPublicKeyInfo for an uncompressed P-256 public key.
    p256_header = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")
    if not derived_public_key.startswith(p256_header) or b64encode(derived_public_key).decode("ascii") != public_key:
        raise ValueError("The update signing key must be a P-256 key matching ONECLICK_UPDATE_PUBLIC_KEY.")
    manifest = json.dumps({
        "version": version, "bundleIdentifier": bundle_identifier, "asset": package.name,
        "size": package.stat().st_size, "sha256": digest,
    }, separators=(",", ":")).encode("utf-8")
    with tempfile.TemporaryDirectory(prefix="oneclick-manifest-") as directory:
        payload = Path(directory) / "manifest.json"
        payload.write_bytes(manifest)
        signature = subprocess.check_output(
            ["/usr/bin/openssl", "dgst", "-sha256", "-sign", "/dev/stdin", "-passin", "pass:", str(payload)],
            input=key_data
        )
    output = package.with_name("oneclick-update.json")
    output.write_text(json.dumps({
        "manifest": b64encode(manifest).decode("ascii"),
        "signature": b64encode(signature).decode("ascii"),
    }), encoding="utf-8")
    return output


def assets(build_dir):
    public_key = os.environ.get("ONECLICK_UPDATE_PUBLIC_KEY", "")
    # Keep the signing secret out of every subprocess environment.
    private_key = os.environ.pop("ONECLICK_UPDATE_SIGNING_KEY", "")
    if bool(public_key) != bool(private_key):
        raise ValueError("Configure both the update public key and signing key, or leave both empty.")
    version = current_version()
    names = package_names(version)
    files = []
    for name in names:
        package = build_dir / "packages" / name
        digest = package.with_name(name + ".sha256")
        expected = checksum(package)
        if digest.read_text(encoding="ascii") != expected:
            raise ValueError(f"SHA-256 mismatch for {package}.")
        files.extend((package, digest))
        if public_key and name.endswith(".app.zip"):
            files.append(sign_update_manifest(package, version, expected.split()[0], public_key, private_key))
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
    except (OSError, ValueError, KeyError, BadZipFile) as error:
        parser.exit(1, f"Release error: {error}\n")


if __name__ == "__main__":
    main()
