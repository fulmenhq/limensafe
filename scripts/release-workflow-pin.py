#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
"""Check the closed SHA-256 manifest for committed GitHub workflows."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parent.parent
PIN_FILE = ROOT / "config" / "release" / "release-workflow.sha256"
LINE = re.compile(r"^([0-9a-f]{64})  (\.github/(?:workflows|actions)/.+)$")
ALLOWED_GIT_ENV = {
    "GIT_AUTHOR_EMAIL",
    "GIT_AUTHOR_NAME",
    "GIT_COMMITTER_EMAIL",
    "GIT_COMMITTER_NAME",
}


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    raise SystemExit(1)


def git_env() -> dict[str, str]:
    result = {
        key: value
        for key, value in os.environ.items()
        if not key.startswith("GIT_") or key in ALLOWED_GIT_ENV
    }
    result["GIT_NO_REPLACE_OBJECTS"] = "1"
    result["GIT_CONFIG_NOSYSTEM"] = "1"
    result["GIT_ATTR_NOSYSTEM"] = "1"
    return result


def git(*args: str) -> bytes:
    result = subprocess.run(
        [
            "git",
            "--no-replace-objects",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-C",
            str(ROOT),
            *args,
        ],
        capture_output=True,
        env=git_env(),
        check=False,
    )
    if result.returncode:
        fail(result.stderr.decode("utf-8", "replace").strip() or "git command failed")
    return result.stdout


def sha256(data: bytes) -> str:
    if b"\r" in data:
        fail("workflow data contains CR bytes")
    return hashlib.sha256(data).hexdigest()


def paths_from_tree(commit: str | None = None) -> list[str]:
    if commit is None:
        if (ROOT / ".github").is_symlink():
            fail(".github may not be a symlink")
        roots = [ROOT / ".github" / "workflows", ROOT / ".github" / "actions"]
        paths: list[str] = []
        for directory in roots:
            if directory.is_symlink():
                fail(
                    f"workflow directory may not be a symlink: {directory.relative_to(ROOT)}"
                )
            if not directory.is_dir():
                continue
            for path in directory.rglob("*"):
                if path.is_file() and (
                    "/actions/" in path.as_posix() or path.suffix in {".yml", ".yaml"}
                ):
                    paths.append(path.relative_to(ROOT).as_posix())
    else:
        entries = git(
            "ls-tree",
            "-r",
            "-z",
            commit,
            "--",
            ".github/workflows",
            ".github/actions",
        )
        paths = []
        for entry in entries.decode("utf-8").split("\0"):
            if not entry:
                continue
            metadata, path = entry.split("\t", 1)
            if (
                path.startswith(".github/workflows/")
                and path.endswith((".yml", ".yaml"))
            ) or path.startswith(".github/actions/"):
                mode, object_type, _ = metadata.split()
                if mode not in {"100644", "100755"} or object_type != "blob":
                    fail(f"workflow path is not a regular blob: {path}")
                paths.append(path)
    paths.sort()
    if ".github/workflows/release.yml" not in paths:
        fail("required workflow missing: .github/workflows/release.yml")
    return paths


def read_pins(data: bytes | None = None) -> dict[str, str]:
    if data is None and (PIN_FILE.is_symlink() or not PIN_FILE.is_file()):
        fail("regular workflow pin manifest required")
    content = PIN_FILE.read_bytes() if data is None else data
    if b"\r" in content:
        fail("workflow pin manifest contains CR bytes")
    result: dict[str, str] = {}
    ordered: list[str] = []
    for line in content.decode("utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        match = LINE.fullmatch(line)
        if match is None:
            fail(f"malformed workflow pin line: {line}")
        digest, path = match.groups()
        if path in result:
            fail(f"duplicate workflow pin entry: {path}")
        result[path] = digest
        ordered.append(path)
    if ordered != sorted(ordered):
        fail("workflow pin entries are not sorted")
    return result


def working_pins() -> dict[str, str]:
    result: dict[str, str] = {}
    for relative in paths_from_tree():
        path = ROOT / relative
        if path.is_symlink() or not path.is_file():
            fail(f"workflow file is missing or symlinked: {relative}")
        result[relative] = sha256(path.read_bytes())
    return result


def format_pins(pins: dict[str, str]) -> str:
    return "".join(f"{pins[path]}  {path}\n" for path in sorted(pins))


def check() -> None:
    if read_pins() != working_pins():
        fail("workflow files do not match config/release/release-workflow.sha256")
    print("[ok] workflow files match config/release/release-workflow.sha256")


def verify_commit(commit: str) -> None:
    if re.fullmatch(r"[0-9a-f]{40}", commit) is None:
        fail("full workflow commit SHA required")
    manifest_path = "config/release/release-workflow.sha256"
    entry = git("ls-tree", "-z", commit, "--", manifest_path)
    if (
        re.fullmatch(
            rb"100(644|755) blob [0-9a-f]{40}\tconfig/release/release-workflow\.sha256\x00",
            entry,
        )
        is None
    ):
        fail("regular workflow pin manifest required in the verified commit")
    current = read_pins()
    committed = read_pins(git("cat-file", "blob", f"{commit}:{manifest_path}"))
    if committed != current:
        fail(f"workflow pin manifest at {commit} differs from HEAD")
    if sorted(committed) != paths_from_tree(commit):
        fail(f"workflow tree at {commit} differs from pinned path list")
    for relative, expected in committed.items():
        actual = sha256(git("cat-file", "blob", f"{commit}:{relative}"))
        if actual != expected:
            fail(f"workflow digest mismatch at {commit}: {relative}")
    print(f"[ok] workflow pins match commit {commit}")


def update() -> None:
    PIN_FILE.parent.mkdir(parents=True, exist_ok=True)
    PIN_FILE.write_text(format_pins(working_pins()), encoding="utf-8", newline="\n")
    print("[ok] updated config/release/release-workflow.sha256")


def main(arguments: list[str]) -> None:
    if arguments == ["check"]:
        check()
    elif arguments == ["update"]:
        update()
    elif len(arguments) == 2 and arguments[0] == "verify-commit":
        verify_commit(arguments[1])
    else:
        fail("usage: release-workflow-pin.py check|update|verify-commit <commit>")


if __name__ == "__main__":
    main(sys.argv[1:])
