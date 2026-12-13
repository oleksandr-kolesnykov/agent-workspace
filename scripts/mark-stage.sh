#!/usr/bin/env bash
# mark-stage.sh <checkout> <stage> <base>..<head>
#
# Records that a stage finished on every commit of the range, as one empty file
# per commit at <git dir>/stage-markers/<stage>/<commit>. Stage runs and the
# Stop gate read the same files, so nothing outside the repo's git directory
# holds this state and no commit or PR carries it. The common git directory,
# because a worktree and its main checkout share commits: a mark made in one
# has to count in the other.
#
# A rebase changes the hashes, so rebased commits read as unmarked. That is the
# safe way round: they get reviewed again.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

main() {
  local usage='usage: mark-stage.sh <checkout> <stage> <base>..<head>'
  local checkout="${1:?$usage}" stage="${2:?$usage}" range="${3:?$usage}"
  local commits git_dir commit

  # The stage name becomes a directory, so a slash must not walk out of it.
  if [[ ! "$stage" =~ ^[a-z][a-z-]*$ ]]; then
    echo "mark-stage: bad stage name: $stage" >&2
    exit 1
  fi
  # A lone commit would make rev-list walk its whole history and mark all of it.
  if [[ "$range" != ?*..?* ]]; then
    echo "mark-stage: not a <base>..<head> range: $range" >&2
    exit 1
  fi

  commits="$(git -C "$checkout" rev-list "$range")"
  git_dir="$(git -C "$checkout" rev-parse --path-format=absolute --git-common-dir)"
  mkdir -p "$git_dir/stage-markers/$stage"
  for commit in $commits; do
    : > "$git_dir/stage-markers/$stage/$commit"
  done
}

main "$@"; exit $?
