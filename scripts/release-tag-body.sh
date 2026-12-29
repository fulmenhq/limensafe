#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
set -euo pipefail
object="${1:?annotated tag object required}"
[[ "$(git cat-file -t "$object" 2>/dev/null)" == tag ]] || { echo 'error: annotated tag required' >&2; exit 1; }
git cat-file tag "$object" | python3 -c '
import sys
raw = sys.stdin.buffer.read()
body = raw.split(b"\n\n", 1)[1]
marker = b"\n-----BEGIN PGP SIGNATURE-----\n"
cut = body.find(marker)
sys.stdout.buffer.write(body if cut < 0 else body[:cut + 1])
'
