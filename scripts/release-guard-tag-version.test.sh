#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
fixture="$scratch/repo"
remote="$scratch/remote.git"
mkdir -p "$fixture" "$scratch/bin"
git init -q -b main "$fixture"
git init -q --bare -b main "$remote"
printf '1.2.3\n' > "$fixture/VERSION"
cp "$root/scripts/release-guard-tag-version.sh" "$fixture/guard.sh"
git -C "$fixture" config user.name Fixture
git -C "$fixture" config user.email fixture@example.invalid
cp "$root/scripts/release-gh.sh" "$fixture/"
git -C "$fixture" add VERSION guard.sh release-gh.sh
git -C "$fixture" commit -qm fixture
git -C "$fixture" tag -am fixture v1.2.3
git -C "$fixture" remote add origin https://github.com/fulmenhq/limensafe.git
git -C "$fixture" config "url.$remote.insteadOf" https://github.com/fulmenhq/limensafe.git
git -C "$fixture" push -q origin main refs/tags/v1.2.3

cat > "$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
args=("$@")
path="${args[1]:-}"
json=''
case "$path" in
  repos/fulmenhq/limensafe/git/ref/tags/*)
    tag="${path##*/}"
    object="$(git --git-dir "$FIXTURE_REMOTE" rev-parse "refs/tags/$tag")"
    type="$(git --git-dir "$FIXTURE_REMOTE" cat-file -t "$object")"
    json="{\"object\":{\"type\":\"$type\",\"sha\":\"$object\"}}"
    ;;
  repos/fulmenhq/limensafe/git/ref/heads/main)
    object="$(git --git-dir "$FIXTURE_REMOTE" rev-parse refs/heads/main)"
    json="{\"object\":{\"sha\":\"$object\"}}"
    ;;
  *) exit 1 ;;
esac
if [[ " $* " == *' --jq '* ]]; then
  if [[ "$path" == */tags/* ]]; then jq -r '.object | select(.type == "tag") | .sha' <<<"$json"; else jq -r '.object.sha' <<<"$json"; fi
else
  printf '%s\n' "$json"
fi
SH
chmod 0755 "$scratch/bin/gh"

expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}
guard() {
    (
        cd "$fixture"
        env -u RELEASE_TAG -u LIMENSAFE_RELEASE_TAG -u LIMENSAFE_REQUIRE_TAG \
            PATH="$scratch/bin:$PATH" FIXTURE_REMOTE="$remote" GH_TOKEN=fixture-token "$@"
    )
}

expect_fail guard ./guard.sh
guard LIMENSAFE_RELEASE_TAG=v1.2.3 ./guard.sh > /dev/null
expect_fail guard RELEASE_TAG=v1.2.3 LIMENSAFE_RELEASE_TAG=v1.2.3 ./guard.sh
expect_fail guard LIMENSAFE_RELEASE_TAG=v1.2.4 ./guard.sh
expect_fail guard LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_REQUIRE_TAG=1 ./guard.sh

git -C "$fixture" checkout -q --detach v1.2.3
guard LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_REQUIRE_TAG=1 ./guard.sh > /dev/null
object="$(git -C "$fixture" rev-parse refs/tags/v1.2.3)"
expect_fail guard LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_REQUIRE_TAG=1 \
    LIMENSAFE_EXPECTED_TAG_OBJECT=0000000000000000000000000000000000000000 ./guard.sh
guard LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_REQUIRE_TAG=1 \
    LIMENSAFE_EXPECTED_TAG_OBJECT="$object" ./guard.sh > /dev/null

git -C "$fixture" checkout -q main
printf 'next\n' > "$fixture/next"
git -C "$fixture" add next
git -C "$fixture" commit -qm next
git -C "$fixture" push -q origin main
git -C "$fixture" checkout -q --detach v1.2.3
expect_fail guard LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_REQUIRE_TAG=1 ./guard.sh

echo '[ok] release tag guard controls passed'
