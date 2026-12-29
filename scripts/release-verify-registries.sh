#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Verify registry surfaces after clean-room stage-published verification.

set -euo pipefail

die() {
    echo "error: $*" >&2
    exit 1
}

root="$(cd "$(dirname "$0")/.." && pwd -P)"
directory="dist/published"
registry="all"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --directory)
            [[ $# -ge 2 ]] || die '--directory requires a path'
            directory="$2"
            shift 2
            ;;
        --directory=*)
            directory="${1#--directory=}"
            shift
            ;;
        --registry)
            [[ $# -ge 2 ]] || die '--registry requires all, go, brew, or scoop'
            registry="$2"
            shift 2
            ;;
        --registry=*)
            registry="${1#--registry=}"
            shift
            ;;
        all | go | brew | scoop)
            registry="$1"
            shift
            ;;
        -*) die "unknown option: $1" ;;
        *) directory="$1"; shift ;;
    esac
done
tag="${LIMENSAFE_RELEASE_TAG:-}"
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'canonical LIMENSAFE_RELEASE_TAG required'
case "$registry" in all | go | brew | scoop) ;; *) die 'registry must be all, go, brew, or scoop' ;; esac
[[ -z "${LIMENSAFE_SKIP_STAGE_CHECKS:-}" ]] || die 'LIMENSAFE_SKIP_STAGE_CHECKS is not permitted'
anchor="$directory.anchor"
[[ -f "$anchor" && ! -L "$anchor" ]] || die "missing $anchor; run release-stage-published first"
commit="$(awk -F= '$1=="commit" {print $2}' "$anchor")"
object="$(awk -F= '$1=="object" {print $2}' "$anchor")"
[[ "$(awk -F= '$1=="tag" {print $2}' "$anchor")" == "$tag" ]] || die 'staged anchor tag mismatch'
[[ "$commit" =~ ^[0-9a-f]{40}$ && "$object" =~ ^[0-9a-f]{40}$ ]] || die 'staged anchor is malformed'
LIMENSAFE_RELEASE_TAG="$tag" LIMENSAFE_EXPECTED_TAG_OBJECT="$object" LIMENSAFE_EXPECTED_COMMIT="$commit" \
    "$root/scripts/release-verify-published-tag.sh" > /dev/null ||
    die 'published tag no longer matches the staged anchor'
"$root/scripts/release-verify-signatures.sh" --tag "$tag" "$directory" > /dev/null ||
    die 'staged manifests no longer match the verified tag'
python3 -I -B "$root/scripts/release-verify-registries.py" \
    --directory "$directory" --tag "$tag" --commit "$commit" --registry "$registry"
