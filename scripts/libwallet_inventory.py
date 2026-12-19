#!/usr/bin/env python3
"""Offline evidence for Tibane's libwallet 0.5.20 integration. Python 3.11+."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tomllib
from urllib.parse import unquote, urljoin, urlparse
from zipfile import BadZipFile, ZipFile


ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.5.20"
# Review these together when the dependency changes. The native manifest is
# generated at publication and is absent from the upstream Git tree.
REVISION = "7b21bda57572a0f5f53519e1acb7a49425e9d565"
PUB_SHA256 = "556f8de3afe63d701b607de96d082ab732c59bc924274f88595e53061005880d"
MANIFEST_SHA256 = "a7925348ba7e73fcf0b656e78c7780b0c29b7ad136716a30e32edc92890a51b5"
POD_CHECKSUM = "882484a8e8b423831aaf4cb772df9b620bf1fdfd"
ABIS = {"arm64-v8a": "arm64", "armeabi-v7a": "arm", "x86_64": "x64"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_hash(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def git(directory, *args):
    return subprocess.check_output(
        ["git", "--no-optional-locks", "-c", "core.fsmonitor=false", *args],
        cwd=directory, env={**os.environ, "GIT_NO_LAZY_FETCH": "1"},
    )


def field(text, pattern):
    matches = re.findall(pattern, text, re.MULTILINE)
    require(len(matches) == 1, f"Expected one lock or version field matching {pattern}")
    return matches[0]


def dependencies(root):
    # Read only known scalar fields in Pub's generated lockfile format.
    lock = (root / "pubspec.lock").read_text(encoding="utf-8")
    packages = {}
    for name in ("libwallet", "biometric_storage", "crypto", "cryptography",
                 "flutter_secure_storage", "local_auth", "solana_mobile_client"):
        block = field(lock, rf"^  {name}:\n((?:    .*\n)+)")
        require(field(block, r'^      url: "([^"]+)"$') == "https://pub.dev" and
                field(block, r'^    source: (\S+)$') == "hosted",
                f"Unexpected dependency source for {name}")
        packages[name] = {
            "version": field(block, r'^    version: "([^"]+)"$'),
            "sha256": field(block, r'^      sha256: "?([0-9a-f]{64})"?$'),
        }
    require(packages["libwallet"] == {"version": VERSION, "sha256": PUB_SHA256},
            "Unexpected libwallet package version or archive digest in pubspec.lock")
    pods = (root / "ios/Podfile.lock").read_text(encoding="utf-8")
    require(field(pods, r"^  - libwallet \(([\d.]+)\)$") == VERSION and
            field(pods, r"^  libwallet: ([a-f0-9]{40})$") == POD_CHECKSUM,
            "Unexpected libwallet version or spec checksum in ios/Podfile.lock")
    config = root / ".dart_tool/package_config.json"
    entries = [p for p in json.loads(config.read_bytes())["packages"] if p["name"] == "libwallet"]
    require(len(entries) == 1, "Expected one resolved libwallet package")
    uri = urlparse(urljoin(config.as_uri(), entries[0]["rootUri"]))
    require(uri.scheme == "file" and not uri.netloc, "Expected a local libwallet package")
    package = Path(unquote(uri.path))
    version = field((package / "pubspec.yaml").read_text(encoding="utf-8"), r"^version: (\S+)$")
    require(version == VERSION, "Resolved libwallet package version differs from lockfile")
    manifest = (package / "native_checksums.json").read_bytes()
    require(digest(manifest) == MANIFEST_SHA256, "Unexpected native_checksums.json digest")
    pins = json.loads(manifest)
    require(pins["version"] == VERSION, "Native pin version mismatch")
    return packages, package, pins["assets"]


def source_inventory(source, package):
    """Compare published integration files with the pinned local Git objects."""
    archive = git(source, "archive", "--format=tar", REVISION, "rust/Cargo.toml",
                  "rust/Cargo.lock", "dart/pubspec.yaml", "dart/lib", "dart/hook",
                  "dart/ios", "dart/android")
    files = {}
    crates = []
    with tarfile.open(fileobj=io.BytesIO(archive)) as tree:
        for member in tree:
            if not member.isfile():
                continue
            data = tree.extractfile(member).read()
            files[member.name] = digest(data)
            if member.name.startswith("dart/"):
                require(file_hash(package / member.name[5:]) == files[member.name],
                        f"Resolved package differs from {REVISION} in {member.name}")
            elif member.name == "rust/Cargo.lock":
                crates = tomllib.loads(data.decode())["package"]
    require(any(c["name"] == "libwallet" and c["version"] == VERSION for c in crates),
            "Unexpected Rust crate version")
    return {
        "revision": REVISION,
        "source_sha256": files,
        "cargo_lock": [{k: c[k] for k in ("name", "version", "source", "checksum") if k in c}
                       for c in crates],
    }


def android_libraries(apk, inputs, llvm_strip, pins):
    expected = {
        f"lib/{abi}/liblibwallet-android-{arch}-v{VERSION}.so": f"liblibwallet-android-{arch}.so"
        for abi, arch in ABIS.items()
    }
    result = {}
    with ZipFile(apk) as archive:
        libraries = [p for p in archive.namelist() if p.startswith("lib/") and
                     "libwallet" in p and p.endswith(".so")]
        require(sorted(libraries) == sorted(expected),
                "Expected one libwallet library per ABI in a universal APK")
        for member, asset in expected.items():
            raw = inputs / member.removeprefix("lib/")
            before = file_hash(raw)
            require(before == pins[asset], f"Native input mismatch for {asset}")
            with archive.open(member) as stream:
                after = hashlib.file_digest(stream, "sha256").hexdigest()
            transform = "unchanged"
            if after != before:
                # Emit a stripped copy to stdout. Leave build products untouched.
                transformed = subprocess.check_output(
                    [llvm_strip, "--strip-unneeded", "-o", "-", raw]
                )
                require(digest(transformed) == after, f"Packaged library mismatch for {member}")
                transform = "llvm-strip --strip-unneeded"
            result[member] = {"input_sha256": before, "apk_entry_sha256": after,
                              "transformation": transform}
    return result


def inventory(args):
    spec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    version = field(spec, r"^version: (\S+)$")
    require(field(spec, r"^  libwallet: (\S+)$") in (VERSION, f"^{VERSION}"),
            "Update the review pins for this app dependency")
    packages, package, pins = dependencies(ROOT)
    report = {
        "app": {
            "version": version,
            "head": git(ROOT, "rev-parse", "HEAD").decode().strip(),
            "clean_checkout": not git(ROOT, "status", "--porcelain", "--ignore-submodules"),
            "sha256": {f: file_hash(ROOT / f) for f in (
                "pubspec.yaml", "pubspec.lock", "ios/Podfile.lock", "scripts/libwallet_inventory.py"
            )},
        },
        "pub_dev_lock": packages,
        "native_checksums_json_sha256": MANIFEST_SHA256,
        "native_pins": pins,
        "pub_archive_sha256": None,
        "upstream": None,
        "android": None,
        "ios": {"locked_pod_spec_checksum": POD_CHECKSUM, "device_input_sha256": None},
    }
    if args.pub_archive:
        value = file_hash(args.pub_archive)
        require(value == PUB_SHA256, "Pub archive mismatch")
        report["pub_archive_sha256"] = value
    if args.source:
        report["upstream"] = source_inventory(args.source, package)
    if args.ios_input:
        value = file_hash(args.ios_input)
        require(value == pins["liblibwallet-ios-arm64.a"], "iOS device input mismatch")
        report["ios"]["device_input_sha256"] = value
    if args.apk:
        metadata = subprocess.check_output([args.aapt, "dump", "badging", args.apk], text=True)
        package_id, code, name = field(
            metadata, r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'"
        )
        require(package_id == "net.tibane.tibaneapp" and f"{name}+{code}" == version,
                "APK application ID or version differs from the candidate")
        report["android"] = {
            "package": package_id, "version": f"{name}+{code}", "sha256": file_hash(args.apk),
            "llvm_strip_sha256": file_hash(args.llvm_strip), "aapt_sha256": file_hash(args.aapt),
            "libraries": android_libraries(args.apk, args.android_inputs, args.llvm_strip, pins),
        }
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="local libwallet Git repository")
    parser.add_argument("--pub-archive", type=Path, help="original libwallet .tar.gz from pub.dev")
    parser.add_argument("--ios-input", type=Path, help="unlinked iOS device archive")
    parser.add_argument("--apk", type=Path, help="universal Android APK")
    parser.add_argument("--android-inputs", type=Path, help="Flutter jniLibs/lib directory")
    parser.add_argument("--aapt", type=Path, help="path to Android SDK aapt")
    parser.add_argument("--llvm-strip", type=Path, help="path to Android NDK llvm-strip")
    args = parser.parse_args()
    android = [args.apk, args.android_inputs, args.aapt, args.llvm_strip]
    if any(android) and not all(android):
        parser.error("supply --apk, --android-inputs, --aapt and --llvm-strip together")
    if args.apk:
        args.aapt = args.aapt.absolute()
        args.llvm_strip = args.llvm_strip.absolute()
    try:
        print(json.dumps(inventory(args), indent=2, sort_keys=True))
    except (OSError, ValueError, KeyError, BadZipFile, tarfile.TarError,
            subprocess.CalledProcessError) as error:
        sys.exit(f"Inventory failed: {error}")


if __name__ == "__main__":
    main()
