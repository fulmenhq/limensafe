#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
set -euo pipefail
unset RELEASE_TAG LIMENSAFE_RELEASE_TAG MAKEFLAGS MFLAGS MAKEOVERRIDES
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
git init -q -b main
mkdir scripts
cp "$root/Makefile" .
cp "$root/scripts/release-guard-tag-version.sh" "$root/scripts/release-gh.sh" scripts/
echo 1.2.3 > VERSION
printf '#!/bin/sh\nexit 0\n' > scripts/verify-version-alignment.sh
printf '#!/bin/sh\ntouch invoked\n' > scripts/release-verify-published-tag.sh
chmod +x scripts/*.sh
refused() {
    local reason="$1"
    shift
    if "$@" > log 2>&1; then echo "accepted $*" >&2; exit 1; fi
    grep -q "$reason" log || { cat log >&2; exit 1; }
    [[ ! -e invoked ]]
}
for target in release-sign release-download release-create-draft release-publish release-verify-published-tag; do
    refused 'RELEASE_TAG is forbidden' env RELEASE_TAG= make -n "$target"
    refused 'RELEASE_TAG is forbidden' make RELEASE_TAG=v1.2.3 -n "$target"
    refused 'explicitly' make -s "$target"
    printf 'LIMENSAFE_RELEASE_TAG := v$(shell cat VERSION)\ninclude Makefile\n' > derived.mk
    refused 'explicitly' make -f derived.mk -s "$target"
done
refused 'does not match VERSION' make -j4 LIMENSAFE_RELEASE_TAG=v1.2.2 release-sign
make -s LIMENSAFE_RELEASE_TAG=v1.2.3 release-guard-tag-version
LIMENSAFE_RELEASE_TAG=v1.2.3 make -s release-verify-published-tag
[[ -f invoked ]]
echo '[ok] release targets require an explicit repository tag'
