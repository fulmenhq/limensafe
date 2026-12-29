#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Restore the annotated release tag after actions/checkout peels it locally.

set -euo pipefail
# shellcheck source=scripts/release-gh.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-gh.sh"

for git_var in $(compgen -e); do
    case "$git_var" in
        GIT_COMMITTER_NAME | GIT_COMMITTER_EMAIL | GIT_AUTHOR_NAME | GIT_AUTHOR_EMAIL) ;;
        GIT_*) unset "$git_var" ;;
    esac
done
unset git_var
export GIT_NO_REPLACE_OBJECTS=1

die() {
    echo "error: $*" >&2
    exit 1
}

repo="fulmenhq/limensafe"
tag="${LIMENSAFE_RELEASE_TAG:-}"
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'canonical LIMENSAFE_RELEASE_TAG required'
[[ -n "${GH_TOKEN:-}" ]] || die 'GH_TOKEN required for the tag lookup'

case "$(git config --get remote.origin.url)" in
    "https://github.com/$repo" | "https://github.com/$repo.git") ;;
    *) die 'origin must identify github.com/fulmenhq/limensafe' ;;
esac

ref_json="$(release_gh api "repos/$repo/git/ref/tags/$tag")" || die 'remote release tag is absent'
remote_type="$(jq -r '.object.type // empty' <<< "$ref_json")"
remote_object="$(jq -r '.object.sha // empty' <<< "$ref_json")"
[[ "$remote_type" == tag ]] || die 'remote release tag must be annotated'
[[ "$remote_object" =~ ^[0-9a-f]{40}$ ]] || die 'remote tag object is invalid'

if [[ -n "${LIMENSAFE_EXPECTED_TAG_OBJECT+x}" ]]; then
    [[ "$LIMENSAFE_EXPECTED_TAG_OBJECT" =~ ^[0-9a-f]{40}$ &&
        "$remote_object" == "$LIMENSAFE_EXPECTED_TAG_OBJECT" ]] ||
        die 'remote tag object differs from the verified object'
fi

if [[ "$(git cat-file -t "$remote_object" 2>/dev/null || true)" == tag ]]; then
    git update-ref "refs/tags/$tag" "$remote_object"
else
    authorization="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
    [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::add-mask::$authorization"
    GIT_CONFIG_COUNT=1 \
        GIT_CONFIG_KEY_0='http.https://github.com/.extraheader' \
        GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $authorization" \
        git fetch --quiet --no-tags origin "+refs/tags/$tag:refs/tags/$tag"
fi

[[ "$(git rev-parse "refs/tags/$tag")" == "$remote_object" &&
    "$(git cat-file -t "refs/tags/$tag")" == tag &&
    "$(git rev-parse "refs/tags/$tag^{}")" == "$(git rev-parse HEAD)" ]] ||
    die 'runner-local tag is not the remote annotated tag at HEAD'

echo "[ok] restored runner-local annotated tag $tag"
