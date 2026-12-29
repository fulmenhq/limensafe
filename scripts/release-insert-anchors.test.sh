#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Exercise idempotent anchor installation with disposable public material only.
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
repo="$scratch/repo"
mkdir -p "$repo/scripts" "$repo/docs/security" "$repo/config/release" "$repo/keys" "$scratch/gnupg"
chmod 0700 "$scratch/gnupg"
cp "$root/scripts/release-export-pin.sh" "$root/scripts/release-decernor.sh" "$root/scripts/release-openpgp.py" \
    "$root/scripts/release-validate-pin.sh" "$root/scripts/release-insert-anchors.sh" \
    "$root/scripts/validate-release-anchors.sh" "$repo/scripts/"
gpg --homedir "$scratch/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-gen-key 'Synthetic Release <synthetic@example.invalid>' ed25519 cert never > /dev/null 2>&1
primary="$(gpg --homedir "$scratch/gnupg" --batch --with-colons --list-keys | awk -F: '$1=="fpr" {print $10; exit}')"
gpg --homedir "$scratch/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-add-key "$primary" ed25519 sign never
subkey="$(gpg --homedir "$scratch/gnupg" --batch --with-colons --list-keys | awk -F: '$1=="fpr" {seen++; if (seen==2) {print $10; exit}}')"
export_pin() {
    CI=false LIMENSAFE_GPG_HOMEDIR="$scratch/gnupg" LIMENSAFE_GPG_PRIMARY_FINGERPRINT="$primary" \
        "$repo/scripts/release-export-pin.sh"
}
export_pin
if export_pin > "$scratch/log" 2>&1; then exit 1; fi
grep -q 'already exists' "$scratch/log"
python3 - "$scratch/minisign.pub" <<'PY'
import base64
import pathlib
import sys
pathlib.Path(sys.argv[1]).write_text('untrusted comment: disposable fixture\n' + base64.b64encode(b'Ed' + b'fixture1' + bytes(range(32))).decode() + '\n')
PY
run() {
    (cd "$repo" && LIMENSAFE_DECERNOR_BIN="$checker" \
        LIMENSAFE_GPG_PRIMARY_FINGERPRINT="$primary" LIMENSAFE_PGP_KEY_ID="$subkey!" \
        LIMENSAFE_MINISIGN_PUB="$scratch/minisign.pub" \
        LIMENSAFE_TAGGER_NAME="${fixture_name-Synthetic Release}" LIMENSAFE_TAGGER_EMAIL='synthetic@example.invalid' \
        ./scripts/release-insert-anchors.sh)
}
state() {
    (cd "$repo" && shasum \
        docs/security/release-signing-keys.asc docs/security/limensafe-minisign.pub \
        keys/expected-fingerprints.txt keys/expected-fingerprints.ndjson \
        keys/authorized-signer.txt config/release/tagger-identity.txt config/release/signing-subkey.txt)
}
run > /dev/null
before="$(state)"
mv "$repo/keys/expected-fingerprints.txt" "$scratch/saved"
if run > "$scratch/log" 2>&1; then exit 1; fi
grep -q 'partial anchor pair' "$scratch/log"
[[ ! -e "$repo/keys/expected-fingerprints.txt" ]]
mv "$scratch/saved" "$repo/keys/expected-fingerprints.txt"
if fixture_name='' run > "$scratch/log" 2>&1; then exit 1; fi
grep -q 'valid tagger' "$scratch/log"
[[ "$(state)" == "$before" ]]
python3 - "$repo/keys/expected-fingerprints.ndjson" <<'PY'
import json
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
path.write_text(''.join(json.dumps(dict(reversed(list(json.loads(line).items()))), separators=(',', ':')) + '\n' for line in path.read_text().splitlines()))
PY
run > /dev/null
[[ "$before" != "$(state)" ]] # Reordered NDJSON stays intentionally untouched.
before_reordered="$(state)"
python3 - "$scratch/minisign.pub" <<'PY'
import base64
import pathlib
import sys
pathlib.Path(sys.argv[1]).write_text('untrusted comment: different fixture\n' + base64.b64encode(b'Ed' + b'fixture2' + bytes(range(32))).decode() + '\n')
PY
if run > /dev/null 2>&1; then
    echo 'error: accepted mismatched existing historical anchors' >&2
    exit 1
fi
[[ "$before_reordered" == "$(state)" ]]
echo '[ok] anchor insertion accepts reordered matching records and refuses mismatches without overwrite'
