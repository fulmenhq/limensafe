#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
remote="$scratch/remote.git"
source="$scratch/source"
checkout="$scratch/checkout"
git init -q --bare -b main "$remote"
git init -q -b main "$source"
git -C "$source" config user.name Fixture
git -C "$source" config user.email fixture@example.invalid
printf 'fixture\n' > "$source/file"
git -C "$source" add file
git -C "$source" commit -qm fixture
git -C "$source" tag -am fixture v1.2.3
commit="$(git -C "$source" rev-parse HEAD)"
object="$(git -C "$source" rev-parse refs/tags/v1.2.3)"
git -C "$source" remote add origin "$remote"
git -C "$source" push -q origin main refs/tags/v1.2.3
git clone -q "$remote" "$checkout"
git -C "$checkout" checkout -q --detach "$commit"
git -C "$checkout" fetch -q --no-tags origin "+$commit:refs/tags/v1.2.3"

mkdir -p "$scratch/bin"
cat > "$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
path="${2:-}"
tag="${path##*/}"
object="$(git --git-dir "$FIXTURE_REMOTE" rev-parse "refs/tags/$tag")"
type="$(git --git-dir "$FIXTURE_REMOTE" cat-file -t "$object")"
printf '{"object":{"type":"%s","sha":"%s"}}\n' "$type" "$object"
SH
chmod 0755 "$scratch/bin/gh"

expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}
(
    cd "$checkout"
    git remote set-url origin https://github.com/fulmenhq/limensafe.git
    git config url."$remote".insteadOf https://github.com/fulmenhq/limensafe.git
    PATH="$scratch/bin:$PATH" FIXTURE_REMOTE="$remote" GH_TOKEN=fixture-token \
        LIMENSAFE_RELEASE_TAG=v1.2.3 "$root/scripts/release-restore-tag-ref.sh" > /dev/null
    [[ "$(git rev-parse refs/tags/v1.2.3)" == "$object" ]]
    [[ "$(git cat-file -t refs/tags/v1.2.3)" == tag ]]
    expect_fail env PATH="$scratch/bin:$PATH" FIXTURE_REMOTE="$remote" GH_TOKEN=fixture-token \
        LIMENSAFE_RELEASE_TAG=v1.2.3 \
        LIMENSAFE_EXPECTED_TAG_OBJECT=0000000000000000000000000000000000000000 \
        "$root/scripts/release-restore-tag-ref.sh"
)

git -C "$remote" update-ref refs/tags/v1.2.3 "$commit"
(
    cd "$checkout"
    expect_fail env PATH="$scratch/bin:$PATH" FIXTURE_REMOTE="$remote" GH_TOKEN=fixture-token \
        LIMENSAFE_RELEASE_TAG=v1.2.3 "$root/scripts/release-restore-tag-ref.sh"
)

echo '[ok] tag reference restoration controls passed'
