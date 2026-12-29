#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
"""Verify Go, Homebrew, and Scoop surfaces against staged release digests."""

from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse
import urllib.request
import zipfile

MODULE_PATH = "github.com/fulmenhq/limensafe"
REPO_SLUG = "fulmenhq/limensafe"
DEFAULT_GOPROXY_URL = "https://proxy.golang.org"
DEFAULT_GOSUMDB_URL = "https://sum.golang.org"
DEFAULT_HOMEBREW_FORMULA_URL = (
    "https://raw.githubusercontent.com/fulmenhq/homebrew-tap/main/Formula/limensafe.rb"
)
DEFAULT_SCOOP_MANIFEST_URL = (
    "https://raw.githubusercontent.com/fulmenhq/scoop-bucket/main/bucket/limensafe.json"
)
BREW_TARGETS = (
    "limensafe-darwin-arm64",
    "limensafe-linux-amd64",
    "limensafe-linux-arm64",
)
SCOOP_TARGETS = {
    "64bit": "limensafe-windows-amd64.exe",
    "arm64": "limensafe-windows-arm64.exe",
}
ROOT = Path(__file__).resolve().parent.parent


def die(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def sha256sums(directory: Path) -> dict[str, str]:
    path = directory / "SHA256SUMS"
    if not path.is_file() or path.is_symlink():
        die(f"missing regular {path}")
    rows: dict[str, str] = {}
    for line in path.read_text(encoding="ascii").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *]([^/\\\s]+)", line)
        if match is None:
            die(f"malformed SHA256SUMS line: {line!r}")
        digest, name = match.groups()
        if name in rows:
            die(f"duplicate SHA256SUMS entry: {name}")
        rows[name] = digest
    if set(rows) != set(BREW_TARGETS) | set(SCOOP_TARGETS.values()):
        die("staged SHA256SUMS does not cover exactly the five packages")
    for name, digest in rows.items():
        asset = directory / name
        if (
            not asset.is_file()
            or asset.is_symlink()
            or hashlib.sha256(asset.read_bytes()).hexdigest() != digest
        ):
            die(f"staged asset does not match SHA256SUMS: {name}")
    return rows


def allowed_url(raw: str) -> None:
    parsed = urllib.parse.urlparse(raw)
    if parsed.scheme == "https" and parsed.hostname:
        return
    if parsed.scheme == "http" and parsed.hostname == "127.0.0.1":
        return
    die(f"disallowed registry URL: {raw}")


def fetch(raw: str) -> bytes:
    allowed_url(raw)
    try:
        with urllib.request.urlopen(raw, timeout=30) as response:  # nosec B310: URL allowlist above
            allowed_url(response.geturl())
            return response.read()
    except OSError as exc:
        die(f"HTTP fetch failed for {raw}: {exc}")


