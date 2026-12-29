#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
[[ "${LIMENSAFE_RELEASE_TAG:-}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { echo 'error: canonical LIMENSAFE_RELEASE_TAG required' >&2; exit 1; }
[[ "${LIMENSAFE_EXPECTED_TAG_OBJECT:-}" =~ ^[0-9a-f]{40}$ && "${LIMENSAFE_EXPECTED_COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || { echo 'error: expected tag object and commit are required' >&2; exit 1; }
export GIT_NO_REPLACE_OBJECTS=1
[[ "$(git cat-file -t "refs/tags/$LIMENSAFE_RELEASE_TAG")" == tag ]] || { echo 'error: annotated tag required' >&2; exit 1; }
object="$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG")"
commit="$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG^{}")"
[[ "$object" == "$LIMENSAFE_EXPECTED_TAG_OBJECT" && "$commit" == "$LIMENSAFE_EXPECTED_COMMIT" ]] || { echo 'error: tag selector differs from approved tag object or commit' >&2; exit 1; }
echo '[ok] post-tag selector matches the approved tag object and commit'
