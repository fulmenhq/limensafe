#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-gh.sh"
source "$root/scripts/release-tag-common.sh"
cd "$root"
tag_version
"$root/scripts/release-verify-tag.sh"
local_object="$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG")"
tag_ref="$(release_gh api "repos/fulmenhq/limensafe/git/ref/tags/$LIMENSAFE_RELEASE_TAG")"
[[ "$(jq -r '.object.type' <<< "$tag_ref")" == tag && "$(jq -r '.object.sha' <<< "$tag_ref")" == "$local_object" ]] || { echo 'error: remote annotated tag object differs from local tag' >&2; exit 1; }
tag_json="$(release_gh api "repos/fulmenhq/limensafe/git/tags/$local_object")"
jq -e --arg tag "$LIMENSAFE_RELEASE_TAG" --arg commit "$(git rev-parse HEAD)" '.tag == $tag and .object.type == "commit" and .object.sha == $commit and .verification.verified == true and .verification.reason == "valid"' <<< "$tag_json" > /dev/null
echo '[ok] remote annotated tag and GitHub verification match'
