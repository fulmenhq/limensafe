#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Maintainer entrypoint. The caller supplies the approved environment.
set -euo pipefail
mode="${1:-}"
case "$mode" in prepare-message | local-tag | remote-push) ;; *) echo 'error: expected prepare-message, local-tag, or remote-push' >&2; exit 1 ;; esac
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
[[ "${LIMENSAFE_RELEASE_TAG:-}" == "v$(cat VERSION)" ]] || { echo 'error: LIMENSAFE_RELEASE_TAG must match VERSION' >&2; exit 1; }
if [[ "$mode" == prepare-message ]]; then
    exec python3 -I -B "$root/scripts/release-prepare-tag-message.py"
fi
source "$root/scripts/release-tag-common.sh"
tag_version
tag_identity
tag_selector
tag_gpg_home
tag_checkout
make limensafe-verify-tag
"$root/scripts/release-verify-committed-anchors.sh" --commit HEAD
case "$mode" in local-tag) exec "$root/scripts/release-tag.sh" ;; remote-push) exec "$root/scripts/release-push-tag.sh" ;; esac
