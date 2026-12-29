#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
# Manifest and anchor writers refuse to write through an existing
# entry or planted symlink, leaving link targets untouched.
set -euo pipefail
unset CI
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT

assets="$scratch/assets"
mkdir -p "$assets"
for target in linux-amd64 linux-arm64 darwin-arm64 windows-amd64.exe windows-arm64.exe; do
    printf 'artifact\n' > "$assets/limensafe-$target"
done
printf 'victim\n' > "$scratch/victim"

refused() {
    local reason="$1"
    shift
    if "$@" > "$scratch/out" 2>&1; then
        echo "error: accepted: $*" >&2
        exit 1
    fi
    grep -q -- "$reason" "$scratch/out" || {
        echo "error: refused for another reason than '$reason'" >&2
        cat "$scratch/out" >&2
        exit 1
    }
    [[ "$(cat "$scratch/victim")" == victim ]] || {
        echo 'error: the link target was written' >&2
        exit 1
    }
}

# 1. A manifest planted as a link or pre-existing file is refused, and its target is untouched.
for manifest in SHA256SUMS SHA512SUMS; do
    ln -s "$scratch/victim" "$assets/$manifest"
    refused "$manifest already exists" "$root/scripts/generate-checksums.sh" "$assets" limensafe
    rm "$assets/$manifest"
done

"$root/scripts/generate-checksums.sh" "$assets" limensafe > /dev/null
[[ -f "$assets/SHA256SUMS" && ! -L "$assets/SHA256SUMS" ]]
[[ -f "$assets/SHA512SUMS" && ! -L "$assets/SHA512SUMS" ]]

# Calling generate-checksums again on an already-populated directory is refused.
refused 'SHA256SUMS already exists' "$root/scripts/generate-checksums.sh" "$assets" limensafe

# 2. Anchor writer refuses to clobber an existing file or planted symlink (set -C).
anchor_link="$scratch/anchor-link"
ln -s "$scratch/victim" "$anchor_link"
if LIMENSAFE_RELEASE_TAG=v1.2.3 \
    LIMENSAFE_RELEASE_ANCHOR_FILE="$anchor_link" \
    LIMENSAFE_EXPECTED_TAG_OBJECT=1111111111111111111111111111111111111111 \
    LIMENSAFE_EXPECTED_COMMIT=2222222222222222222222222222222222222222 \
    "$root/scripts/release-record-anchor.sh" > /dev/null 2>&1; then
    echo 'error: release-record-anchor overwrote a planted symlink' >&2
    exit 1
fi
[[ "$(cat "$scratch/victim")" == victim ]]

echo '[ok] manifest and anchor writers refuse to write through existing entries'
