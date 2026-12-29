#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-tag-common.sh"
cd "$root"
tag_version
tag_identity
tag_selector
tag_checkout
tag_verify_local
echo '[ok] local signed tag matches committed identity and prepared message'
