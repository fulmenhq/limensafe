#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/limensafe-decernor-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

make_checker() {
    local path="$1" short="$2" extended="$3"
    cat > "$path" <<EOF
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
    'version ') printf '%s\\n' '$short' ;;
    'version -e') printf '%b' '$extended' ;;
    *) exit 1 ;;
esac
EOF
    chmod 0755 "$path"
}

extended='Version:         0.1.9\nCommit:          fixture\nBuild Date:      fixture\nGo Version:      fixture\nGofulmen:        fixture\nCrucible:        fixture\n'
make_checker "$scratch/good" 'decernor 0.1.9' "$extended"
make_checker "$scratch/old" 'decernor 0.1.8' "${extended/0.1.9/0.1.8}"
make_checker "$scratch/wrong" 'other 0.1.9' "$extended"
make_checker "$scratch/bad-extended" 'decernor 0.1.9' 'Version: 0.1.9\n'

source "$root/scripts/release-decernor.sh"
LIMENSAFE_DECERNOR_BIN="$scratch/good"
resolve_release_decernor ceremony
[[ "$RELEASE_DECERNOR_BIN" == "$scratch/good" ]]

expect_fail() {
    if "$@" > /dev/null 2>&1; then
        echo "expected failure: $*" >&2
        exit 1
    fi
}

expect_fail env -u LIMENSAFE_DECERNOR_BIN bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"
expect_fail env LIMENSAFE_DECERNOR_BIN=decernor bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"
expect_fail env LIMENSAFE_DECERNOR_BIN="$scratch/old" bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"
expect_fail env LIMENSAFE_DECERNOR_BIN="$scratch/wrong" bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"
expect_fail env LIMENSAFE_DECERNOR_BIN="$scratch/bad-extended" bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"
ln -s "$scratch/good" "$scratch/link"
expect_fail env LIMENSAFE_DECERNOR_BIN="$scratch/link" bash -c "source '$root/scripts/release-decernor.sh'; resolve_release_decernor ceremony"

echo '[ok] Decernor resolver accepts only an explicit trusted executable'
