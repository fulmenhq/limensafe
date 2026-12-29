#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
cp "$root/Makefile" .
mkdir -p outside/release
touch outside/release/keep
ln -s outside dist
for target in clean release-clean; do
    if make -s "$target" >/dev/null 2>&1; then exit 1; fi
    [[ -f outside/release/keep ]]
done
rm dist
mkdir -p dist/release
touch dist/release/keep dist/release.prepublish.lock
for target in clean release-clean; do
    if make -s "$target" >/dev/null 2>&1; then exit 1; fi
    [[ -f dist/release/keep ]]
done
rm dist/release.prepublish.lock
make -s release-clean
[[ ! -e dist/release ]]
echo '[ok] clean preserves locked evidence and refuses linked dist'
