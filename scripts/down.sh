#!/usr/bin/env bash
#
# down.sh - stop every dev command that ./scripts/dev.sh started.
#
# Reads the pid files dev.sh left under .scratch/dev/ rather than the config,
# so a repo removed from workspace.json since its start is still stopped. Each
# repo's whole process group is stopped, children included. Nothing running is
# not an error.
#
# Usage:
#   ./scripts/down.sh
#
set -uo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPTS_DIR")"
RUN_DIR="$ROOT/.scratch/dev"

# Seconds a dev command gets to exit on TERM before it is killed.
GRACE_SECONDS=5

# Asks a process group to exit, then kills what is left after the grace time,
# so a dev server that ignores TERM does not keep its port.
#
# @param $1 process group id
stop_group() {
  local group="$1" waited=0
  kill -TERM -- "-$group" 2> /dev/null || return 0
  while kill -0 -- "-$group" 2> /dev/null && [[ "$waited" -lt $((GRACE_SECONDS * 10)) ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  kill -KILL -- "-$group" 2> /dev/null || true
}

shopt -s nullglob
pid_files=("$RUN_DIR"/*.pid)
shopt -u nullglob

STOPPED=0
# The + form keeps an empty list from tripping set -u on the bash 3.2 macOS ships.
for pid_file in ${pid_files[@]+"${pid_files[@]}"}; do
  name="$(basename "$pid_file" .pid)"
  group="$(cat "$pid_file")"
  if [[ "$group" =~ ^[0-9]+$ ]] && kill -0 -- "-$group" 2> /dev/null; then
    stop_group "$group"
    echo "stopped $name (pid $group)"
    STOPPED=$((STOPPED + 1))
  fi
  rm -f "$pid_file"
done

if [[ "$STOPPED" -eq 0 ]]; then
  echo "Nothing running."
fi
