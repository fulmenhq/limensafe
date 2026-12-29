#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-decernor.sh"
[[ "${LIMENSAFE_MINISIGN_PUB:-}" == /* && -f "$LIMENSAFE_MINISIGN_PUB" && ! -L "$LIMENSAFE_MINISIGN_PUB" ]] || { echo 'error: LIMENSAFE_MINISIGN_PUB must name an absolute regular public key file' >&2; exit 1; }
[[ "${LIMENSAFE_GPG_PRIMARY_FINGERPRINT:-}" =~ ^[0-9A-F]{40}$ && "${LIMENSAFE_PGP_KEY_ID:-}" =~ ^[0-9A-F]{40}!$ ]] || { echo 'error: full primary fingerprint and forced signing-subkey selector required' >&2; exit 1; }
resolve_release_decernor ceremony
pin="$root/docs/security/release-signing-keys.asc"
[[ -f "$pin" && ! -L "$pin" && -s "$pin" ]] || { echo 'error: committed OpenPGP public pin missing' >&2; exit 1; }
private_scan_must_be_empty() {
    local input="$1" kind="$2" rc
    set +e
    "$RELEASE_DECERNOR_BIN" fingerprint "$input" --kind "$kind" --class private --fail-on-empty --path-mode none > /dev/null 2>&1
    rc=$?
    set -e
    # decernor returns 3 exactly when the requested class has no records.
    [[ "$rc" -eq 3 ]] || { echo "error: private material or invalid $kind input" >&2; exit 1; }
}
private_scan_must_be_empty "$pin" gpg
private_scan_must_be_empty "$LIMENSAFE_MINISIGN_PUB" minisign
python3 -I -B "$root/scripts/release-openpgp.py" validate "$pin" \
    "$LIMENSAFE_GPG_PRIMARY_FINGERPRINT" "${LIMENSAFE_PGP_KEY_ID%!}"
echo '[ok] public pin inputs validated for one-time anchor derivation'
