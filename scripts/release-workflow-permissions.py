#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus scripts/release-workflow-permissions.py at d883b89.
"""Fail closed unless the tag workflow is pinned and read-only."""

from __future__ import annotations

import json
from pathlib import Path
import re
import subprocess
import sys

try:
    import yaml
except ModuleNotFoundError:
    yaml = None


ROOT = Path(__file__).resolve().parent.parent
WORKFLOW = ROOT / ".github" / "workflows" / "release.yml"
PINNED_ACTIONS = {
    "actions/checkout": "3d3c42e5aac5ba805825da76410c181273ba90b1",
    "actions/setup-go": "924ae3a1cded613372ab5595356fb5720e22ba16",
    "actions/upload-artifact": "cf430e030ddbb5b0abf93d22962f4752f3646cd9",
    "actions/download-artifact": "9000827ccba6bdab643e8b6fd33ac0654aef8333",
}
NATIVE_CELLS = [
    ("ubuntu-latest", "linux", "amd64", "limensafe-linux-amd64"),
    ("ubuntu-latest-arm64-s", "linux", "arm64", "limensafe-linux-arm64"),
    ("macos-15", "darwin", "arm64", "limensafe-darwin-arm64"),
    ("windows-latest", "windows", "amd64", "limensafe-windows-amd64.exe"),
    ("windows-latest-arm64-s", "windows", "arm64", "limensafe-windows-arm64.exe"),
]
FORBIDDEN = (
    r"\bgh\s+release\b",
    r"\bgh\s+pr\b",
    r"\bgh\s+workflow\b",
    r"\bcurl\b",
    r"\bwget\b",
    r"\bgit\s+push\b",
    r"softprops/action-gh-release",
    r"actions/create-release",
    r"ncipollo/release-action",
)
SECRET_CONTEXT = re.compile(r"\bsecrets\s*[.\[]", re.IGNORECASE)
READ_TAG_API = 'tag_json="$(gh api "repos/fulmenhq/limensafe/git/tags/$tag_object")"'


class ValidationError(Exception):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValidationError(message)


def unique_mapping(items: list[tuple]) -> dict:
    mapping = {}
    for key, value in items:
        require(
            isinstance(key, (str, bool)) and key not in mapping,
            f"invalid or duplicate YAML key: {key!r}",
        )
        mapping[key] = value
    return mapping


def load_workflow(text: str) -> dict:
    require("\r" not in text and "\t" not in text, "workflow has CR bytes or tabs")
    if yaml is not None:

        class WorkflowLoader(yaml.SafeLoader):
            def construct_mapping(self, node, deep=False):
                return unique_mapping(self.construct_pairs(node, deep=deep))

        try:
            for token in yaml.scan(text, Loader=WorkflowLoader):
                require(
                    not isinstance(token, (yaml.AliasToken, yaml.AnchorToken)),
                    "workflow must not contain YAML anchors or aliases",
                )
            loaded = yaml.load(text, Loader=WorkflowLoader)
        except yaml.YAMLError as error:
            raise ValidationError(f"invalid YAML: {error}") from error
    else:
        command = subprocess.run(
            ["yq", "eval", "-o=json", "-"],
            input=text,
            text=True,
            capture_output=True,
            check=False,
        )
        require(command.returncode == 0, f"invalid YAML: {command.stderr.strip()}")
        loaded = json.loads(command.stdout, object_pairs_hook=unique_mapping)
    require(isinstance(loaded, dict), "workflow root must be a mapping")
    return loaded


def workflow_on(document: dict) -> object:
    return document.get("on", document.get(True))


