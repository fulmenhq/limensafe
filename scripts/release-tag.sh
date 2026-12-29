#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Create a local signed tag only. Pushing is a separate maintainer action.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-tag-common.sh"
cd "$root"
tag_version
tag_identity
tag_selector
tag_gpg_home
tag_checkout
tag_remote_absent
[[ -z "$(git show-ref --tags "refs/tags/$LIMENSAFE_RELEASE_TAG" || true)" ]] || { echo 'error: local tag already exists' >&2; exit 1; }
message="$(tag_message_file)"
export GNUPGHOME="$LIMENSAFE_GPG_HOMEDIR" GIT_COMMITTER_NAME="$LIMENSAFE_TAGGER_NAME" GIT_COMMITTER_EMAIL="$LIMENSAFE_TAGGER_EMAIL"
git -c gpg.format=openpgp -c gpg.program=gpg -c gpg.openpgp.program=gpg tag -s -a --cleanup=verbatim -u "$LIMENSAFE_PGP_KEY_ID" -F "$message" "$LIMENSAFE_RELEASE_TAG" HEAD
if ! "$root/scripts/release-verify-tag.sh"; then
    git tag -d "$LIMENSAFE_RELEASE_TAG" > /dev/null
    echo 'error: deleted newly created tag after verification failure' >&2
    exit 1
fi
echo '[ok] signed tag created locally only'
