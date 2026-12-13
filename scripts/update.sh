#!/usr/bin/env bash
#
# update.sh - pull every clone named in workspace.json and report each result.
#
# Each repo goes to its baseBranch, or the remote's default branch when that is
# empty, and is fast-forwarded. A repo that cannot be switched or fast-forwarded
# (uncommitted changes, diverged history) is skipped with a reason, so local work
# is never clobbered. The other repos continue regardless.
#
# Usage:
#   ./scripts/update.sh
#
set -uo pipefail  # NOT -e: one bad repo must not abort the loop

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPTS_DIR")"
CONFIG_READER="$SCRIPTS_DIR/config.sh"

# Picks the branch a clone follows: the config's baseBranch first, so a repo
# whose pull requests go to a non-default branch stays current with it.
#
# @param $1 repo name
# @param $2 clone path
# @returns the branch name on stdout, empty when none can be found
branch_for() {
  local name="$1" clone="$2" branch
  branch="$("$CONFIG_READER" field "$name" baseBranch)" || return 1
  if [[ -z "$branch" ]]; then
    branch="$(git -C "$clone" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2> /dev/null)"
    branch="${branch#origin/}"
  fi
  if [[ -z "$branch" ]]; then
    branch="$(git -C "$clone" branch --show-current)"
  fi
  printf '%s' "$branch"
}

names="$("$CONFIG_READER" repos)" || exit 1
if [[ -z "$names" ]]; then
  echo "workspace.json lists no repos."
  exit 0
fi

SKIPPED=0
while IFS= read -r name; do
  path="repos/$name"
  clone="$ROOT/$path"
  if [[ ! -d "$clone/.git" ]]; then
    echo "SKIP $path: not cloned, run ./scripts/setup.sh"
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  branch="$(branch_for "$name" "$clone")" || exit 1
  if [[ -z "$branch" ]]; then
    echo "SKIP $path: no branch to follow, set baseBranch in workspace.json"
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  if ! git -C "$clone" checkout --quiet "$branch" 2> /dev/null; then
    echo "SKIP $path: could not switch to $branch (uncommitted changes?)"
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  if ! output="$(git -C "$clone" pull --ff-only --quiet 2>&1)"; then
    echo "SKIP $path: $branch is not a fast-forward, resolve it by hand"
    [[ -n "$output" ]] && printf '%s\n' "$output" | sed 's/^/     /'
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  echo "ok   $path ($branch)"
done <<< "$names"

if [[ "$SKIPPED" -gt 0 ]]; then
  echo
  echo "$SKIPPED repo(s) skipped."
  exit 1
fi