def assert_pinned_action(job: str, step: dict, source: str) -> None:
    uses = step.get("uses")
    require(isinstance(uses, str) and "@" in uses, f"{job}: malformed action reference")
    action, pin = uses.split("@", 1)
    require(PINNED_ACTIONS.get(action) == pin, f"{job}: unexpected action pin {uses}")
    require(
        re.fullmatch(r"[0-9a-f]{40}", pin) is not None,
        f"{job}: action is not SHA pinned",
    )
    require(
        re.search(re.escape(uses) + r"\s+#\s*v\d", source) is not None,
        f"{job}: action lacks version comment",
    )
    if action == "actions/checkout":
        settings = step.get("with")
        require(
            isinstance(settings, dict) and settings.get("persist-credentials") is False,
            f"{job}: checkout retains credentials",
        )


def assert_script(job: str, script: str) -> None:
    for pattern in FORBIDDEN:
        require(
            re.search(pattern, script) is None,
            f"{job}: forbidden workflow content {pattern}",
        )
    for line in script.splitlines():
        if re.search(r"\bgh\s+api\b", line):
            require(
                job == "verify-signature" and line.strip() == READ_TAG_API,
                f"{job}: only the pinned tag read may call gh api",
            )


def assert_job(name: str, job: dict, source: str) -> None:
    require(isinstance(job, dict), f"{name}: job is not a mapping")
    require(
        job.get("permissions") == {"contents": "read"},
        f"{name}: permissions must be contents: read",
    )
    for key in ("environment", "secrets", "container", "services", "uses"):
        require(key not in job, f"{name}: forbidden job key {key}")
    require(
        job.get("if") == "startsWith(github.ref, 'refs/tags/v')",
        f"{name}: wrong tag guard",
    )
    steps = job.get("steps")
    require(isinstance(steps, list) and steps, f"{name}: missing steps")
    for step in steps:
        require(isinstance(step, dict), f"{name}: step is not a mapping")
        require(
            "continue-on-error" not in step, f"{name}: continue-on-error is forbidden"
        )
        if "uses" in step:
            assert_pinned_action(name, step, source)
        if "run" in step:
            require(isinstance(step["run"], str), f"{name}: run must be text")
            assert_script(name, step["run"])


def validate(text: str) -> None:
    document = load_workflow(text)
    require(SECRET_CONTEXT.search(text) is None, "workflow must not reference secrets")
    top_keys = {"on" if key is True else key for key in document}
    require(
        top_keys == {"name", "on", "defaults", "permissions", "jobs"},
        "unexpected top-level keys",
    )
    require(
        workflow_on(document) == {"push": {"tags": ["v*"]}},
        "workflow must only trigger on v* tag pushes",
    )
    require(
        document.get("defaults") == {"run": {"shell": "bash"}},
        "bash must be the global shell",
    )
    require(
        document.get("permissions") == {"contents": "read"},
        "workflow permissions must be contents: read",
    )
    jobs = document.get("jobs")
    require(
        isinstance(jobs, dict)
        and set(jobs) == {"verify-signature", "build-native", "assemble-artifacts"},
        "unexpected release jobs",
    )
    for name, job in jobs.items():
        assert_job(name, job, text)

    verify = jobs["verify-signature"]
    require(
        verify.get("runs-on") == "ubuntu-latest", "verify-signature runner mismatch"
    )
    require(
        verify.get("outputs")
        == {
            "commit": "${{ steps.verify.outputs.commit }}",
            "tag_object": "${{ steps.verify.outputs.tag_object }}",
        },
        "verify-signature outputs mismatch",
    )
    verify_script = "\n".join(str(step.get("run", "")) for step in verify["steps"])
    for required in (
        "ci-install-decernor.sh",
        "release-restore-tag-ref.sh",
        "release-guard-tag-version.sh",
        "release-workflow-pin.py verify-commit",
        "verify-pinned-tag.sh",
        "release-verify-committed-anchors.sh",
    ):
        require(required in verify_script, f"verify-signature missing {required}")

    build = jobs["build-native"]
    require(
        build.get("needs") == "verify-signature",
        "build-native must depend on tag verification",
    )
    require(
        build.get("runs-on") == "${{ matrix.runner }}",
        "build-native must use its native runner matrix",
    )
    matrix = ((build.get("strategy") or {}).get("matrix") or {}).get("include")
    require(isinstance(matrix, list), "build-native must define a native matrix")
    observed = [
        (row.get("runner"), row.get("goos"), row.get("goarch"), row.get("asset"))
        for row in matrix
        if isinstance(row, dict)
    ]
    require(
        observed == NATIVE_CELLS,
        "build-native matrix does not match the five approved native cells",
    )
    build_script = "\n".join(str(step.get("run", "")) for step in build["steps"])
    for required in (
        "go env GOOS",
        "go env GOARCH",
        "go test ./internal/server/...",
        "go build -trimpath",
    ):
        require(required in build_script, f"build-native missing {required}")
    require(
        "LIMENSAFE_EXPECTED_TAG_OBJECT" in str(build),
        "build-native must bind the verified tag object",
    )
    require(
        "GOOS=" not in build_script and "GOARCH=" not in build_script,
        "build-native must not cross compile",
    )

    assemble = jobs["assemble-artifacts"]
    require(
        assemble.get("needs") == ["verify-signature", "build-native"],
        "assemble-artifacts dependency mismatch",
    )
    require(
        assemble.get("runs-on") == "ubuntu-latest", "assemble-artifacts runner mismatch"
    )
    assemble_script = "\n".join(str(step.get("run", "")) for step in assemble["steps"])
    require(
        assemble_script.count("release-assets.py verify-build") == 2,
        "assembly must verify before and after manifests",
    )
    require(
        "--packages-only" in assemble_script,
        "assembly must reject unexpected packages before checksums",
    )
    require(
        "generate-checksums.sh" in assemble_script,
        "assembly must generate both manifests",
    )
    require(
        "merge-multiple: false" in text,
        "artifact download must preserve artifact boundaries",
    )


