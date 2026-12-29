#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Validate the only release tag input and, in strict mode, bind it to main.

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
root="$(git rev-parse --show-toplevel)"
cd "$root"

[[ -z "${RELEASE_TAG+x}" ]] || die 'generic RELEASE_TAG is forbidden, use LIMENSAFE_RELEASE_TAG'
version="$(cat VERSION)"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'VERSION must contain one stable semantic version'
tag="${LIMENSAFE_RELEASE_TAG:-}"
[[ -n "$tag" ]] || die 'LIMENSAFE_RELEASE_TAG is required'
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'release tag must be canonical vX.Y.Z'
[[ "$tag" == "v$version" ]] || die 'release tag does not match VERSION'

[[ "${LIMENSAFE_REQUIRE_TAG:-0}" != 1 ]] && {
    echo "[ok] release tag guard passed for $tag"
    exit 0
}

git symbolic-ref -q HEAD > /dev/null && die 'strict release work requires a detached checkout'
[[ -z "$(git status --porcelain --untracked-files=normal)" ]] ||
    die 'strict release work requires a clean checkout'
case "$(git config --get remote.origin.url)" in
    "https://github.com/$repo" | "https://github.com/$repo.git") ;;
    *) die 'origin must identify github.com/fulmenhq/limensafe' ;;
esac
[[ -n "${GH_TOKEN:-}" ]] || die 'strict release guard requires GH_TOKEN'
[[ "$(git cat-file -t "refs/tags/$tag" 2>/dev/null || true)" == tag ]] ||
    die 'strict release tag must be annotated'

remote_object="$(release_gh api "repos/$repo/git/ref/tags/$tag" --jq 'select(.object.type == "tag") | .object.sha' 2>/dev/null || true)"
local_object="$(git rev-parse "refs/tags/$tag")"
[[ "$remote_object" =~ ^[0-9a-f]{40}$ && "$remote_object" == "$local_object" ]] ||
    die 'remote and local annotated tag objects must match'
if [[ -n "${LIMENSAFE_EXPECTED_TAG_OBJECT+x}" ]]; then
    [[ "$LIMENSAFE_EXPECTED_TAG_OBJECT" =~ ^[0-9a-f]{40}$ &&
        "$local_object" == "$LIMENSAFE_EXPECTED_TAG_OBJECT" ]] ||
        die 'local tag object differs from the verified object'
fi

tag_commit="$(git rev-parse "refs/tags/$tag^{}")"
head_commit="$(git rev-parse HEAD)"
main_commit="$(release_gh api "repos/$repo/git/ref/heads/main" --jq '.object.sha' 2>/dev/null || true)"
[[ "$tag_commit" == "$head_commit" ]] || die 'release tag and HEAD must be identical'
[[ "$tag_commit" == "$main_commit" ]] || die 'release tag and main must be identical'

echo "[ok] strict release tag guard passed for $tag"
