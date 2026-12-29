#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/limensafe-ci-decernor-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/repo/scripts" "$scratch/repo/config/release" "$scratch/bin" "$scratch/package" "$scratch/target"
cp "$root/scripts/ci-install-decernor.sh" "$scratch/repo/scripts/"

cat > "$scratch/package/decernor" <<'SH'
#!/usr/bin/env bash
echo 'decernor fixture'
SH
chmod 0755 "$scratch/package/decernor"
archive="$scratch/decernor_0.1.9_linux_amd64.tar.gz"
tar -czf "$archive" -C "$scratch/package" decernor
digest="$(shasum -a 256 "$archive" | awk '{print $1}')"
printf '%s  decernor_0.1.9_linux_amd64.tar.gz\n' "$digest" > "$scratch/repo/config/release/decernor-ci-sha256.txt"

cat > "$scratch/bin/curl" <<'SH'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --output ]]; then
        shift
        output="$1"
    fi
    shift
done
if [[ "${FIXTURE_TAMPER:-0}" == 1 ]]; then
    printf 'tampered\n' > "$output"
else
    cp "$FIXTURE_ARCHIVE" "$output"
fi
SH
chmod 0755 "$scratch/bin/curl"

expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}

export PATH="$scratch/bin:$PATH" FIXTURE_ARCHIVE="$archive"
output="$("$scratch/repo/scripts/ci-install-decernor.sh" "$scratch/target")"
expected="$(cd "$scratch/target" && pwd -P)/decernor"
[[ "$output" == "$expected" && -x "$output" && ! -L "$output" ]]
expect_fail "$scratch/repo/scripts/ci-install-decernor.sh"
expect_fail "$scratch/repo/scripts/ci-install-decernor.sh" relative-target
expect_fail "$scratch/repo/scripts/ci-install-decernor.sh" "$scratch/target"
expect_fail env FIXTURE_TAMPER=1 "$scratch/repo/scripts/ci-install-decernor.sh" "$scratch/tampered"
[[ ! -e "$scratch/tampered/decernor" ]]
printf '%s  decernor_0.1.9_linux_amd64.tar.gz\n' "$digest" >> "$scratch/repo/config/release/decernor-ci-sha256.txt"
expect_fail "$scratch/repo/scripts/ci-install-decernor.sh" "$scratch/multi-line-pin"

echo '[ok] Decernor CI install requires an empty absolute target and verifies the archive digest'
