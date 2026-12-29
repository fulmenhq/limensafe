#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

assets() {
    python3 -I -B "$root/scripts/release-assets.py" "$@"
}

expect_refusal() {
    local diagnostic="$1" output
    shift
    if output="$("$@" 2>&1)" || ! grep -Fq "$diagnostic" <<< "$output"; then
        printf 'expected error containing %s, got:\n%s\n' "$diagnostic" "$output" >&2
        exit 1
    fi
}

tag=v1.2.3
repo="$scratch/repo"
stage="$scratch/stage"
mkdir -p "$repo/config/release" "$stage"
cp "$root/config/release/release-assets.json" "$repo/config/release/"
git -C "$repo" init -q
git -C "$repo" add config/release/release-assets.json
git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm fixture
commit="$(git -C "$repo" rev-parse HEAD)"

assets --repo-root "$repo" validate --commit "$commit" --tag "$tag"
GIT_DIR="$scratch/invalid-git-dir" GIT_OBJECT_DIRECTORY="$scratch/invalid-objects" \
    assets --repo-root "$repo" validate --commit "$commit" --tag "$tag"
declared="$(assets --repo-root "$repo" list --commit "$commit" --tag "$tag" --group packages)"
expected='limensafe-linux-amd64
limensafe-linux-arm64
limensafe-darwin-arm64
limensafe-windows-amd64.exe
limensafe-windows-arm64.exe'
test "$declared" = "$expected"
test "$(assets --repo-root "$repo" list --commit "$commit" --tag "$tag" --group all | wc -l | tr -d ' ')" = 16

# Consumers bind to the committed declaration even when the checkout differs.
printf 'invalid working tree declaration\n' > "$repo/config/release/release-assets.json"
while IFS= read -r package; do
    printf '%s fixture\n' "$package" > "$stage/$package"
done <<< "$declared"

verify_build() {
    assets --repo-root "$repo" verify-build --commit "$commit" --tag "$tag" --directory "$stage" "$@"
}

verify_build --packages-only
printf 'unexpected prior manifest\n' > "$stage/SHA256SUMS.txt"
expect_refusal "unexpected=['SHA256SUMS.txt']" verify_build --packages-only
rm "$stage/SHA256SUMS.txt"
bash "$root/scripts/generate-checksums.sh" "$stage" limensafe > /dev/null

verify_build
mkdir "$scratch/backup"
mv "$stage/limensafe-linux-amd64" "$scratch/backup/"
expect_refusal "missing=['limensafe-linux-amd64']" verify_build
mv "$scratch/backup/limensafe-linux-amd64" "$stage/"

printf 'undeclared\n' > "$stage/limensafe-darwin-amd64"
expect_refusal "unexpected=['limensafe-darwin-amd64']" verify_build
rm "$stage/limensafe-darwin-amd64"

cp "$stage/limensafe-linux-amd64" "$scratch/backup/"
printf 'changed\n' >> "$stage/limensafe-linux-amd64"
expect_refusal "checksum mismatch for limensafe-linux-amd64" verify_build
mv "$scratch/backup/limensafe-linux-amd64" "$stage/"

cp "$stage/SHA256SUMS" "$scratch/backup/"
head -n 1 "$scratch/backup/SHA256SUMS" >> "$stage/SHA256SUMS"
expect_refusal "unexpected or duplicate package" verify_build
mv "$scratch/backup/SHA256SUMS" "$stage/"
verify_build

python3 -I - "$root/config/release/release-assets.json" "$scratch/bad.json" << 'PY'
import json
import sys
from pathlib import Path

source, destination = (Path(path) for path in sys.argv[1:])
doc = json.loads(source.read_text(encoding="utf-8"))
doc["assets"] = [
    row for row in doc["assets"] if row["name"] != "SHA512SUMS.minisig"
]
destination.write_text(json.dumps(doc), encoding="utf-8")
PY
expect_refusal "both checksum manifests require OpenPGP and minisign signatures" \
    assets validate --file "$scratch/bad.json"
printf '[ok] declaration, committed read and build inventory controls passed\n'