def fetch_json(raw: str) -> dict[str, object]:
    try:
        value = json.loads(fetch(raw).decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        die(f"invalid JSON from {raw}: {exc}")
    if not isinstance(value, dict):
        die(f"JSON root from {raw} is not an object")
    return value


def committed_blob(commit: str, path: str) -> bytes:
    environment = {
        key: value for key, value in os.environ.items() if not key.startswith("GIT_")
    }
    environment["GIT_NO_REPLACE_OBJECTS"] = "1"
    result = subprocess.run(
        [
            "git",
            "--no-replace-objects",
            "-C",
            str(ROOT),
            "cat-file",
            "blob",
            f"{commit}:{path}",
        ],
        capture_output=True,
        check=False,
        env=environment,
    )
    if result.returncode:
        die(f"missing {path} at commit {commit}")
    return result.stdout


def go_checksum(names, read) -> str:
    """Go module dirhash.Hash1, including the versioned prefix for zip files."""
    digest = hashlib.sha256()
    for name in sorted(names):
        if "\n" in name:
            die("invalid newline in module file name")
        digest.update(f"{hashlib.sha256(read(name)).hexdigest()}  {name}\n".encode())
    return "h1:" + base64.b64encode(digest.digest()).decode("ascii")


def verify_go(tag: str, commit: str) -> None:
    proxy = os.environ.get("LIMENSAFE_GOPROXY_URL", DEFAULT_GOPROXY_URL).rstrip("/")
    sumdb = os.environ.get("LIMENSAFE_GOSUMDB_URL", DEFAULT_GOSUMDB_URL).rstrip("/")
    base = f"{proxy}/{MODULE_PATH}/@v/{tag}"
    info = fetch_json(f"{base}.info")
    if info.get("Version") != tag:
        die(f"Go proxy version mismatch: expected {tag!r}, got {info.get('Version')!r}")
    expected_mod = committed_blob(commit, "go.mod")
    if fetch(f"{base}.mod") != expected_mod:
        die(f"Go proxy .mod does not match {commit}:go.mod")
    sum = fetch(f"{sumdb}/lookup/{MODULE_PATH}@{tag}").decode("utf-8", errors="replace")
    prefix = f"{MODULE_PATH}@{tag}/"
    try:
        archive = zipfile.ZipFile(io.BytesIO(fetch(f"{base}.zip")))
        names = archive.namelist()
        if (
            not names
            or len(names) != len(set(names))
            or any(
                not name.startswith(prefix) or ".." in Path(name).parts
                for name in names
            )
        ):
            die("Go module zip has an invalid entry")
        for version, digest in (
            (tag, go_checksum(names, archive.read)),
            (tag + "/go.mod", go_checksum(["go.mod"], lambda _: expected_mod)),
        ):
            if f"{MODULE_PATH} {version} {digest}" not in sum.splitlines():
                die(f"sumdb checksum mismatch for {MODULE_PATH} {version}")
        if archive.read(f"{prefix}go.mod") != expected_mod:
            die(f"Go module zip go.mod does not match {commit}:go.mod")
        for name in ("LICENSE", "NOTICE"):
            if archive.read(f"{prefix}{name}") != committed_blob(commit, name):
                die(f"Go module zip {name} does not match {commit}:{name}")
    except (KeyError, zipfile.BadZipFile) as exc:
        die(f"invalid Go module zip: {exc}")
    print(f"[ok] Go module proxy and sumdb verified for {MODULE_PATH}@{tag}")


def verify_brew(tag: str, digests: dict[str, str]) -> None:
    url = os.environ.get("LIMENSAFE_HOMEBREW_FORMULA_URL", DEFAULT_HOMEBREW_FORMULA_URL)
    text = fetch(url).decode("utf-8", errors="replace")
    version = tag.removeprefix("v")
    if not re.search(r"^\s*class\s+Limensafe\s*<\s*Formula\b", text, re.M):
        die("Homebrew formula does not declare class Limensafe < Formula")
    if not re.search(r'^\s*license\s+"MIT"\s*$', text, re.M):
        die("Homebrew formula license must be MIT")
    if re.search(r"^\s*bottle\s+do\b", text, re.M):
        die("Homebrew formula must not contain a bottle block")
    if any(
        token in text
        for token in ("write_env_script", 'system "strip"', "def post_install")
    ):
        die("Homebrew formula contains a binary-mutating statement")
    versions = re.findall(r"^\s*version\b(.*)$", text, re.M)
    if versions and [v.strip() for v in versions] != [f'"{version}"']:
        die("Homebrew formula version mismatch")
    # Accept the tap's two-level platform DSL. Never execute downloaded Ruby.
    expected = {
        ("on_macos", "on_arm"): "limensafe-darwin-arm64",
        ("on_linux", "on_arm"): "limensafe-linux-arm64",
        ("on_linux", "on_intel"): "limensafe-linux-amd64",
    }
    found = set()
    stack = []
    pending = None
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if pending is not None:
            if not digests.get(pending) or line != f'sha256 "{digests[pending]}"':
                die(f"Homebrew formula sha256 mismatch for {pending}")
            found.add(pending)
            pending = None
        elif match := re.fullmatch(r"(on_macos|on_linux|on_arm|on_intel) do", line):
            stack.append(match[1])
        elif line == "end" and stack:
            stack.pop()
        elif re.match(r"url\b", line):
            asset = expected.get(tuple(stack))
            if (
                not asset
                or asset in found
                or line
                != f'url "https://github.com/{REPO_SLUG}/releases/download/{tag}/{asset}"'
            ):
                die("Homebrew formula platform URL mismatch")
            pending = asset
        elif stack or re.match(r"(?:sha256\b|on_)", line):
            die("unsupported Homebrew platform declaration")
    if pending or stack or found != set(BREW_TARGETS):
        die("Homebrew formula platform assets incomplete")
    print(f"[ok] Homebrew formula verified for {tag} ({version})")


def verify_scoop(tag: str, digests: dict[str, str]) -> None:
    url = os.environ.get("LIMENSAFE_SCOOP_MANIFEST_URL", DEFAULT_SCOOP_MANIFEST_URL)
    manifest = fetch_json(url)
    if manifest.get("version") != tag.removeprefix("v"):
        die("Scoop manifest version mismatch")
    license_value = manifest.get("license")
    license_id = (
        license_value.get("identifier")
        if isinstance(license_value, dict)
        else license_value
    )
    if license_id != "MIT":
        die("Scoop manifest license must be MIT")
    for forbidden in (
        "extract_dir",
        "installer",
        "uninstaller",
        "pre_install",
        "post_install",
        "shortcuts",
        "env_add_path",
        "env_set",
    ):
        if forbidden in manifest:
            die(f"Scoop manifest must not contain {forbidden}")
    architecture = manifest.get("architecture")
    if not isinstance(architecture, dict) or set(architecture) != set(SCOOP_TARGETS):
        die("Scoop manifest architecture must declare exactly 64bit and arm64")
    for architecture_name, asset in SCOOP_TARGETS.items():
        entry = architecture[architecture_name]
        if not isinstance(entry, dict) or set(entry) - {"url", "hash", "bin"}:
            die(f"Scoop manifest architecture.{architecture_name} is malformed")
        expected_url = f"https://github.com/{REPO_SLUG}/releases/download/{tag}/{asset}#/limensafe.exe"
        if entry.get("url") != expected_url:
            die(f"Scoop manifest architecture.{architecture_name}.url mismatch")
        expected_digest = digests.get(asset)
        actual_digest = str(entry.get("hash", "")).removeprefix("sha256:").lower()
        if expected_digest is None or actual_digest != expected_digest:
            die(f"Scoop manifest architecture.{architecture_name}.hash mismatch")
        if entry.get("bin") != "limensafe.exe":
            die(f"Scoop manifest bin for {architecture_name} must expose limensafe.exe")
    print(f"[ok] Scoop manifest verified for {tag}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", required=True)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument(
        "--registry", choices=("all", "go", "brew", "scoop"), default="all"
    )
    args = parser.parse_args()
    if not re.fullmatch(
        r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", args.tag
    ):
        die("tag must be canonical vX.Y.Z")
    if not re.fullmatch(r"[0-9a-f]{40}", args.commit):
        die("commit must be 40 lowercase hex")
    digests = sha256sums(Path(args.directory))
    if args.registry in ("all", "go"):
        verify_go(args.tag, args.commit)
    if args.registry in ("all", "brew"):
        verify_brew(args.tag, digests)
    if args.registry in ("all", "scoop"):
        verify_scoop(args.tag, digests)


if __name__ == "__main__":
    main()
