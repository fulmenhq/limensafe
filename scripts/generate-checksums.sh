#!/usr/bin/env bash

set -euo pipefail

DIR=${1:-dist/release}
BINARY_NAME=${2:-}

if [ -z "${BINARY_NAME}" ]; then
    echo "usage: $0 [dir] <binary_name>" >&2
    exit 1
fi

if [ ! -d "${DIR}" ] || [ -L "${DIR}" ]; then
    echo "error: directory ${DIR} not found" >&2
    exit 1
fi

cd "${DIR}"

for manifest in SHA256SUMS SHA512SUMS; do
    if [[ -e "$manifest" || -L "$manifest" ]]; then
        echo "error: $manifest already exists" >&2
        exit 1
    fi
done
set -C

artifacts=()
for target in linux-amd64 linux-arm64 darwin-arm64 windows-amd64.exe windows-arm64.exe; do
    name="${BINARY_NAME}-${target}"
    if [ ! -s "$name" ] || [ -L "$name" ] || [ ! -f "$name" ]; then
        echo "error: missing or invalid release binary: $name" >&2
        exit 1
    fi
    artifacts+=("$name")
done
if command -v sha256sum > /dev/null 2>&1; then
    sha256sum "${artifacts[@]}" > SHA256SUMS
else
    shasum -a 256 "${artifacts[@]}" > SHA256SUMS
fi

if command -v sha512sum > /dev/null 2>&1; then
    sha512sum "${artifacts[@]}" > SHA512SUMS
else
    shasum -a 512 "${artifacts[@]}" > SHA512SUMS
fi

echo "✅ Wrote ${DIR}/SHA256SUMS and ${DIR}/SHA512SUMS"