def mutated(text: str) -> list[tuple[str, str]]:
    return [
        ("workflow-write", text.replace("contents: read", "contents: write", 1)),
        (
            "duplicate-permissions",
            text.replace("  contents: read", "  contents: write\n  contents: read", 1),
        ),
        (
            "secret-context",
            text.replace(
                "GH_TOKEN: ${{ github.token }}", "GH_TOKEN: ${{ secrets.TOKEN }}", 1
            ),
        ),
        (
            "unpinned-action",
            text.replace(
                "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
                "actions/checkout@v4",
                1,
            ),
        ),
        (
            "retained-credentials",
            text.replace("persist-credentials: false", "persist-credentials: true", 1),
        ),
        (
            "release-write",
            text.replace(
                "go test ./internal/server/...", "gh release create v0.2.1", 1
            ),
        ),
        ("mutating-api", text.replace("gh api", "gh api --method POST", 1)),
        (
            "cross-compile",
            text.replace(
                "go build -trimpath", "GOOS=linux GOARCH=amd64 go build -trimpath", 1
            ),
        ),
        (
            "extra-runner",
            text.replace(
                "asset: limensafe-linux-amd64",
                "asset: limensafe-linux-amd64\n          - runner: ubuntu-latest\n            goos: darwin\n            goarch: amd64\n            asset: limensafe-darwin-amd64",
                1,
            ),
        ),
    ]


def main(arguments: list[str]) -> None:
    mode = arguments[0] if arguments else "check"
    source = WORKFLOW.read_text(encoding="utf-8")
    if mode == "check" and len(arguments) == 1:
        validate(source)
        print("[ok] read-only native release workflow validated")
    elif mode == "mutations" and len(arguments) == 1:
        validate(source)
        for name, candidate in mutated(source):
            try:
                validate(candidate)
            except ValidationError:
                continue
            raise SystemExit(f"error: mutation unexpectedly passed: {name}")
        print("[ok] read-only workflow mutations rejected")
    else:
        raise SystemExit("usage: release-workflow-permissions.py check|mutations")


if __name__ == "__main__":
    main(sys.argv[1:])
