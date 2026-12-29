#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
# Artifact signing requires both keys, an isolated GNUPGHOME, and the exact
# signing-subkey selector (<fpr>!). Throwaway key in a temporary GNUPGHOME;
# nothing is written inside the repository.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=scripts/testdata/sha-helpers.sh
source "$root/scripts/testdata/sha-helpers.sh"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() {
    local home
    for home in "$scratch"/*/; do
        gpgconf --homedir "$home" --kill all > /dev/null 2>&1 || true
    done
    rm -rf "$scratch"
}
trap cleanup EXIT
home="$scratch/gpg"
mkdir -m 700 "$home"
mode755="$scratch/gpg-0755"
mkdir -m 755 "$mode755"
ln -s "$home" "$scratch/gpg-symlink"
gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' \
    --quick-generate-key 'Synthetic signing <signing@example.invalid>' ed25519 cert 1d > /dev/null 2>&1
primary="$(gpg --homedir "$home" --batch --with-colons --fingerprint --list-keys | awk -F: '$1=="fpr" {print $10;exit}')"
# Two signing subkeys: the selector must pick the named one, not the newest.
gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' --quick-add-key "$primary" ed25519 sign 1d > /dev/null 2>&1
gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' --quick-add-key "$primary" ed25519 sign 1d > /dev/null 2>&1
subkey="$(gpg --homedir "$home" --batch --with-colons --with-subkey-fingerprint --list-keys | awk -F: '$1=="sub" {s=1;next} s && $1=="fpr" {print $10;exit}')"
repo="$scratch/repo"
mkdir -p "$repo/scripts" "$repo/config/release"
cp "$root/scripts/sign-release-manifests.sh" "$root/scripts/release-assets.py" "$repo/scripts/"
cp "$root/config/release/release-assets.json" "$repo/config/release/"
chmod +x "$repo/scripts/sign-release-manifests.sh"
git init -q -b main "$repo"
git -C "$repo" config user.name Fixture
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" add scripts config
git -C "$repo" commit -qm fixture
git -C "$repo" tag -am 'Fixture release' v1.2.3
dist="$scratch/dist"
mkdir -p "$dist"
for package in limensafe-linux-amd64 limensafe-linux-arm64 limensafe-darwin-arm64 \
    limensafe-windows-amd64.exe limensafe-windows-arm64.exe; do
    printf '%s\n' "$package" > "$dist/$package"
done
(cd "$dist" && sha_sum 256 limensafe-* > SHA256SUMS && sha_sum 512 limensafe-* > SHA512SUMS)

minisign -G -W -p "$scratch/minisign.pub" -s "$scratch/minisign.key" > /dev/null

run() {
    env -u LIMENSAFE_MINISIGN_PUB CI="${FIXTURE_CI:-}" \
        LIMENSAFE_MINISIGN_KEY="${FIXTURE_MINISIGN_KEY-$scratch/minisign.key}" \
        LIMENSAFE_PGP_KEY_ID="${FIXTURE_PGP_KEY_ID-$subkey!}" \
        LIMENSAFE_GPG_HOMEDIR="${FIXTURE_GPG_HOMEDIR-$home}" "$@"
}
refused() {
    if run "$repo/scripts/sign-release-manifests.sh" v1.2.3 "$dist" > /dev/null 2>&1; then
        echo "error: signing must be refused $1" >&2
        exit 1
    fi
}
printf 'untouched\n' > "$scratch/victim"
for signature in SHA256SUMS.minisig SHA512SUMS.minisig SHA256SUMS.asc SHA512SUMS.asc; do
    ln -s "$scratch/victim" "$dist/$signature"
    refused "with linked $signature"
    [[ "$(cat "$scratch/victim")" == untouched ]]
    rm "$dist/$signature"
done
FIXTURE_CI=true refused 'in CI'
FIXTURE_MINISIGN_KEY='' refused 'without a minisign key'
FIXTURE_PGP_KEY_ID='' refused 'without a PGP key'
FIXTURE_PGP_KEY_ID="$subkey" refused 'without the exact subkey ! selector'
FIXTURE_GPG_HOMEDIR="$HOME/.gnupg" refused 'with default ~/.gnupg homedir'
FIXTURE_GPG_HOMEDIR="$repo/scripts" refused 'with in-repo homedir'
FIXTURE_GPG_HOMEDIR="$mode755" refused 'with mode 0755 homedir'
FIXTURE_GPG_HOMEDIR="$scratch/gpg-symlink" refused 'with symlink homedir'
[[ ! -e "$dist/SHA256SUMS.minisig" && ! -e "$dist/SHA256SUMS.asc" ]] || {
    echo 'error: a refused run must not leave a signature behind' >&2
    exit 1
}
GNUPGHOME="$home" run "$repo/scripts/sign-release-manifests.sh" v1.2.3 "$dist" > /dev/null
for manifest in SHA256SUMS SHA512SUMS; do
    minisign -V -q -p "$scratch/minisign.pub" -m "$dist/$manifest" || {
        echo "error: $manifest minisign signature does not verify" >&2
        exit 1
    }
done
for manifest in SHA256SUMS SHA512SUMS; do
    signer="$(gpg --homedir "$home" --batch --status-fd 1 --verify "$dist/$manifest.asc" "$dist/$manifest" 2> /dev/null |
        awk '$2=="VALIDSIG" {print $3, $NF}')"
    [[ "$signer" == "$subkey $primary" ]] || {
        echo "error: $manifest was not signed by the selected subkey of the pinned primary" >&2
        exit 1
    }
done
echo '[ok] artifact signing requires both keys and accepts the exact subkey selector'
