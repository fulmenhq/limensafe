#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
text="$root/keys/expected-fingerprints.txt"
ndjson="$root/keys/expected-fingerprints.ndjson"
[[ -f "$text" && -f "$ndjson" && ! -L "$text" && ! -L "$ndjson" ]] || { echo 'error: release anchors missing' >&2; exit 1; }
[[ "$(wc -l < "$text" | tr -d ' ')" == 2 ]] || { echo 'error: text anchors must contain exactly two lines' >&2; exit 1; }
grep -Eq '^gpg [0-9A-F]{40}$' <(sed -n '1p' "$text")
grep -Eq '^minisign [0-9a-f]{64}$' <(sed -n '2p' "$text")
python3 - "$ndjson" <<'PY'
import json, pathlib, sys
rows=[json.loads(line) for line in pathlib.Path(sys.argv[1]).read_text().splitlines()]
if len(rows)!=2 or [row.get('kind') for row in rows] != ['gpg','minisign']:
    raise SystemExit('error: anchors must hold gpg then minisign records')
PY
echo '[ok] release anchor format is closed'
