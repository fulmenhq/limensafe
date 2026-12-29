#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Verify an annotated tag against public trust material committed in its target.

set -euo pipefail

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

prefix=refs/tags/
published=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --staged-prefix)
            [[ "${2:-}" =~ ^refs/limensafe-verify/[0-9]+\.[0-9]+/tags/$ ]] || die 'invalid staging namespace'
            prefix="$2"
            shift ;;
        --published) published=1 ;;
        *) die 'usage: verify-pinned-tag.sh [--published]' ;;
    esac
    shift
done

tag="${LIMENSAFE_RELEASE_TAG:-}"
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'canonical LIMENSAFE_RELEASE_TAG required'
object="$(git rev-parse "$prefix$tag" 2>/dev/null)" || die 'tag absent'
[[ "$(git cat-file -t "$object")" == tag ]] || die 'annotated tag required'
target="$(git rev-parse "${object}^{}")"
[[ "$published" == 1 || "$target" == "$(git rev-parse HEAD)" ]] || die 'tag target must be HEAD'
[[ "$(git cat-file -t "$target")" == commit ]] || die 'tag must target a commit'
tagger="$(git cat-file tag "$object" | awk -v target="$target" -v tag="$tag" '
    NR==1 { direct = $0 == "object " target }
    NR==2 { direct = direct && $0 == "type commit" }
    NR==3 { direct = direct && $0 == "tag " tag }
    NR==4 && /^tagger .* [0-9]+ [+-][0-9][0-9][0-9][0-9]$/ {
        identity = $0
        sub(/^tagger /, "", identity)
        sub(/ [0-9]+ [+-][0-9][0-9][0-9][0-9]$/, "", identity)
    }
    NR==5 && direct && $0 == "" { print identity }
')"
[[ -n "$tagger" ]] || die 'annotated tag must directly name its release commit and tagger'
if [[ -n "${LIMENSAFE_EXPECTED_TAG_OBJECT+x}" ]]; then
    [[ "$LIMENSAFE_EXPECTED_TAG_OBJECT" =~ ^[0-9a-f]{40}$ &&
        "$object" == "$LIMENSAFE_EXPECTED_TAG_OBJECT" ]] ||
        die 'tag object differs from the verified object'
fi

keyring="$(mktemp -d)"
trap 'gpgconf --homedir "$keyring/home" --kill all > /dev/null 2>&1 || true; rm -rf "$keyring"' EXIT
chmod 700 "$keyring"

committed() {
    local path="$1" output="$2" mode
    mode="$(git ls-tree "$target" -- "$path" | awk '{print $1}')"
    [[ "$mode" == 100644 || "$mode" == 100755 ]] ||
        die "committed $path required in the tagged commit"
    git cat-file blob "$target:$path" > "$output"
    [[ -s "$output" ]] || die "committed $path is empty"
}

pin="$keyring/release-signing-keys.asc"
tagger_file="$keyring/tagger-identity.txt"
subkey_file="$keyring/signing-subkey.txt"
committed docs/security/release-signing-keys.asc "$pin"
committed config/release/tagger-identity.txt "$tagger_file"
committed config/release/signing-subkey.txt "$subkey_file"

expected_tagger="$(cat "$tagger_file")"
tagger_pattern='^[^<>[:cntrl:]]+ <[^<>[:space:]@]+@[^<>[:space:]@]+>$'
[[ "$(awk 'END {print NR}' "$tagger_file")" == 1 && "$expected_tagger" =~ $tagger_pattern ]] ||
    die 'committed tagger identity is malformed'
expected_subkey="$(cat "$subkey_file")"
[[ "$(awk 'END {print NR}' "$subkey_file")" == 1 && "$expected_subkey" =~ ^[0-9A-F]{40}!$ ]] ||
    die 'committed signing subkey is malformed'

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# The companion resolver rejects PATH lookup and validates the explicitly
# supplied checker identity before any ceremony verification proceeds.
# shellcheck source=scripts/release-decernor.sh
source "$script_dir/release-decernor.sh"
resolve_release_decernor ceremony || die 'trusted Decernor identity/version check failed'

[[ "$tagger" == "$expected_tagger" ]] || die 'tagger does not match committed identity'

mkdir -m 700 "$keyring/home"
export GNUPGHOME="$keyring/home"
gpg --no-options --batch --quiet --import "$pin" || die 'pin import failed'
list="$(gpg --no-options --batch --with-colons --with-subkey-fingerprint --list-keys)"
[[ "$(awk -F: '$1=="pub" {count++} END {print count+0}' <<< "$list")" == 1 ]] ||
    die 'committed pin must contain exactly one primary key'
primary="$(awk -F: '$1=="fpr" {print $10; exit}' <<< "$list")"
signing_subkey="$(awk -F: '
    $1=="sub" { signing = $12 ~ /s/ }
    $1=="fpr" && signing { print $10; signing = 0 }
' <<< "$list")"
[[ "$primary" =~ ^[0-9A-F]{40}$ && "$signing_subkey!" == "$expected_subkey" &&
    "$signing_subkey" != "$primary" ]] || die 'pin must contain exactly the authorized signing subkey'

if [[ "$published" == 1 ]]; then
    python3 -I -B "$script_dir/release-openpgp.py" verify "$object" "$pin" "$primary" "$signing_subkey"
    echo '[ok] published tag verified at signature time'
    exit 0
fi

git \
    -c gpg.format=openpgp -c gpg.program=gpg -c gpg.openpgp.program=gpg \
    verify-tag --raw "$object" > "$keyring/status" 2>&1 || {
        awk '$1=="[GNUPG:]" {print "signature status:", $2}' "$keyring/status" >&2
        die 'tag signature is invalid under the committed pin'
    }

awk -v permitted="$signing_subkey" -v primary="$primary" '
    $1=="[GNUPG:]" && $2=="VALIDSIG" { valid++; subkey=$3; signer_primary=$NF }
    $1=="[GNUPG:]" && $2=="GOODSIG" { good++ }
    $1=="[GNUPG:]" && $2 ~ /^(EXPKEYSIG|EXPSIG|REVKEYSIG|KEYREVOKED|BADSIG|ERRSIG)$/ { bad++ }
    END { exit bad || good != 1 || valid != 1 || subkey != permitted || signer_primary != primary }
' "$keyring/status" || die 'signature signer, expiry, or revocation check failed'

echo '[ok] signed tag verified against its committed OpenPGP pin'
