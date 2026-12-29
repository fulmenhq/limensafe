#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
# Negative controls for the read-only native release workflow and its digest pin.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 -I -B "$root/scripts/release-workflow-permissions.py" check
python3 -I -B "$root/scripts/release-workflow-permissions.py" mutations
python3 -I -B "$root/scripts/release-workflow-pin.py" check

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
repo="$scratch/repo"
mkdir -p "$repo/.github/workflows" "$repo/config/release" "$repo/scripts"
cp "$root/.github/workflows/ci.yml" "$root/.github/workflows/release.yml" "$repo/.github/workflows/"
cp "$root/config/release/release-workflow.sha256" "$repo/config/release/"
cp "$root/scripts/release-workflow-pin.py" "$repo/scripts/"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
good_commit="$(git -C "$repo" rev-parse HEAD)"

(cd "$repo" && python3 -I -B scripts/release-workflow-pin.py verify-commit "$good_commit") >"$scratch/good.out"
grep -qxF "[ok] workflow pins match commit $good_commit" "$scratch/good.out"

printf '\n' >> "$repo/.github/workflows/release.yml"
git -C "$repo" add .github/workflows/release.yml
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm changed
bad_commit="$(git -C "$repo" rev-parse HEAD)"

if (cd "$repo" && python3 -I -B scripts/release-workflow-pin.py verify-commit "$bad_commit") >"$scratch/changed.out" 2>&1; then
    echo 'error: accepted a workflow changed without a digest update' >&2
    exit 1
fi
grep -q 'workflow digest mismatch' "$scratch/changed.out"

# A replace ref must not make a changed commit inherit the earlier pin set.
git -C "$repo" replace "$bad_commit" "$good_commit"
if (cd "$repo" && python3 -I -B scripts/release-workflow-pin.py verify-commit "$bad_commit") >"$scratch/replaced.out" 2>&1; then
    echo 'error: followed a git replace ref while reading workflow pins' >&2
    exit 1
fi
grep -q 'workflow digest mismatch' "$scratch/replaced.out"

git -C "$repo" checkout -q --detach "$good_commit"
mkdir -p "$repo/.github/actions/fixture"
ln -s ../../workflows/release.yml "$repo/.github/actions/fixture/action.yml"
git -C "$repo" add .github/actions/fixture/action.yml
git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm 'add symlink fixture'
symlink_commit="$(git -C "$repo" rev-parse HEAD)"
if (cd "$repo" && python3 -I -B scripts/release-workflow-pin.py verify-commit "$symlink_commit") >"$scratch/symlink.out" 2>&1; then
    echo 'error: accepted a symlink in the committed workflow/action tree' >&2
    exit 1
fi
grep -q 'workflow path is not a regular blob' "$scratch/symlink.out"

echo '[ok] native release workflow and pin controls passed'
