#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
checker="${LIMENSAFE_DECERNOR_BIN:-}"
[[ "$checker" == /* && -x "$checker" && ! -L "$checker" ]] || {
    echo 'error: LIMENSAFE_DECERNOR_BIN must name an installed Decernor for this test' >&2
    exit 1
}

scratch="$(mktemp -d /tmp/limensafe-committed-anchors-test.XXXXXX)"
cleanup() {
    gpgconf --homedir "$scratch/gnupg" --kill all > /dev/null 2>&1 || true
    rm -rf "$scratch"
}
trap cleanup EXIT

repo="$scratch/repo"
mkdir -p "$repo/scripts" "$repo/docs/security" "$repo/keys" "$scratch/gnupg"
chmod 0700 "$scratch/gnupg"
cp "$root/scripts/release-decernor.sh" "$root/scripts/release-verify-committed-anchors.sh" "$repo/scripts/"

gpg --homedir "$scratch/gnupg" --batch --pinentry-mode loopback --passphrase '' \
    --quick-gen-key 'Synthetic Release <synthetic@example.invalid>' ed25519 sign 1d > /dev/null 2>&1
gpg --homedir "$scratch/gnupg" --batch --armor --export > "$repo/docs/security/release-signing-keys.asc"
python3 - "$repo/docs/security/limensafe-minisign.pub" <<'PY'
import base64
import pathlib
import sys

blob = b'Ed' + b'fixture1' + bytes(range(32))
pathlib.Path(sys.argv[1]).write_text(
    'untrusted comment: synthetic key\n' + base64.b64encode(blob).decode() + '\n'
)
PY

"$checker" fingerprint "$repo/docs/security/release-signing-keys.asc" \
    --class public --kind gpg --format ndjson --path-mode none --gpg-role primary > "$scratch/gpg.ndjson"
"$checker" fingerprint "$repo/docs/security/limensafe-minisign.pub" \
    --class public --kind minisign --format ndjson --path-mode none > "$scratch/minisign.ndjson"
python3 - "$scratch/gpg.ndjson" "$scratch/minisign.ndjson" "$repo/keys" <<'PY'
import json
import pathlib
import sys

gpg = [json.loads(line) for line in pathlib.Path(sys.argv[1]).read_text().splitlines() if line]
minisign = [
    json.loads(line)
    for line in pathlib.Path(sys.argv[2]).read_text().splitlines()
    if line and json.loads(line).get('fingerprint_scheme') == 'minisign-public-blob-sha256-v1'
]
if len(gpg) != 1 or len(minisign) != 1:
    raise SystemExit('fixture fingerprint extraction did not produce one record per pin')
keys = pathlib.Path(sys.argv[3])
keys.joinpath('expected-fingerprints.ndjson').write_text(
    ''.join(json.dumps(record, separators=(',', ':')) + '\n' for record in (gpg[0], minisign[0]))
)
keys.joinpath('expected-fingerprints.txt').write_text(
    f"gpg {gpg[0]['fingerprint']}\nminisign {minisign[0]['fingerprint']}\n"
)
PY

git -C "$repo" init --quiet --initial-branch=main
git -C "$repo" config user.name Fixture
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" add .
git -C "$repo" commit --quiet -m fixture
git -C "$repo" tag -a v1.2.3 -m fixture

run() {
    (cd "$repo" && LIMENSAFE_DECERNOR_BIN="$checker" "$repo/scripts/release-verify-committed-anchors.sh" "$@")
}
expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}

run --commit HEAD > /dev/null
LIMENSAFE_RELEASE_TAG=v1.2.3 run > /dev/null
printf 'working tree replacement\n' > "$repo/docs/security/limensafe-minisign.pub"
run --commit HEAD > /dev/null
git -C "$repo" checkout -- docs/security/limensafe-minisign.pub

expect_fail env -u LIMENSAFE_RELEASE_TAG LIMENSAFE_DECERNOR_BIN="$checker" "$repo/scripts/release-verify-committed-anchors.sh"
printf 'gpg %040d\nminisign %064d\n' 0 0 > "$repo/keys/expected-fingerprints.txt"
git -C "$repo" add keys/expected-fingerprints.txt
git -C "$repo" commit --quiet -m broken-anchor
expect_fail run --commit HEAD

echo '[ok] committed-anchor verification ignores the checkout and rejects mismatched committed anchors'
