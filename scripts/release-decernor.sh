#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b89.
# Source this file to resolve the release checker once per invocation.
# Release verification reads stored Git objects, never caller-supplied object
# replacement or alternate object-store settings.
for _limensafe_git_var in $(compgen -e); do
    case "$_limensafe_git_var" in
        GIT_COMMITTER_NAME | GIT_COMMITTER_EMAIL | GIT_AUTHOR_NAME | GIT_AUTHOR_EMAIL) ;;
        GIT_*) unset "$_limensafe_git_var" ;;
    esac
done
unset _limensafe_git_var
export GIT_NO_REPLACE_OBJECTS=1

resolve_release_decernor() {
    local candidate short extended version

    [[ "${1:-ceremony}" == ceremony ]] || {
        echo 'error: only ceremony mode is supported for the release checker' >&2
        return 1
    }
    [[ -n "${LIMENSAFE_DECERNOR_BIN:-}" ]] || {
        echo 'error: LIMENSAFE_DECERNOR_BIN is required for release verification' >&2
        return 1
    }

    candidate="$LIMENSAFE_DECERNOR_BIN"
    [[ "$candidate" == /* && -f "$candidate" && ! -L "$candidate" && -x "$candidate" ]] || {
        echo 'error: Decernor must be an absolute executable regular file' >&2
        return 1
    }

    short="$("$candidate" version)" || return 1
    extended="$("$candidate" version -e)" || return 1
    [[ "$short" =~ ^decernor\ ([0-9]+\.[0-9]+\.[0-9]+)$ ]] || {
        echo 'error: Decernor identity/version mismatch' >&2
        return 1
    }
    version="${BASH_REMATCH[1]}"

    python3 - "$version" "$extended" <<'PY' || return 1
import re
import sys

version, extended = sys.argv[1:]
lines = extended.splitlines()
labels = ('Commit', 'Build Date', 'Go Version', 'Gofulmen', 'Crucible')
if len(lines) != 6:
    raise SystemExit('error: invalid Decernor extended identity')
if not re.fullmatch(r'Version:\s+' + re.escape(version), lines[0]):
    raise SystemExit('error: invalid Decernor extended identity')
if any(
    not re.fullmatch(label + r':\s+\S.*', line)
    for label, line in zip(labels, lines[1:])
):
    raise SystemExit('error: invalid Decernor extended identity')
if tuple(map(int, version.split('.'))) < (0, 1, 9):
    raise SystemExit('error: Decernor >= 0.1.9 required')
PY

    RELEASE_DECERNOR_BIN="$candidate"
}
