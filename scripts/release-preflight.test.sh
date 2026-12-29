#!/usr/bin/env bash
# Exercise the local gate with external checks replaced by fixture targets.
set -euo pipefail
unset RELEASE_TAG MAKEFLAGS MFLAGS MAKEOVERRIDES
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
git init -q -b main
git config user.name Fixture
git config user.email fixture@example.invalid
mkdir -p docs/releases scripts
sed "s/^limensafe-verify-tag: build/limensafe-verify-tag:/" "$root/Makefile" > Makefile
cp "$root/scripts/release-guard-tag-version.sh" "$root/scripts/release-gh.sh" scripts/
echo 1.2.3 > VERSION
echo fixture > docs/releases/v1.2.3.md
cat > fixture.mk <<'MAKE'
include Makefile
verify-version-alignment release-anchors-check release-assets-check release-workflow-check release-github-preflight limensafe-verify-tag:
	@test "$@" != "$(FAIL_GATE)"
MAKE
git add .
git commit -qm fixture
git update-ref refs/remotes/origin/main HEAD
export LIMENSAFE_RELEASE_TAG=v1.2.3
run() { make -s -f fixture.mk release-preflight > "$scratch/.git/out" 2>&1; }
run || { cat "$scratch/.git/out"; exit 1; }
for gate in verify-version-alignment release-anchors-check release-assets-check release-workflow-check release-github-preflight limensafe-verify-tag; do
    if FAIL_GATE="$gate" run; then echo "skipped $gate" >&2; exit 1; fi
done
touch dirty
if run; then exit 1; fi
rm dirty
git commit -qm ahead --allow-empty
if run; then exit 1; fi
git rm -q docs/releases/v1.2.3.md
git commit -qm missing
git update-ref refs/remotes/origin/main HEAD
if run; then exit 1; fi
echo '[ok] preflight requires every dependency, synchronized clean checkout and release notes'
