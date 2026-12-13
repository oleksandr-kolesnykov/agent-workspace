#!/usr/bin/env bash
# manual-worktree.sh <slug>
#
# Creates the worktree set batch-ralph start creates, one worktree per repo in
# workspace.json, with its copied files, install and envSetup, for working a
# slug by hand in a second window. Nothing is launched. Safe to run again on a
# set that already exists. batch-ralph clean removes it.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

main() {
  local slug="${1:-}"
  if [[ -z "$slug" || $# -ne 1 ]]; then
    printf 'usage: manual-worktree.sh <slug>\n' >&2
    exit 2
  fi
  local dir name repos
  dir="$(cd "$(dirname "$0")" && pwd)"
  ROOT="$(cd "$dir/.." && pwd)"
  source "$dir/ralph-worktree.sh"

  if ! valid_slug "$slug"; then
    printf 'manual-worktree: invalid slug %s\n' "$slug" >&2
    exit 1
  fi
  repos="$(config_repos)"
  prepare_worktree_set "$slug"

  while IFS= read -r name; do
    printf '%s/repos/%s\n' "$(worktree_path "$slug")" "$name"
  done <<< "$repos"
  # Settings are read from the working directory, so a session started elsewhere misses them.
  printf 'Start the session from %s, so the rules and the deny rules apply.\n' "$ROOT"
}

main "$@"; exit $?
