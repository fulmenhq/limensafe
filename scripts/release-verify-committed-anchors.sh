#!/usr/bin/env bash
# Verify the public release pins stored in an explicit commit with Decernor.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
# shellcheck source=scripts/release-decernor.sh
source "$root/scripts/release-decernor.sh"

die() {
    echo "error: $*" >&2
    exit 1
}

canonical_tag() {
    [[ "$1" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

resolve_commit() {
    local object tag
    case "$#" in
        0)
            tag="${LIMENSAFE_RELEASE_TAG:-}"
            [[ -n "$tag" ]] || die 'set LIMENSAFE_RELEASE_TAG or pass --commit COMMIT'
            canonical_tag "$tag" || die 'LIMENSAFE_RELEASE_TAG must be canonical'
            object="$(git rev-parse --verify "refs/tags/$tag")" || die 'release tag is missing'
            [[ "$(git cat-file -t "$object")" == tag ]] || die 'release tag must be annotated'
            git rev-parse --verify "refs/tags/$tag^{commit}"
            ;;
        2)
            [[ "$1" == --commit ]] || die 'usage: release-verify-committed-anchors.sh [--commit COMMIT]'
            git rev-parse --verify --end-of-options "$2^{commit}"
            ;;
        *) die 'usage: release-verify-committed-anchors.sh [--commit COMMIT]' ;;
    esac
}

commit="$(resolve_commit "$@")"
resolve_release_decernor ceremony || die 'trusted Decernor identity/version check failed'

scratch="$(mktemp -d "${TMPDIR:-/tmp}/limensafe-release-anchors.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
umask 077

read_blob() {
    local path="$1" destination="$2" entry
    entry="$(git ls-tree "$commit" -- "$path")"
    [[ "$entry" =~ ^100(644|755)\ blob\ [0-9a-f]{40}[[:space:]] ]] || die "committed regular blob missing: $path"
    git show "$commit:$path" > "$destination"
    [[ -s "$destination" && ! -L "$destination" ]] || die "committed blob is empty: $path"
}

read_blob docs/security/release-signing-keys.asc "$scratch/release-signing-keys.asc"
read_blob docs/security/limensafe-minisign.pub "$scratch/limensafe-minisign.pub"
read_blob keys/expected-fingerprints.txt "$scratch/expected-fingerprints.txt"
read_blob keys/expected-fingerprints.ndjson "$scratch/expected-fingerprints.ndjson"

"$RELEASE_DECERNOR_BIN" fingerprint verify \
    --anchors "$scratch/expected-fingerprints.txt" \
    --anchors-ndjson "$scratch/expected-fingerprints.ndjson" \
    --gpg "$scratch/release-signing-keys.asc" \
    --minisign "$scratch/limensafe-minisign.pub" > /dev/null || die 'committed public exports do not match the fingerprint anchors'

printf '[ok] committed public exports match both fingerprint anchors at %s\n' "$commit"
