#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
[[ "${CI:-}" != true ]] || { echo 'error: public pin export is disabled in CI' >&2; exit 1; }
[[ "${LIMENSAFE_GPG_HOMEDIR:-}" == /* && -d "$LIMENSAFE_GPG_HOMEDIR" && ! -L "$LIMENSAFE_GPG_HOMEDIR" ]] || { echo 'error: isolated LIMENSAFE_GPG_HOMEDIR required' >&2; exit 1; }
[[ "${LIMENSAFE_GPG_PRIMARY_FINGERPRINT:-}" =~ ^[0-9A-F]{40}$ ]] || { echo 'error: full primary fingerprint required' >&2; exit 1; }
target="$root/docs/security/release-signing-keys.asc"
[[ ! -e "$target" && ! -L "$target" ]] || { echo 'error: committed OpenPGP pin already exists' >&2; exit 1; }
[[ ! -L "$root/docs" && ! -L "$root/docs/security" ]] || { echo 'error: linked public pin directory' >&2; exit 1; }
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
gpg --homedir "$LIMENSAFE_GPG_HOMEDIR" --batch --armor --export "$LIMENSAFE_GPG_PRIMARY_FINGERPRINT" > "$scratch/public.asc"
[[ -s "$scratch/public.asc" ]] || { echo 'error: public key export failed' >&2; exit 1; }
(set -C; cat "$scratch/public.asc" > "$target")
echo '[ok] exported public OpenPGP pin for review'
