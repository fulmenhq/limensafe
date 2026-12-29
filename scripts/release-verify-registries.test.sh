#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
server_pid=""
cleanup() {
    [[ -z "$server_pid" ]] || kill "$server_pid" 2> /dev/null || true
    rm -rf "$scratch"
}
trap cleanup EXIT
repo="$scratch/repo"
web="$scratch/web"
published="$scratch/published"
mkdir -p "$repo/scripts" "$web/github.com/fulmenhq/limensafe/@v" "$web/lookup/github.com/fulmenhq" "$web/brew" "$web/scoop" "$published"
cp "$root/scripts/release-verify-registries.py" "$repo/scripts/"
printf 'MIT License\n' > "$repo/LICENSE"
printf 'Limensafe notice\n' > "$repo/NOTICE"
printf 'module github.com/fulmenhq/limensafe\n\ngo 1.26\n' > "$repo/go.mod"
git init -q -b main "$repo"
git -C "$repo" config user.name Fixture
git -C "$repo" config user.email fixture@example.invalid
git -C "$repo" add .
git -C "$repo" commit -qm fixture
commit="$(git -C "$repo" rev-parse HEAD)"
tag=v1.2.3

for asset in limensafe-darwin-arm64 limensafe-linux-amd64 limensafe-linux-arm64 limensafe-windows-amd64.exe limensafe-windows-arm64.exe; do
    printf '%s\n' "$asset" > "$published/$asset"
done
(cd "$published" && shasum -a 256 limensafe-* | sed 's#  #  #' > SHA256SUMS)
sha() { awk -v name="$1" '$2 == name {print $1}' "$published/SHA256SUMS"; }

write_fixtures() {
    printf '{"Version":"%s"}\n' "$tag" > "$web/github.com/fulmenhq/limensafe/@v/$tag.info"
    cp "$repo/go.mod" "$web/github.com/fulmenhq/limensafe/@v/$tag.mod"
    printf 'github.com/fulmenhq/limensafe %s h1:uFqaur0gaDaj80V/cw3o1WiYsk27NtYzs5ffIkXuKXU=\ngithub.com/fulmenhq/limensafe %s/go.mod h1:hBg+eDpKkI99VJKEFHm3R7NGk1Iiu8br6eoioHgkKY8=\n' "$tag" "$tag" > "$web/lookup/github.com/fulmenhq/limensafe@$tag"
    python3 -I - "$web/github.com/fulmenhq/limensafe/@v/$tag.zip" "$repo" "$tag" <<'PY'
import pathlib, sys, zipfile
output, repo, tag = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
with zipfile.ZipFile(output, "w") as archive:
    for name in ("LICENSE", "NOTICE", "go.mod"):
        archive.writestr(f"github.com/fulmenhq/limensafe@{tag}/{name}", (repo / name).read_bytes())
PY
    cat > "$web/brew/limensafe.rb" <<EOF
class Limensafe < Formula
  license "MIT"
  version "1.2.3"
  on_macos do
    on_arm do
      url "https://github.com/fulmenhq/limensafe/releases/download/$tag/limensafe-darwin-arm64"
      sha256 "$(sha limensafe-darwin-arm64)"
    end
  end
  on_linux do
    on_intel do
      url "https://github.com/fulmenhq/limensafe/releases/download/$tag/limensafe-linux-amd64"
      sha256 "$(sha limensafe-linux-amd64)"
    end
    on_arm do
      url "https://github.com/fulmenhq/limensafe/releases/download/$tag/limensafe-linux-arm64"
      sha256 "$(sha limensafe-linux-arm64)"
    end
  end
end
EOF
    cat > "$web/scoop/limensafe.json" <<EOF
{"version":"1.2.3","license":"MIT","architecture":{"64bit":{"url":"https://github.com/fulmenhq/limensafe/releases/download/$tag/limensafe-windows-amd64.exe#/limensafe.exe","hash":"$(sha limensafe-windows-amd64.exe)","bin":"limensafe.exe"},"arm64":{"url":"https://github.com/fulmenhq/limensafe/releases/download/$tag/limensafe-windows-arm64.exe#/limensafe.exe","hash":"$(sha limensafe-windows-arm64.exe)","bin":"limensafe.exe"}}}
EOF
}

write_fixtures
(cd "$web" && python3 -u -m http.server 0 --bind 127.0.0.1 > "$scratch/server.log" 2>&1) &
server_pid="$!"
for _ in $(seq 1 50); do
    port="$(sed -n 's/.*port \([0-9][0-9]*\).*/\1/p' "$scratch/server.log")"
    [[ -n "$port" ]] && break
    sleep 0.05
done
[[ -n "${port:-}" ]] || { cat "$scratch/server.log" >&2; exit 1; }
base="http://127.0.0.1:$port"
run_verify() {
    (cd "$repo" && LIMENSAFE_GOPROXY_URL="$base" LIMENSAFE_GOSUMDB_URL="$base" \
        LIMENSAFE_HOMEBREW_FORMULA_URL="$base/brew/limensafe.rb" \
        LIMENSAFE_SCOOP_MANIFEST_URL="$base/scoop/limensafe.json" \
        ./scripts/release-verify-registries.py --directory "$published" --tag "$tag" --commit "$commit" "$@")
}
expect_fail() {
    if run_verify "$@" > /dev/null 2>&1; then
        echo "expected verification failure" >&2
        exit 1
    fi
}

run_verify --registry all > /dev/null
sed -i.bak 's/h1:/h1:bad/' "$web/lookup/github.com/fulmenhq/limensafe@$tag"
expect_fail --registry go
write_fixtures
printf 'bad\n' > "$web/github.com/fulmenhq/limensafe/@v/$tag.mod"
expect_fail --registry go
write_fixtures
sed -i.bak 's/version "1.2.3"/version "1.2.2"/' "$web/brew/limensafe.rb"
expect_fail --registry brew
write_fixtures
sed -i.bak '/on_linux do/,$ { s/on_intel/on_swap/; s/on_arm/on_intel/; s/on_swap/on_arm/; }' "$web/brew/limensafe.rb"
expect_fail --registry brew
write_fixtures
sed -i.bak 's/sha256 "/sha256 "0000/' "$web/brew/limensafe.rb"
expect_fail --registry brew
write_fixtures
python3 -I - "$web/scoop/limensafe.json" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
document = json.loads(path.read_text())
document["installer"] = {"script": ["bad"]}
path.write_text(json.dumps(document))
PY
expect_fail --registry scoop

echo '[ok] registry verification controls passed'
