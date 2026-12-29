#!/usr/bin/env bash
# Install the digest-pinned Decernor archive and print its absolute binary path.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
pin="$root/config/release/decernor-ci-sha256.txt"
target="${1:-}"

die() {
    echo "error: $*" >&2
    exit 1
}

[[ $# -eq 1 && "$target" == /* ]] || die 'usage: ci-install-decernor.sh ABS_TARGET_DIR'
[[ -f "$pin" && -s "$pin" && ! -L "$pin" ]] || die 'committed Decernor digest pin missing'
[[ "$(wc -l < "$pin" | tr -d ' ')" == 1 ]] || die 'Decernor digest pin must contain exactly one line'

read -r digest filename extra < "$pin"
[[ -z "${extra:-}" && "$digest" =~ ^[0-9a-f]{64}$ ]] || die 'Decernor digest pin is malformed'
[[ "$filename" =~ ^decernor_([0-9]+\.[0-9]+\.[0-9]+)_linux_amd64\.tar\.gz$ ]] || die 'Decernor archive name is malformed'
version="${BASH_REMATCH[1]}"

mkdir -p "$target"
[[ -d "$target" && ! -L "$target" ]] || die 'Decernor install target must be a directory, not a symlink'
target="$(cd "$target" && pwd -P)"
archive="$target/$filename"
binary="$target/decernor"
[[ ! -e "$archive" && ! -L "$archive" && ! -e "$binary" && ! -L "$binary" ]] || die 'Decernor install target already contains an archive or binary'

url="https://github.com/3leaps/decernor/releases/download/v${version}/${filename}"
curl --proto '=https' --tlsv1.2 --fail --silent --show-error --location --retry 3 \
    "$url" --output "$archive"

if command -v sha256sum > /dev/null 2>&1; then
    (cd "$target" && sha256sum --check --quiet "$pin") >&2
else
    (cd "$target" && shasum -a 256 -c "$pin") >&2
fi

tar -xzf "$archive" -C "$target" --no-same-owner --no-same-permissions decernor
chmod 0755 "$binary"
[[ -f "$binary" && ! -L "$binary" && -x "$binary" ]] || die 'extracted Decernor binary is not a regular executable'
printf '%s\n' "$binary"
