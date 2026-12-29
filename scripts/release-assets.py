#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus scripts/release-assets.py at d883b89.
"""Validate and query the committed release asset declaration (PDR-0010).

Reads config/release/release-assets.json from a verified git commit blob (never
the working tree during ceremony operations) or from a file path for unit tests
and local schema validation.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

DECLARATION_PATH = "config/release/release-assets.json"
VALID_ROLES = {"package", "manifest", "signature", "public-key", "anchor", "notes"}
VALID_SIGNATURE_SCHEMES = {"openpgp", "minisign"}
VALID_KEY_SCHEMES = {"openpgp", "minisign"}
VALID_ALGORITHMS = {"sha256", "sha512"}
CANONICAL_TAG_PATTERN = r"^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
NAME_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


def fail(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def read_blob_from_commit(repo_root: Path, commit: str, rel_path: str) -> bytes:
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        fail(f"commit must be a 40-hex SHA, got {commit!r}")
    git_env = {
        key: value for key, value in os.environ.items() if not key.startswith("GIT_")
    }
    ls = subprocess.run(
        [
            "git",
            "--no-replace-objects",
            "-C",
            str(repo_root),
            "ls-tree",
            commit,
            "--",
            rel_path,
        ],
        capture_output=True,
        text=True,
        check=False,
        env=git_env,
    )
    if ls.returncode != 0 or not ls.stdout.strip():
        fail(f"committed {rel_path} required in commit {commit}")
    mode = ls.stdout.strip().split()[0]
    if mode not in ("100644", "100755"):
        fail(f"committed {rel_path} must be a regular file in commit {commit}")
    cat = subprocess.run(
        [
            "git",
            "--no-replace-objects",
            "-C",
            str(repo_root),
            "cat-file",
            "blob",
            f"{commit}:{rel_path}",
        ],
        capture_output=True,
        check=False,
        env=git_env,
    )
    if cat.returncode != 0 or not cat.stdout:
        fail(f"could not read {rel_path} blob from commit {commit}")
    return cat.stdout


def unique_fields(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            fail(f"duplicate release declaration field: {key}")
        result[key] = value
    return result


def load_declaration(
    *, repo_root: Path, commit: str | None, file_path: str | None
) -> tuple[dict[str, Any], bytes]:
    if commit and file_path:
        fail("specify either --commit or --file, not both")
    if commit:
        raw = read_blob_from_commit(repo_root, commit, DECLARATION_PATH)
    elif file_path:
        p = Path(file_path)
        if p.is_symlink() or not p.is_file():
            fail(f"declaration file missing or symlink: {file_path}")
        raw = p.read_bytes()
    else:
        p = repo_root / DECLARATION_PATH
        if p.is_symlink() or not p.is_file():
            fail(f"declaration file missing or symlink: {DECLARATION_PATH}")
        raw = p.read_bytes()
    try:
        doc = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_fields)
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        fail(f"invalid release-assets.json: {exc}")
    if not isinstance(doc, dict):
        fail("release-assets.json root must be an object")
    return doc, raw


def validate_declaration(doc: dict[str, Any]) -> None:
    if type(doc.get("schema_version")) is not int or doc["schema_version"] != 1:
        fail("schema_version must be 1")
    if doc.get("format") != "limensafe-release-assets-v1":
        fail("format must be 'limensafe-release-assets-v1'")
    if (
        doc.get("repository") != "fulmenhq/limensafe"
        or doc.get("binary_name") != "limensafe"
    ):
        fail("repository and binary name must identify limensafe")
    if doc.get("canonical_tag_pattern") != CANONICAL_TAG_PATTERN:
        fail("canonical_tag_pattern must select stable limensafe version tags")
    if doc.get("companion_tags") != []:
        fail("companion_tags must be empty")

    intent = doc.get("default_publish_intent")
    if (
        not isinstance(intent, dict)
        or not isinstance(intent.get("prerelease"), bool)
        or not isinstance(intent.get("latest"), bool)
    ):
        fail("default_publish_intent must specify boolean prerelease and latest")
    if intent["prerelease"] and intent["latest"]:
        fail("default_publish_intent cannot set both prerelease and latest true")

    src_archives = doc.get("source_archives")
    if (
        not isinstance(src_archives, dict)
        or src_archives.get("verified") is not False
        or not isinstance(src_archives.get("note"), str)
        or not src_archives["note"].strip()
    ):
        fail("source_archives must declare verified: false and a non-empty note")

    registries = doc.get("registries")
    if not isinstance(registries, list) or not registries:
        fail("registries must be a non-empty list")
    for idx, reg in enumerate(registries):
        if (
            not isinstance(reg, dict)
            or not isinstance(reg.get("name"), str)
            or not reg["name"].strip()
            or not isinstance(reg.get("surface"), str)
            or not reg["surface"].strip()
            or type(reg.get("order")) is not int
            or reg["order"] != idx + 1
        ):
            fail(f"registries[{idx}] is invalid")

    assets = doc.get("assets")
    if not isinstance(assets, list) or not assets:
        fail("assets must be a non-empty list")

    seen_names: set[str] = set()
    manifest_names: set[str] = set()
    packages: list[dict[str, Any]] = []
    signatures: list[dict[str, Any]] = []

    for idx, asset in enumerate(assets):
        if not isinstance(asset, dict):
            fail(f"assets[{idx}] must be an object")
        name = asset.get("name")
        if not isinstance(name, str) or not NAME_PATTERN.fullmatch(
            name.replace("{tag}", "v0.0.0")
        ):
            fail(f"assets[{idx}].name is invalid: {name!r}")
        normalized_name = name.replace("{tag}", "v0.0.0").lower()
        if normalized_name in seen_names:
            fail(f"duplicate asset declaration: {name}")
        seen_names.add(normalized_name)

        role = asset.get("role")
        if not isinstance(role, str) or role not in VALID_ROLES:
            fail(f"assets[{idx}].role invalid: {role!r}")
        disp = asset.get("disposition")
        if disp != "required":
            fail(f"assets[{idx}].disposition invalid: {disp!r}")
        mult = asset.get("multiplicity")
        if type(mult) is not int or mult != 1:
            fail(f"assets[{idx}].multiplicity must be 1")
        if "{tag}" in name and role != "notes":
            fail("only release notes may use a templated asset name")

        if role == "package":
            manifests = asset.get("manifests")
            if (
                not isinstance(manifests, list)
                or not manifests
                or not all(isinstance(m, str) for m in manifests)
            ):
                fail(f"package {name} must declare non-empty manifests list")
            packages.append(asset)
        elif role == "manifest":
            algorithm = asset.get("algorithm")
            if not isinstance(algorithm, str) or algorithm not in VALID_ALGORITHMS:
                fail(
                    f"manifest {name} must declare algorithm in {sorted(VALID_ALGORITHMS)}"
                )
            if name != algorithm.upper() + "SUMS":
                fail(f"manifest {name} does not match its declared algorithm")
            manifest_names.add(name)
        elif role == "signature":
            scheme = asset.get("scheme")
            if not isinstance(scheme, str) or scheme not in VALID_SIGNATURE_SCHEMES:
                fail(f"signature {name} has unsupported scheme: {scheme!r}")
            covers = asset.get("covers")
            if not isinstance(covers, str) or not covers:
                fail(f"signature {name} must declare covers")
            signatures.append(asset)
        if role == "public-key":
            scheme = asset.get("scheme")
            if not isinstance(scheme, str) or scheme not in VALID_KEY_SCHEMES:
                fail(f"public-key {name} has unsupported scheme: {scheme!r}")
        if role in ("public-key", "anchor", "notes"):
            repo_path = asset.get("repo_path")
            if not isinstance(repo_path, str) or not all(
                NAME_PATTERN.fullmatch(part.replace("{tag}", "v0.0.0"))
                for part in repo_path.split("/")
            ):
                fail(f"{role} {name} must declare a relative repo_path")

    if not packages:
        fail("declaration must include at least one package asset")
    if manifest_names != {"SHA256SUMS", "SHA512SUMS"}:
        fail("declaration must include both checksum manifests")

    for pkg in packages:
        if (
            len(pkg["manifests"]) != len(manifest_names)
            or set(pkg["manifests"]) != manifest_names
        ):
            fail(f"package {pkg['name']} must be covered by both checksum manifests")

    signed_pairs = set()
    for sig in signatures:
        if sig["covers"] not in manifest_names:
            fail(f"signature {sig['name']} covers undeclared manifest {sig['covers']}")
        extension = {"minisign": ".minisig", "openpgp": ".asc"}[sig["scheme"]]
        if sig["name"] != sig["covers"] + extension:
            fail(
                f"signature {sig['name']} does not match its declared manifest and scheme"
            )
        signed_pairs.add((sig["covers"], sig["scheme"]))
    if signed_pairs != {
        (manifest, scheme)
        for manifest in manifest_names
        for scheme in VALID_SIGNATURE_SCHEMES
    }:
        fail("both checksum manifests require OpenPGP and minisign signatures")

    public_files = {
        (
            "public-key",
            "openpgp",
            "fulmenhq-release-signing-key.asc",
            "docs/security/release-signing-keys.asc",
        ),
        (
            "public-key",
            "minisign",
            "limensafe-minisign.pub",
            "docs/security/limensafe-minisign.pub",
        ),
        ("anchor", None, "expected-fingerprints.txt", "keys/expected-fingerprints.txt"),
        (
            "anchor",
            None,
            "expected-fingerprints.ndjson",
            "keys/expected-fingerprints.ndjson",
        ),
        ("notes", None, "release-notes-{tag}.md", "docs/releases/{tag}.md"),
    }
    if {
        (a["role"], a.get("scheme"), a["name"], a["repo_path"])
        for a in assets
        if a["role"] in ("public-key", "anchor", "notes")
    } != public_files:
        fail("public keys, anchors and notes must match the release profile")
    if {a["name"] for a in packages} != {
        "limensafe-linux-amd64",
        "limensafe-linux-arm64",
        "limensafe-darwin-arm64",
        "limensafe-windows-amd64.exe",
        "limensafe-windows-arm64.exe",
    }:
        fail("expected exactly the five native release packages")


def expand_tag(template: str, tag: str | None) -> str:
    if "{tag}" in template:
        if not tag:
            fail(f"template {template!r} requires --tag")
        return template.replace("{tag}", tag)
    return template


def cmd_validate(args: argparse.Namespace) -> None:
    repo_root = Path(args.repo_root).resolve()
    doc, raw = load_declaration(
        repo_root=repo_root, commit=args.commit, file_path=args.file
    )
    validate_declaration(doc)
    if args.tag:
        if not re.fullmatch(doc["canonical_tag_pattern"], args.tag):
            fail(f"tag {args.tag!r} does not match canonical_tag_pattern")
    if args.print_sha256:
        print(hashlib.sha256(raw).hexdigest())
    else:
        print(f"[ok] release-assets declaration valid ({len(doc['assets'])} assets)")


def cmd_list(args: argparse.Namespace) -> None:
    repo_root = Path(args.repo_root).resolve()
    doc, _ = load_declaration(
        repo_root=repo_root, commit=args.commit, file_path=args.file
    )
    validate_declaration(doc)
    tag = args.tag
    if tag and not re.fullmatch(doc["canonical_tag_pattern"], tag):
        fail(f"tag {tag!r} does not match canonical_tag_pattern")

    assets = doc["assets"]
    group = args.group
    out: list[str] = []
    for asset in assets:
        role = asset["role"]
        name = expand_tag(asset["name"], tag)
        if group == "all":
            out.append(name)
        elif group == "packages" and role == "package":
            out.append(name)
        elif group == "manifests" and role == "manifest":
            out.append(name)
        elif group == "draft" and role in ("package", "manifest"):
            out.append(name)
        elif group == "provenance" and role != "package":
            out.append(name)
        elif group == "signatures" and role == "signature":
            out.append(f"{asset['scheme']}:{asset['covers']}:{name}")
        elif group == "repo-pairs" and "repo_path" in asset:
            repo_path = expand_tag(asset["repo_path"], tag)
            out.append(f"{repo_path}:{name}")
    for line in out:
        print(line)


def cmd_field(args: argparse.Namespace) -> None:
    repo_root = Path(args.repo_root).resolve()
    doc, raw = load_declaration(
        repo_root=repo_root, commit=args.commit, file_path=args.file
    )
    validate_declaration(doc)
    if args.name == "sha256":
        print(hashlib.sha256(raw).hexdigest())
    elif args.name == "repository":
        print(doc["repository"])
    elif args.name == "binary_name":
        print(doc["binary_name"])
    else:
        fail(f"unknown field: {args.name}")


def cmd_verify_build(args: argparse.Namespace) -> None:
    doc, _ = load_declaration(
        repo_root=Path(args.repo_root).resolve(), commit=args.commit, file_path=None
    )
    validate_declaration(doc)
    if not re.fullmatch(CANONICAL_TAG_PATTERN, args.tag):
        fail(f"tag {args.tag!r} does not match canonical_tag_pattern")

    packages = {asset["name"] for asset in doc["assets"] if asset["role"] == "package"}
    manifests = {
        asset["name"]: asset["algorithm"]
        for asset in doc["assets"]
        if asset["role"] == "manifest"
    }
    expected = packages if args.packages_only else packages | manifests.keys()
    directory = Path(args.directory)
    if directory.is_symlink() or not directory.is_dir():
        fail("regular build directory required")
    actual = {entry.name for entry in directory.iterdir()}
    missing = sorted(expected - actual)
    unexpected = sorted(actual - expected)
    if missing or unexpected:
        fail(f"build inventory mismatch: missing={missing}, unexpected={unexpected}")
    for name in expected:
        path = directory / name
        if path.is_symlink() or not path.is_file() or path.stat().st_size == 0:
            fail(f"nonempty regular build asset required: {name}")

    if args.packages_only:
        print(f"[ok] build packages verified ({len(packages)} packages)")
        return

    for manifest, algorithm in manifests.items():
        seen = set()
        rows = (directory / manifest).read_text(encoding="ascii").splitlines()
        for row in rows:
            match = re.fullmatch(r"([0-9a-f]+) [ *]([^/\\]+)", row)
            if match is None:
                fail(f"malformed checksum entry in {manifest}")
            checksum, name = match.groups()
            if name not in packages or name in seen:
                fail(f"unexpected or duplicate package {name!r} in {manifest}")
            seen.add(name)
            digest = hashlib.new(algorithm)
            with (directory / name).open("rb") as binary:
                for block in iter(lambda: binary.read(1024 * 1024), b""):
                    digest.update(block)
            if checksum != digest.hexdigest():
                fail(f"checksum mismatch for {name} in {manifest}")
        if seen != packages:
            fail(f"missing package entries in {manifest}: {sorted(packages - seen)}")
    print(f"[ok] build inventory verified ({len(expected)} assets)")


def main() -> None:
    default_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description="Validate/query release-assets.json")
    parser.add_argument("--repo-root", default=str(default_root))
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_val = sub.add_parser("validate")
    p_val.add_argument("--commit")
    p_val.add_argument("--file")
    p_val.add_argument("--tag")
    p_val.add_argument("--print-sha256", action="store_true")
    p_val.set_defaults(func=cmd_validate)

    p_list = sub.add_parser("list")
    p_list.add_argument("--commit")
    p_list.add_argument("--file")
    p_list.add_argument("--tag")
    p_list.add_argument(
        "--group",
        required=True,
        choices=[
            "all",
            "packages",
            "manifests",
            "draft",
            "provenance",
            "signatures",
            "repo-pairs",
        ],
    )
    p_list.set_defaults(func=cmd_list)

    p_field = sub.add_parser("field")
    p_field.add_argument("--commit")
    p_field.add_argument("--file")
    p_field.add_argument(
        "--name", required=True, choices=["sha256", "repository", "binary_name"]
    )
    p_field.set_defaults(func=cmd_field)

    p_build = sub.add_parser("verify-build")
    p_build.add_argument("--commit", required=True)
    p_build.add_argument("--tag", required=True)
    p_build.add_argument("--directory", required=True)
    p_build.add_argument("--packages-only", action="store_true")
    p_build.set_defaults(func=cmd_verify_build)

    args = parser.parse_args()
    try:
        args.func(args)
    except (OSError, UnicodeError) as exc:
        fail(str(exc))


if __name__ == "__main__":
    main()
