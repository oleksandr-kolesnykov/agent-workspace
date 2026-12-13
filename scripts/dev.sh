#!/usr/bin/env bash
#
# dev.sh - start the dev command of every repo in workspace.json, in the background.
#
# Each repo's dev command runs from its own folder, and its output goes to
# .scratch/dev/<repo>.log, so the agent can read why a request failed. A repo
# without a dev command is skipped. A repo still running from an earlier start
# is left alone. If a repo needs something up first, put it in its dev command.
# Stop everything with ./scripts/down.sh.
#
# Usage:
#   ./scripts/dev.sh
#
set -uo pipefail  # NOT -e: one repo that fails to start must not stop the others

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPTS_DIR")"
CONFIG_READER="$SCRIPTS_DIR/config.sh"
RUN_DIR="$ROOT/.scratch/dev"

# Job control puts each background start in its own process group, so down.sh
# can stop the dev command together with every child it spawned.
set -m

# Tells whether an earlier start of a repo is still running, so a second run
# does not start a second copy that fights the first one for its port.
#
# @param $1 pid file of the repo
# @returns 0 when any process of the recorded group is alive
is_running() {
  local pid_file="$1" group
  [[ -f "$pid_file" ]] || return 1
  group="$(cat "$pid_file")"
  [[ "$group" =~ ^[0-9]+$ ]] || return 1
  kill -0 -- "-$group" 2> /dev/null
}

# Read the whole list first: a broken config stops the launcher before any start.
names="$("$CONFIG_READER" repos)" || exit 1
if [[ -z "$names" ]]; then
  echo "workspace.json lists no repos."
  exit 0
fi

mkdir -p "$RUN_DIR"
while IFS= read -r name; do
  command="$("$CONFIG_READER" field "$name" dev)" || exit 1
  if [[ -z "$command" ]]; then
    echo "skip    $name (no dev command)"
    continue
  fi
  clone="$ROOT/repos/$name"
  if [[ ! -d "$clone" ]]; then
    echo "skip    $name (not cloned, run ./scripts/setup.sh)"
    continue
  fi
  pid_file="$RUN_DIR/$name.pid"
  log="$RUN_DIR/$name.log"
  if is_running "$pid_file"; then
    echo "running $name (pid $(cat "$pid_file"), already started), log: $log"
    continue
  fi
  # nohup keeps the repo running after the terminal that started it closes.
  (cd "$clone" && exec nohup bash -c "$command") > "$log" 2>&1 < /dev/null &
  echo "$!" > "$pid_file"
  echo "started $name (pid $!), log: $log"
done <<< "$names"

echo
echo "Stop everything with ./scripts/down.sh"
