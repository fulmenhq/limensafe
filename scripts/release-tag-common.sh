#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from 3leaps/gonimbus at d883b890e3efb5ba0dc7254dcfa4f4779a1bbeed.
# Shared signed-tag ceremony guards. Private key material stays outside the repo.
set -euo pipefail

for _limensafe_git_var in $(compgen -e); do
    case "$_limensafe_git_var" in
        GIT_COMMITTER_NAME | GIT_COMMITTER_EMAIL | GIT_AUTHOR_NAME | GIT_AUTHOR_EMAIL) ;;
        GIT_*) unset "$_limensafe_git_var" ;;
    esac
done
unset _limensafe_git_var
export GIT_NO_REPLACE_OBJECTS=1

tag_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

tag_die() { echo "error: $*" >&2; return 1; }

tag_origin() {
    case "$(git config --get remote.origin.url)" in
        https://github.com/fulmenhq/limensafe | https://github.com/fulmenhq/limensafe.git) ;;
        *) tag_die 'origin must be canonical HTTPS https://github.com/fulmenhq/limensafe' ;;
    esac
}

tag_version() {
    [[ -z "${RELEASE_TAG+x}" ]] || tag_die 'RELEASE_TAG is forbidden; use LIMENSAFE_RELEASE_TAG'
    [[ "${LIMENSAFE_RELEASE_TAG:-}" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
        tag_die 'canonical LIMENSAFE_RELEASE_TAG required'
    [[ "$LIMENSAFE_RELEASE_TAG" == "v$(cat "$tag_root/VERSION")" ]] ||
        tag_die 'release tag must match VERSION'
}

tag_checkout() {
    tag_origin || return 1
    git fetch --quiet --no-tags origin '+refs/heads/main:refs/remotes/origin/main' || return 1
    [[ "$(git symbolic-ref --quiet --short HEAD || true)" == main ]] || tag_die 'release tag creation requires main'
    [[ -z "$(git status --porcelain --untracked-files=all)" ]] || tag_die 'clean checkout required'
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse refs/remotes/origin/main)" ]] || tag_die 'HEAD must match origin/main'
}

tag_remote_absent() {
    local refs
    refs="$(git ls-remote --tags origin "refs/tags/$LIMENSAFE_RELEASE_TAG" 2>&1)" || {
        tag_die 'could not query remote tag'
        return 1
    }
    [[ -z "$refs" ]] || tag_die 'remote tag already exists'
}

tag_committed_blob() {
    local path="$1" output="$2" mode
    mode="$(git ls-tree HEAD -- "$path" | awk '{print $1}')"
    [[ "$mode" == 100644 || "$mode" == 100755 ]] || {
        tag_die "committed $path required"
        return 1
    }
    git cat-file blob "HEAD:$path" > "$output"
    [[ -s "$output" ]] || tag_die "committed $path is empty"
}

tag_identity() {
    local expected mode pattern name="${LIMENSAFE_TAGGER_NAME:-}" email="${LIMENSAFE_TAGGER_EMAIL:-}"
    mode="$(git ls-tree HEAD -- config/release/tagger-identity.txt | awk '{print $1}')"
    [[ "$mode" == 100644 || "$mode" == 100755 ]] || {
        tag_die 'committed tagger identity required'
        return 1
    }
    expected="$(git cat-file blob HEAD:config/release/tagger-identity.txt)"
    pattern='^[^<>[:cntrl:]]+ <[^<>[:space:]@]+@[^<>[:space:]@]+>$'
    [[ "$expected" =~ $pattern ]] || {
        tag_die 'committed tagger identity malformed'
        return 1
    }
    [[ "$name" != *$'\n'* && "$name" != *$'\r'* && "$name" != *'<'* && "$name" != *'>'* &&
        "$email" != *$'\n'* && "$email" != *$'\r'* && "$email" != *'<'* && "$email" != *'>'* ]] || {
        tag_die 'tagger identity contains prohibited characters'
        return 1
    }
    [[ "$name <$email>" == "$expected" ]] ||
        tag_die 'tagger identity must equal the committed identity'
}

tag_selector() {
    local selector mode
    mode="$(git ls-tree HEAD -- config/release/signing-subkey.txt | awk '{print $1}')"
    [[ "$mode" == 100644 || "$mode" == 100755 ]] || {
        tag_die 'committed signing subkey required'
        return 1
    }
    selector="$(git cat-file blob HEAD:config/release/signing-subkey.txt)"
    [[ "$selector" =~ ^[0-9A-F]{40}!$ ]] || {
        tag_die 'committed signing subkey malformed'
        return 1
    }
    [[ "${LIMENSAFE_PGP_KEY_ID:-}" == "$selector" ]] ||
        tag_die 'LIMENSAFE_PGP_KEY_ID must equal committed signing subkey'
}

tag_gpg_home() {
    local home="${LIMENSAFE_GPG_HOMEDIR:-}" mode
    [[ "$home" == /* && -d "$home" && ! -L "$home" ]] || {
        tag_die 'absolute isolated LIMENSAFE_GPG_HOMEDIR required'
        return 1
    }
    [[ "$(cd "$home" && pwd -P)" != "$(gpgconf --list-dirs homedir)" ]] || {
        tag_die 'default GPG home is forbidden'
        return 1
    }
    mode="$(python3 - "$home" <<'PY'
import os
import stat
import sys
print(format(stat.S_IMODE(os.stat(sys.argv[1]).st_mode), 'o'))
PY
)"
    [[ "$mode" == 700 ]] || tag_die 'GPG home must be mode 0700'
}

tag_message_file() {
    local directory="${LIMENSAFE_TAG_MESSAGE_DIR:-}" file
    [[ "$directory" == /* && -d "$directory" && ! -L "$directory" && "${directory%/}" == */"$LIMENSAFE_RELEASE_TAG" ]] || {
        tag_die 'external tag message directory ending in release tag required'
        return 1
    }
    case "$(cd "$directory" && pwd -P)" in "$tag_root" | "$tag_root"/*)
        tag_die 'tag message directory must be outside the repository'
        return 1
        ;;
    esac
    file="${directory%/}/${LIMENSAFE_RELEASE_TAG}.txt"
    [[ -f "$file" && ! -L "$file" ]] || file="${directory%/}/message.txt"
    [[ -f "$file" && ! -L "$file" && -s "$file" ]] || {
        tag_die 'complete external tag message required'
        return 1
    }
    python3 -I -B "$tag_root/scripts/release-prepare-tag-message.py" --validate-message "$file" "Release ${LIMENSAFE_RELEASE_TAG#v}" || return 1
    printf '%s\n' "$file"
}

tag_verify_local() {
    local object expected
    object="$(git rev-parse "refs/tags/$LIMENSAFE_RELEASE_TAG" 2>/dev/null)" || {
        tag_die 'local tag is absent'
        return 1
    }
    [[ "$(git cat-file -t "$object")" == tag ]] || {
        tag_die 'annotated tag required'
        return 1
    }
    [[ "$(git rev-parse "$object^{}")" == "$(git rev-parse HEAD)" ]] || {
        tag_die 'tag must target HEAD'
        return 1
    }
    expected="$(tag_message_file)" || return 1
    "$tag_root/scripts/release-tag-body.sh" "$object" | cmp -s "$expected" - || {
        tag_die 'tag message differs from the prepared external message'
        return 1
    }
    LIMENSAFE_RELEASE_TAG="$LIMENSAFE_RELEASE_TAG" \
        LIMENSAFE_DECERNOR_BIN="${LIMENSAFE_DECERNOR_BIN:-}" \
        "$tag_root/scripts/verify-pinned-tag.sh"
}
