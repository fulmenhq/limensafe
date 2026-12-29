#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
# shellcheck source=scripts/release-gh.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-gh.sh"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ $# -le 2 && "${1:-}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    { echo 'usage: release-upload-provenance.sh vX.Y.Z [dir]' >&2; exit 1; }
TAG="$1"
DIR="${2:-dist/release}"
LIMENSAFE_PREPUBLISH_RECORD="${LIMENSAFE_PREPUBLISH_RECORD:-$HOME/.local/state/limensafe/releases/$TAG.json}"
REPO="fulmenhq/limensafe"

for tool in gh jq; do
    if ! command -v "$tool" > /dev/null 2>&1; then
        echo "❌ $tool not found in PATH" >&2
        exit 1
    fi
done

if [[ ! -d "${DIR}" ]]; then
    echo "❌ Directory not found: ${DIR}" >&2
    exit 1
fi

if [[ -e "${DIR}.prepublish.json" || -L "${DIR}.prepublish.json" ]]; then
    echo "❌ Refusing to mutate draft: pre-publication record already exists (${DIR}.prepublish.json)" >&2
    exit 1
fi
if [[ -e "${DIR}.prepublish.lock" || -L "${DIR}.prepublish.lock" ]]; then
    echo "❌ Refusing to mutate draft: pre-publication lock already exists (${DIR}.prepublish.lock)" >&2
    exit 1
fi
if [[ -n "${LIMENSAFE_PREPUBLISH_RECORD:-}" && ( -e "${LIMENSAFE_PREPUBLISH_RECORD}" || -L "${LIMENSAFE_PREPUBLISH_RECORD}" ) ]]; then
    echo "❌ Refusing to mutate draft: pre-publication record already exists (${LIMENSAFE_PREPUBLISH_RECORD})" >&2
    exit 1
fi

scratch_dir="$(mktemp -d)"
trap 'rm -rf "${scratch_dir}"' EXIT

verify_manifest_matches_draft() {
    local tag="$1"
    local manifest_name="$2"
    local local_path="$3"

    local tmpdir="${scratch_dir}/${manifest_name}"
    rm -rf "${tmpdir}"
    mkdir -p "${tmpdir}"

    if ! release_gh release download "${tag}" --repo "${REPO}" --pattern "${manifest_name}" --dir "${tmpdir}" > /dev/null 2>&1 ||
        [[ ! -f "${tmpdir}/${manifest_name}" ]]; then
        echo "❌ Failed to download '${manifest_name}' from release ${tag}" >&2
        exit 1
    fi

    if ! cmp -s "${tmpdir}/${manifest_name}" "${local_path}"; then
        echo "❌ Refusing to upload: local ${manifest_name} does not match draft release asset" >&2
        echo "   Re-run: make release-download" >&2
        exit 1
    fi

    echo "✅ Verified ${manifest_name} matches draft release asset"
}

anchor="${DIR}.anchor"
if [[ ! -f "$anchor" || -L "$anchor" ]]; then
    echo "❌ Missing ${anchor} (stage packages with make release-download first)" >&2
    exit 1
fi
if [[ "$(awk -F= '$1=="tag" {print $2}' "$anchor")" != "${TAG}" ]]; then
    echo "❌ Staged anchor ${anchor} is for a different tag" >&2
    exit 1
fi
anchor_commit="$(awk -F= '$1=="commit" {print $2}' "$anchor")"
if [[ ! "$anchor_commit" =~ ^[0-9a-f]{40}$ ]]; then
    echo "❌ Malformed commit in ${anchor}" >&2
    exit 1
fi

anchor_object="$(awk -F= '$1=="object" {print $2}' "$anchor")"
[[ "$anchor_object" =~ ^[0-9a-f]{40}$ ]] || { echo 'error: invalid staged tag object' >&2; exit 1; }
LIMENSAFE_RELEASE_TAG="$TAG" LIMENSAFE_EXPECTED_TAG_OBJECT="$anchor_object" LIMENSAFE_EXPECTED_COMMIT="$anchor_commit" \
    "$root/scripts/release-verify-published-tag.sh" > /dev/null ||
    { echo 'error: tag differs from staged anchor' >&2; exit 1; }

assets=()
while IFS= read -r _name; do
    [[ -n "$_name" ]] && assets+=("${DIR}/${_name}")
done < <(python3 -I -B "$root/scripts/release-assets.py" --repo-root "$root" list --commit "$anchor_commit" --tag "$TAG" --group provenance)
manifests=()
while IFS= read -r _name; do
    [[ -n "$_name" ]] && manifests+=("$_name")
done < <(python3 -I -B "$root/scripts/release-assets.py" --repo-root "$root" list --commit "$anchor_commit" --tag "$TAG" --group manifests)
unset _name

if [[ ${#assets[@]} -ne 11 || ${#manifests[@]} -ne 2 ]]; then
    echo "❌ Incomplete provenance declaration in config/release/release-assets.json at ${anchor_commit}" >&2
    exit 1
fi

for required in ${assets[@]+"${assets[@]}"}; do
    if [[ ! -f "${required}" || -L "${required}" ]]; then
        echo "❌ Missing required provenance asset: ${required}" >&2
        echo "   Ensure you ran: make release-sign && make release-export-keys && make release-notes" >&2
        exit 1
    fi
done

for _manifest in ${manifests[@]+"${manifests[@]}"}; do
    verify_manifest_matches_draft "${TAG}" "${_manifest}" "${DIR}/${_manifest}"
done
unset _manifest

release_view_json="$(release_gh release view "${TAG}" --repo "${REPO}" --json isDraft,assets)"
is_draft="$(jq -r '.isDraft' <<< "$release_view_json")"
if [[ "${is_draft}" != "true" ]]; then
    echo "❌ Refusing to upload: release ${TAG} is not a draft (isDraft=${is_draft})" >&2
    exit 1
fi

existing_names="$(jq -r '.assets[]?.name // empty' <<< "$release_view_json")"
missing_assets=()
for asset_path in ${assets[@]+"${assets[@]}"}; do
    asset_base="$(basename "$asset_path")"
    if ! grep -Fxq "$asset_base" <<< "$existing_names"; then
        missing_assets+=("$asset_path")
    fi
done
if [[ ${#missing_assets[@]} -eq 0 ]]; then
    echo "✅ All ${#assets[@]} provenance assets already present on draft ${TAG}"
    exit 0
fi
echo "→ Uploading ${#missing_assets[@]} missing provenance asset(s) to ${TAG} (no-clobber)"
release_gh release upload "${TAG}" --repo "${REPO}" ${missing_assets[@]+"${missing_assets[@]}"}
echo "Upload complete"
