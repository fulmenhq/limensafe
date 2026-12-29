#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Exercise local creation and fixture-only push with a throwaway signing key.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
checker="${LIMENSAFE_DECERNOR_BIN:-}"
[[ "$checker" == /* && -x "$checker" && ! -L "$checker" ]] || {
    echo 'error: LIMENSAFE_DECERNOR_BIN must name an installed Decernor for this test' >&2
    exit 1
}
scratch="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() {
    gpgconf --homedir "$scratch/gnupg" --kill all > /dev/null 2>&1 || true
    rm -rf "$scratch"
}
trap cleanup EXIT
bare="$scratch/origin.git"
repo="$scratch/repo"
message_dir="$scratch/messages/v1.2.3"
mkdir -p "$scratch/gnupg" "$message_dir"
chmod 0700 "$scratch/gnupg"
git init --bare --initial-branch=main "$bare" > /dev/null
git clone --quiet "$bare" "$repo"
mkdir -p "$repo/scripts" "$repo/docs/security" "$repo/config/release" "$repo/keys"
cp "$root/scripts/release-tag-operator.sh" "$root/scripts/release-post-tag-selector.sh" "$repo/scripts/"
cp "$root/scripts/release-decernor.sh" "$root/scripts/release-prepare-tag-message.py" \
    "$root/scripts/release-tag-common.sh" "$root/scripts/release-tag-body.sh" \
    "$root/scripts/release-tag.sh" "$root/scripts/release-push-tag.sh" \
    "$root/scripts/release-verify-tag.sh" "$root/scripts/verify-pinned-tag.sh" "$repo/scripts/"
cat > "$repo/scripts/release-verify-remote-tag.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
git ls-remote --tags origin "refs/tags/$LIMENSAFE_RELEASE_TAG" | grep -q "refs/tags/$LIMENSAFE_RELEASE_TAG$"
SH
chmod +x "$repo/scripts/"*.sh
gpg --homedir "$scratch/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-gen-key 'Fixture Signer <fixture@example.invalid>' ed25519 cert never > /dev/null 2>&1
primary="$(gpg --homedir "$scratch/gnupg" --batch --with-colons --list-keys | awk -F: '$1=="fpr" {print $10; exit}')"
gpg --homedir "$scratch/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-add-key "$primary" ed25519 sign never
subkey="$(gpg --homedir "$scratch/gnupg" --batch --with-colons --list-keys | awk -F: '$1=="fpr" {seen++; if (seen==2) {print $10; exit}}')"
printf '1.2.3\n' > "$repo/VERSION"
printf 'Fixture Signer <fixture@example.invalid>\n' > "$repo/config/release/tagger-identity.txt"
printf '%s!\n' "$subkey" > "$repo/config/release/signing-subkey.txt"
gpg --homedir "$scratch/gnupg" --batch --armor --export "$primary" > "$repo/docs/security/release-signing-keys.asc"
git -C "$repo" config user.name Fixture
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" add .
git -C "$repo" commit --quiet -m fixture
# The remote remains syntactically canonical HTTPS. A repository-local URL
# rewrite maps it to the disposable bare repository for this test only.
git -C "$repo" remote set-url origin https://github.com/fulmenhq/limensafe.git
git -C "$repo" config "url.$bare.insteadOf" https://github.com/fulmenhq/limensafe.git
git -C "$repo" push --quiet origin main
prepare() {
    (cd "$repo" && LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_TAG_MESSAGE_DIR="$1" ./scripts/release-tag-operator.sh prepare-message)
}
if prepare "$repo/v1.2.3" >/dev/null 2>&1; then exit 1; fi
prepare "$message_dir" | grep 'incomplete' >/dev/null
if python3 -I -B "$repo/scripts/release-prepare-tag-message.py" --validate-message "$message_dir/v1.2.3.txt" >/dev/null 2>&1; then exit 1; fi
printf 'Release 1.2.3\n\nFixture release.\n\nRole: devlead\nCo-authored-by: GPT-5 <noreply@3leaps.net>\nCommitter-of-Record: @3leapsdave\n' > "$message_dir/v1.2.3.txt"
prepare "$message_dir" | grep 'preserved.*complete)' >/dev/null
run() {
    (cd "$repo" && LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_TAGGER_NAME='Fixture Signer' \
        LIMENSAFE_TAGGER_EMAIL=fixture@example.invalid LIMENSAFE_PGP_KEY_ID="$subkey!" \
        LIMENSAFE_GPG_HOMEDIR="$scratch/gnupg" LIMENSAFE_TAG_MESSAGE_DIR="$message_dir" \
        LIMENSAFE_DECERNOR_BIN="$checker" "$@")
}
if run env LIMENSAFE_TAGGER_NAME=Other ./scripts/release-tag.sh > /dev/null 2>&1; then
    echo 'error: local tag creation accepted a mismatched tagger identity' >&2
    exit 1
fi
[[ -z "$(git -C "$repo" tag --list v1.2.3)" ]]
run ./scripts/release-tag.sh > /dev/null
[[ "$(git -C "$repo" cat-file -t refs/tags/v1.2.3)" == tag ]]
object="$(git -C "$repo" rev-parse refs/tags/v1.2.3)"
commit="$(git -C "$repo" rev-parse HEAD)"
selector() {
    run env LIMENSAFE_EXPECTED_TAG_OBJECT="$1" LIMENSAFE_EXPECTED_COMMIT="$2" ./scripts/release-post-tag-selector.sh
}
selector "$object" "$commit"
if selector "$commit" "$commit" >/dev/null 2>&1 || selector "$object" "$object" >/dev/null 2>&1; then exit 1; fi
run ./scripts/release-push-tag.sh > /dev/null
git --git-dir="$bare" show-ref --verify --quiet refs/tags/v1.2.3
if run ./scripts/release-push-tag.sh > /dev/null 2>&1; then
    echo 'error: push accepted an existing remote tag' >&2
    exit 1
fi
echo '[ok] local signed tag and fixture-only push guards passed'
