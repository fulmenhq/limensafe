#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-tag-common.sh"
cd "$root"
tag_version
tag_checkout
"$root/scripts/release-verify-tag.sh"
tag_remote_absent
git push origin "refs/tags/$LIMENSAFE_RELEASE_TAG:refs/tags/$LIMENSAFE_RELEASE_TAG"
"$root/scripts/release-verify-remote-tag.sh"
printf 'LIMENSAFE_EXPECTED_TAG_OBJECT=%s\n' "$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG")"
printf 'LIMENSAFE_EXPECTED_COMMIT=%s\n' "$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG^{}")"
