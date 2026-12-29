#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'gpgconf --homedir "$scratch/gpg" --kill all > /dev/null 2>&1 || true; rm -rf "$scratch"' EXIT
export GNUPGHOME="$scratch/gpg"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --pinentry-mode loopback --passphrase '' --quick-generate-key \
    'Release Signer <release@example.invalid>' ed25519 sign 1d > /dev/null 2>&1
primary="$(gpg --batch --with-colons --fingerprint --list-keys | awk -F: '$1=="fpr" {print $10; exit}')"
gpg --batch --pinentry-mode loopback --passphrase '' --quick-add-key "$primary" ed25519 sign 1d > /dev/null 2>&1
subkey="$(gpg --batch --with-colons --with-subkey-fingerprint --list-keys "$primary" | awk -F: '$1=="sub" {read=1; next} read && $1=="fpr" {print $10; exit}')"

fixture="$scratch/repo"
git init -q -b main "$fixture"
git -C "$fixture" config user.name 'Release Signer'
git -C "$fixture" config user.email release@example.invalid
git -C "$fixture" config gpg.format openpgp
git -C "$fixture" config gpg.program gpg
mkdir -p "$fixture/docs/security" "$fixture/config/release" "$fixture/scripts"
gpg --batch --armor --export "$primary" > "$fixture/docs/security/release-signing-keys.asc"
printf 'Release Signer <release@example.invalid>\n' > "$fixture/config/release/tagger-identity.txt"
printf '%s!\n' "$subkey" > "$fixture/config/release/signing-subkey.txt"
cp "$root/scripts/verify-pinned-tag.sh" "$root/scripts/release-decernor.sh" "$fixture/scripts/"
printf 'fixture\n' > "$fixture/file"
git -C "$fixture" add .
git -C "$fixture" commit -qm fixture
git_sign() {
    (
        cd "$fixture"
        GIT_COMMITTER_NAME='Release Signer' GIT_COMMITTER_EMAIL=release@example.invalid \
            git -c gpg.format=openpgp -c gpg.program=gpg tag -fs -a \
            -u "$1" -m fixture v1.2.3
    ) > /dev/null
}
git_sign "$subkey!"
object="$(git -C "$fixture" rev-parse refs/tags/v1.2.3)"

mkdir -p "$scratch/bin"
cat > "$scratch/bin/decernor" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in
  version) if [[ "${2:-}" == -e ]]; then printf 'Version: 0.1.9\nCommit: fixture\nBuild Date: fixture\nGo Version: fixture\nGofulmen: fixture\nCrucible: fixture\n'; else printf 'decernor 0.1.9\n'; fi ;;
  *) exit 1 ;;
esac
SH
chmod 0755 "$scratch/bin/decernor"

verify() {
    (
        cd "$fixture"
        LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_DECERNOR_BIN="$scratch/bin/decernor" \
            ./scripts/verify-pinned-tag.sh
    )
}
expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}

verify > /dev/null
(
    cd "$fixture"
    LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_DECERNOR_BIN="$scratch/bin/decernor" \
        LIMENSAFE_EXPECTED_TAG_OBJECT="$object" ./scripts/verify-pinned-tag.sh > /dev/null
)
expect_fail env LIMENSAFE_RELEASE_TAG=v1.2.3 LIMENSAFE_DECERNOR_BIN="$scratch/bin/decernor" \
    LIMENSAFE_EXPECTED_TAG_OBJECT=0000000000000000000000000000000000000000 \
    bash -c "cd '$fixture' && ./scripts/verify-pinned-tag.sh"

good="$(git -C "$fixture" rev-parse HEAD)"
# Working-tree copies are not trust inputs. Altering them leaves the signed
# target and its verifier outcome unchanged.
printf 'Untrusted <untrusted@example.invalid>\n' > "$fixture/config/release/tagger-identity.txt"
verify > /dev/null
git -C "$fixture" add config/release/tagger-identity.txt
git -C "$fixture" commit -qm 'mutate tagger identity'
git_sign "$subkey!"
expect_fail verify
git -C "$fixture" reset -q --hard "$good"
git_sign "$subkey!"
printf '%040d!\n' 0 > "$fixture/config/release/signing-subkey.txt"
git -C "$fixture" add config/release/signing-subkey.txt
git -C "$fixture" commit -qm 'mutate signing subkey'
git_sign "$subkey!"
expect_fail verify
git -C "$fixture" reset -q --hard "$good"
git_sign "$subkey!"
printf 'not an OpenPGP key\n' > "$fixture/docs/security/release-signing-keys.asc"
git -C "$fixture" add docs/security/release-signing-keys.asc
git -C "$fixture" commit -qm 'mutate public pin'
git_sign "$subkey!"
expect_fail verify
git -C "$fixture" reset -q --hard "$good"
git_sign "$subkey!"
verify > /dev/null

git_sign "$primary!"
expect_fail verify
git_sign "$subkey!"
verify > /dev/null
git -C "$fixture" tag -d v1.2.3 > /dev/null
git -C "$fixture" tag v1.2.3
expect_fail verify

echo '[ok] pinned-tag committed-trust controls passed'
