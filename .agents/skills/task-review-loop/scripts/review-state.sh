#!/usr/bin/env bash
# Run at the reviewed repo root. No writes unless the coordinator requests --tree.
set -euo pipefail
export GIT_OPTIONAL_LOCKS=0

fail() { printf 'review-state: %s\n' "$*" >&2; exit 1; }
[[ $# == 0 || ( $# == 1 && $1 == --tree ) ]] || fail 'usage: review-state.sh [--tree]'
root=$(git rev-parse --show-toplevel)
[[ "$root" -ef . ]] || fail 'run at repository root'

# Hash actual bytes without dereferencing untracked symlinks. NUL framing
# also covers tabs, newlines and paths beginning with a dash.
untracked() {
  git ls-files --others --exclude-standard -z |
    while IFS= read -r -d '' path; do
      if [[ -L "$path" ]]; then
        mode=link
        digest=$(readlink "./$path" | git hash-object --stdin)
      elif [[ -f "$path" ]]; then
        mode=file
        if [[ -x "$path" ]]; then mode=exec; fi
        digest=$(git hash-object --no-filters -- "$path")
      else
        fail "cannot fingerprint $path"
      fi
      printf '%s\0%s\0%s\0' "$path" "$mode" "$digest"
    done
}

head_state() {
  local ref
  if ! ref=$(git symbolic-ref -q HEAD); then ref=DETACHED; fi
  printf '%s\0' "$ref"
  if ! git rev-parse --verify --quiet HEAD; then
    [[ "$ref" != DETACHED ]] || fail 'invalid HEAD'
    if git show-ref --verify --quiet "$ref"; then fail 'invalid HEAD'; fi
    printf 'UNBORN\n'
  fi
}

fingerprint() {
  head_state
  git status --porcelain -uall -z | git hash-object --stdin
  git diff --cached --no-ext-diff --no-textconv --binary | git hash-object --stdin
  git diff --no-ext-diff --no-textconv --binary | git hash-object --stdin
  untracked | git hash-object --stdin
}

if [[ $# == 0 ]]; then
  # Bash may clear errexit inside command substitutions.
  state=$(set -e; fingerprint | git hash-object --stdin)
  printf 'STATE=%s\n' "$state"
else
  # Check the parent before creating anything. Never index the temporary index.
  parent=$(CDPATH='' cd -- "${TMPDIR:-/tmp}" && pwd -P)
  case "$parent/" in "$(pwd -P)/"*) fail 'TMPDIR must be outside the repository';; esac
  tmp=$(mktemp -d "$parent/fish996-snap.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  index=$(git rev-parse --git-path index)
  # Preserve the index timestamp so Git still rechecks same-tick rewrites.
  if [[ -f "$index" ]]; then cp -p "$index" "$tmp/index"; fi
  status=$({ head_state; git status --porcelain -uall -z; } | git hash-object --stdin)
  staged=$(git diff --cached --no-ext-diff --no-textconv --binary | git hash-object --stdin)
  export GIT_INDEX_FILE="$tmp/index"
  git add -A
  tree=$(git write-tree)
  printf 'T_CUR=%s STATUS=%s STAGED=%s\n' "$tree" "$status" "$staged"
fi
