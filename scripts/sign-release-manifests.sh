#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.

set -euo pipefail

# This ceremony deliberately has no dependency on tag-operator helpers: it
# must be safe when invoked directly after the tag was independently verified.
tag_bind_operator_gnupg_home() {
    local raw_home="${LIMENSAFE_GPG_HOMEDIR:-}" resolved default_home mode root
    [[ "$raw_home" == /* && -d "$raw_home" && ! -L "$raw_home" ]] || {
        echo 'error: isolated absolute LIMENSAFE_GPG_HOMEDIR required' >&2
        return 1
    }
    resolved="$(cd "$raw_home" && pwd -P)"
    default_home="$(cd "${HOME:-}/.gnupg" 2>/dev/null && pwd -P || true)"
    root="$(cd "$(dirname "$0")/.." && pwd -P)"
    [[ -z "$default_home" || "$resolved" != "$default_home" ]] || {
        echo 'error: default ~/.gnupg is not permitted for release signing' >&2
        return 1
    }
    [[ "$resolved" != "$root" && "$resolved" != "$root/"* ]] || {
        echo 'error: release signing keyring must be outside the repository' >&2
        return 1
    }
    case "$(uname -s)" in
        Darwin|FreeBSD) mode="$(stat -f '%OLp' "$resolved")" ;;
        *) mode="$(stat -c '%a' "$resolved")" ;;
    esac
    [[ "$mode" == 700 ]] || {
        echo 'error: release signing keyring must be mode 0700' >&2
        return 1
    }
    LIMENSAFE_GPG_HOMEDIR="$resolved"
}

# Dual-format release signing: minisign and PGP, both required.
# Signs checksum manifests only (SHA256SUMS, SHA512SUMS).
#
# Usage: sign-release-manifests.sh <tag> [dir]
#
# Env:
#   LIMENSAFE_MINISIGN_KEY - path to minisign secret key (required)
#   LIMENSAFE_PGP_KEY_ID   - exact signing-subkey selector <40-hex>! (required)
#   LIMENSAFE_GPG_HOMEDIR  - isolated gpg homedir for signing (required)
#   CI                   - if "true", signing is refused (safety guard)

TAG=${1:?'usage: sign-release-manifests.sh <tag> [dir]'}
DIR=${2:-dist/release}

if [ "${CI:-}" = "true" ]; then
    echo "error: signing is disabled in CI" >&2
    exit 1
fi

if [ ! -d "$DIR" ]; then
    echo "error: directory $DIR not found" >&2
    exit 1
fi
[[ "$TAG" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    { echo 'error: canonical vX.Y.Z tag required' >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd -P)"
[[ "$(git -C "$root" cat-file -t "refs/tags/$TAG" 2> /dev/null || true)" == tag ]] ||
    { echo "error: annotated local tag required: $TAG" >&2; exit 1; }
tag_commit="$(git -C "$root" rev-parse --verify "refs/tags/$TAG^{commit}")" ||
    { echo "error: could not peel annotated tag: $TAG" >&2; exit 1; }
python3 -I -B "$root/scripts/release-assets.py" --repo-root "$root" verify-build \
    --commit "$tag_commit" --tag "$TAG" --directory "$DIR" > /dev/null ||
    { echo 'error: staged CI manifests do not match the tagged release declaration' >&2; exit 1; }

# Never write through a link or overwrite an existing signature.
for manifest in SHA256SUMS SHA512SUMS; do
    for signature in "${manifest}.minisig" "${manifest}.asc"; do
        if [ -e "${DIR}/${signature}" ] || [ -L "${DIR}/${signature}" ]; then
            echo "error: ${signature} already exists" >&2
            exit 1
        fi
    done
done

MINISIGN_KEY="${LIMENSAFE_MINISIGN_KEY:-}"
PGP_KEY_ID="${LIMENSAFE_PGP_KEY_ID:-}"
GPG_HOME="${LIMENSAFE_GPG_HOMEDIR:-}"

if [ -z "${MINISIGN_KEY}" ] || [ -z "${PGP_KEY_ID}" ]; then
    echo "error: both LIMENSAFE_MINISIGN_KEY and LIMENSAFE_PGP_KEY_ID are required (publish refuses a release missing either signature)" >&2
    exit 1
fi

if [ -n "${MINISIGN_KEY}" ]; then
    if [ ! -f "${MINISIGN_KEY}" ]; then
        echo "error: LIMENSAFE_MINISIGN_KEY=${MINISIGN_KEY} not found" >&2
        exit 1
    fi
    if ! command -v minisign > /dev/null 2>&1; then
        echo "error: minisign not found in PATH" >&2
        echo "  install: brew install minisign (macOS) or see https://jedisct1.github.io/minisign/" >&2
        exit 1
    fi
fi

if [ -n "${PGP_KEY_ID}" ]; then
    if ! command -v gpg > /dev/null 2>&1; then
        echo "error: LIMENSAFE_PGP_KEY_ID set but gpg not found in PATH" >&2
        exit 1
    fi
    if [[ ! "${PGP_KEY_ID}" =~ ^[0-9A-F]{40}!$ ]]; then
        echo "error: LIMENSAFE_PGP_KEY_ID must be the exact uppercase signing subkey fingerprint with !" >&2
        exit 1
    fi
    tag_bind_operator_gnupg_home || exit 1
    GPG_HOME="${LIMENSAFE_GPG_HOMEDIR}"
    if ! gpg --homedir "${GPG_HOME}" --list-secret-keys "${PGP_KEY_ID}" > /dev/null 2>&1; then
        echo "error: secret key ${PGP_KEY_ID} not found in LIMENSAFE_GPG_HOMEDIR=${GPG_HOME}" >&2
        exit 1
    fi
fi

echo ""

if [ ! -f "${DIR}/SHA256SUMS" ]; then
    echo "error: ${DIR}/SHA256SUMS not found (run 'make release-checksums' or 'make release-build' first)" >&2
    exit 1
fi

timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
sig_scratch="$(mktemp -d)"
trap 'rm -rf "${sig_scratch}"' EXIT

install_exclusive_sig() {
    local src_sig="$1"
    local dst_sig="$2"
    local label="$3"

    if [ -e "${dst_sig}" ] || [ -L "${dst_sig}" ]; then
        echo "error: ${label} already exists" >&2
        exit 1
    fi
    if ! (
        set -C
        cat "${src_sig}" > "${dst_sig}"
    ) 2> /dev/null; then
        echo "error: ${label} already exists" >&2
        exit 1
    fi
}

sign_minisign() {
    local manifest="$1"
    local base="${DIR}/${manifest}"
    local tmp_sig="${sig_scratch}/${manifest}.minisig"

    if [ ! -f "${base}" ]; then
        return 0
    fi

    if [ -e "${base}.minisig" ] || [ -L "${base}.minisig" ]; then
        echo "error: ${manifest}.minisig already exists" >&2
        exit 1
    fi

    echo "🔏 [minisign] Signing ${manifest}"
    minisign -S -s "${MINISIGN_KEY}" -t "limensafe ${TAG} ${timestamp}" -m "${base}" -x "${tmp_sig}"
    install_exclusive_sig "${tmp_sig}" "${base}.minisig" "${manifest}.minisig"
}

sign_pgp() {
    local manifest="$1"
    local base="${DIR}/${manifest}"
    local tmp_sig="${sig_scratch}/${manifest}.asc"

    if [ ! -f "${base}" ]; then
        return 0
    fi

    if [ -e "${base}.asc" ] || [ -L "${base}.asc" ]; then
        echo "error: ${manifest}.asc already exists" >&2
        exit 1
    fi

    echo "🔏 [PGP] Signing ${manifest}"
    gpg --batch --armor --homedir "${GPG_HOME}" --local-user "${PGP_KEY_ID}" --detach-sign -o "${tmp_sig}" "${base}"
    install_exclusive_sig "${tmp_sig}" "${base}.asc" "${manifest}.asc"
}

sign_minisign "SHA256SUMS"
sign_minisign "SHA512SUMS"
sign_pgp "SHA256SUMS"
sign_pgp "SHA512SUMS"

echo ""
echo "✅ Signing complete for ${TAG}"
echo "   minisign: SHA256SUMS.minisig$([ -f "${DIR}/SHA512SUMS" ] && echo ", SHA512SUMS.minisig")"
echo "   PGP: SHA256SUMS.asc$([ -f "${DIR}/SHA512SUMS" ] && echo ", SHA512SUMS.asc")"
