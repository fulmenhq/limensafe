#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Derive anchors and install only absent committed release inputs. Existing
# material must match exactly, allowing only equivalent NDJSON serialization.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/scripts/release-decernor.sh"
"$root/scripts/release-validate-pin.sh"
resolve_release_decernor ceremony

name="${LIMENSAFE_TAGGER_NAME:-}"
email="${LIMENSAFE_TAGGER_EMAIL:-}"
selector="${LIMENSAFE_PGP_KEY_ID:-}"
email_pattern='^[^[:space:]<>@]+@[^[:space:]<>@]+$'
[[ "$name" =~ [^[:space:]] && "$name" != *$'\n'* && "$name" != *$'\r'* && "$name" != *'<'* && "$name" != *'>'* &&
    "$email" != *$'\n'* && "$email" != *$'\r'* && "$email" != *'<'* && "$email" != *'>'* &&
    "$email" =~ $email_pattern ]] || {
    echo 'error: valid tagger name and email required' >&2; exit 1
}

scratch="$(mktemp -d)"
created=()
cleanup() {
    local path
    for path in ${created[@]+"${created[@]}"}; do rm -f "$path"; done
    rm -rf "$scratch"
}
trap cleanup EXIT

"$RELEASE_DECERNOR_BIN" fingerprint "$root/docs/security/release-signing-keys.asc" \
    --class public --kind gpg --format ndjson --path-mode none --gpg-role primary > "$scratch/gpg.ndjson"
"$RELEASE_DECERNOR_BIN" fingerprint "$LIMENSAFE_MINISIGN_PUB" \
    --class public --kind minisign --format ndjson --path-mode none > "$scratch/minisign.ndjson"
python3 - "$scratch" "$name" "$email" "$selector" <<'PY'
import json, pathlib, re, sys
base, name, email, selector = pathlib.Path(sys.argv[1]), *sys.argv[2:]
g = [json.loads(line) for line in base.joinpath('gpg.ndjson').read_text().splitlines() if line]
m = [json.loads(line) for line in base.joinpath('minisign.ndjson').read_text().splitlines() if line and json.loads(line).get('fingerprint_scheme') == 'minisign-public-blob-sha256-v1']
if len(g) != 1 or g[0].get('fingerprint_scheme') != 'openpgp-fingerprint-v1' or g[0].get('key_role') != 'primary':
    raise SystemExit('error: expected exactly one public OpenPGP primary')
if len(m) != 1:
    raise SystemExit('error: expected exactly one minisign public record')
if not re.fullmatch(r'[0-9A-F]{40}!', selector):
    raise SystemExit('error: malformed signing-subkey selector')
base.joinpath('expected-fingerprints.txt').write_text(f"gpg {g[0]['fingerprint']}\nminisign {m[0]['fingerprint']}\n")
base.joinpath('expected-fingerprints.ndjson').write_text(''.join(json.dumps(row, separators=(',', ':')) + '\n' for row in (g[0], m[0])))
base.joinpath('tagger-identity.txt').write_text(f'{name} <{email}>\n')
base.joinpath('signing-subkey.txt').write_text(selector + '\n')
base.joinpath('authorized-signer.txt').write_text(selector[:-1] + '\n')
PY

# Validate the derived pair before inspecting or creating any repository file.
"$RELEASE_DECERNOR_BIN" fingerprint verify \
    --anchors "$scratch/expected-fingerprints.txt" \
    --anchors-ndjson "$scratch/expected-fingerprints.ndjson" \
    --gpg "$root/docs/security/release-signing-keys.asc" \
    --minisign "$LIMENSAFE_MINISIGN_PUB" > /dev/null

check_parent() {
    local parent="$1"
    [[ ! -L "$parent" && ( ! -e "$parent" || -d "$parent" ) ]] || {
        echo "error: repository directory $parent must be a regular directory" >&2; exit 1
    }
}
for parent in "$root/keys" "$root/config" "$root/config/release" "$root/docs" "$root/docs/security"; do
    check_parent "$parent"
done

missing_dest=()
missing_source=()
check_target() {
    local destination="$1" source="$2"
    if [[ -e "$destination" || -L "$destination" ]]; then
        [[ -f "$destination" && ! -L "$destination" ]] || {
            echo "error: existing $destination is not a regular file" >&2; exit 1
        }
        cmp -s "$destination" "$source" || {
            echo "error: existing $destination differs from derived release material" >&2; exit 1
        }
    else
        missing_dest+=("$destination")
        missing_source+=("$source")
    fi
}

check_anchor_ndjson() {
    local destination="$1" source="$2"
    if [[ -e "$destination" || -L "$destination" ]]; then
        [[ -f "$destination" && ! -L "$destination" ]] || {
            echo "error: existing $destination is not a regular file" >&2; exit 1
        }
        python3 - "$destination" "$source" <<'PY' || {
import json, pathlib, sys

def strict_pairs(pairs):
    row = {}
    for key, value in pairs:
        if key in row:
            raise ValueError('duplicate JSON object key')
        row[key] = value
    return row

def rows(path):
    return [json.loads(line, object_pairs_hook=strict_pairs)
            for line in pathlib.Path(path).read_text(encoding='utf-8').splitlines()]

left, right = rows(sys.argv[1]), rows(sys.argv[2])
if left != right:
    raise ValueError('anchor records differ')
PY
            echo "error: existing $destination differs from derived release anchors" >&2
            exit 1
        }
    else
        missing_dest+=("$destination")
        missing_source+=("$source")
    fi
}

# Anchor pairs are never repaired one file at a time.
anchor_text="$root/keys/expected-fingerprints.txt"
anchor_json="$root/keys/expected-fingerprints.ndjson"
if [[ -e "$anchor_text" || -L "$anchor_text" || -e "$anchor_json" || -L "$anchor_json" ]]; then
    [[ -f "$anchor_text" && -f "$anchor_json" ]] || {
        echo 'error: refusing to repair a partial anchor pair' >&2; exit 1
    }
    check_target "$anchor_text" "$scratch/expected-fingerprints.txt"
    check_anchor_ndjson "$anchor_json" "$scratch/expected-fingerprints.ndjson"
else
    missing_dest+=("$anchor_text" "$anchor_json")
    missing_source+=("$scratch/expected-fingerprints.txt" "$scratch/expected-fingerprints.ndjson")
fi
check_target "$root/docs/security/limensafe-minisign.pub" "$LIMENSAFE_MINISIGN_PUB"
check_target "$root/config/release/tagger-identity.txt" "$scratch/tagger-identity.txt"
check_target "$root/config/release/signing-subkey.txt" "$scratch/signing-subkey.txt"
check_target "$root/keys/authorized-signer.txt" "$scratch/authorized-signer.txt"

# All mismatches were rejected above. Exclusive creation prevents overwrite;
# the trap removes only files this invocation created if a write fails.
for index in "${!missing_dest[@]}"; do
    destination="${missing_dest[$index]}"
    source_file="${missing_source[$index]}"
    (set -C; cat "$source_file" > "$destination") || {
        echo "error: refusing to overwrite $destination" >&2; exit 1
    }
    created+=("$destination")
    chmod 0644 "$destination"
done

"$root/scripts/validate-release-anchors.sh" > /dev/null
trap - EXIT
rm -rf "$scratch"
echo '[ok] release anchors and committed identity inputs are present and match derived public material'
