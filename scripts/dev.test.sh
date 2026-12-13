#!/usr/bin/env bash
# Fixture checks for dev.sh and down.sh. Each case runs in a temp copy of the
# workspace whose repos are plain folders and whose dev commands are fake
# long-running shells that spawn a child, so stopping the whole group is checked.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
FAILURES=0
OUTPUT=""
STATUS=0
WS=""

# Stops anything any case left running before the temp folder goes away. Every
# workspace is stopped, not only the current one: the launch case still has
# alpha running while the stubborn case runs, and a failed check can stop the
# file there.
cleanup() {
  local down
  for down in "$WORK"/*/scripts/down.sh; do
    [[ -x "$down" ]] && { "$down" > /dev/null 2>&1 || true; }
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  FAILURES=$((FAILURES + 1))
}

pass() {
  echo "PASS: $*"
}

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$label"
  else
    fail "$label: expected [$expected] got [$actual]"
    printf '%s\n' "$OUTPUT" >&2
  fi
}

assert_has() {
  local label="$1" needle="$2"
  if [[ "$OUTPUT" == *"$needle"* ]]; then
    pass "$label"
  else
    fail "$label: missing [$needle]"
    printf '%s\n' "$OUTPUT" >&2
  fi
}

assert_lacks() {
  local label="$1" needle="$2"
  if [[ "$OUTPUT" == *"$needle"* ]]; then
    fail "$label: unexpectedly saw [$needle]"
    printf '%s\n' "$OUTPUT" >&2
  else
    pass "$label"
  fi
}

# Tells whether a pid is alive.
#
# @param $1 pid
# @returns 0 when the process exists
alive() {
  kill -0 "$1" 2> /dev/null
}

# Waits up to five seconds for a file to appear, since a dev command starts in the background.
#
# @param $1 file path
# @returns 0 when the file exists in time
wait_for_file() {
  local waited=0
  while [[ ! -s "$1" && "$waited" -lt 50 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ -s "$1" ]]
}

# A dev command that logs its folder, leaves a child running and records both
# pids in the repo folder, then waits like a dev server.
FAKE_DEV='echo "dev from $(basename "$PWD")"; echo $$ > dev.pid; sleep 300 & echo $! > child.pid; wait'

# Copies the scripts into a new temp workspace with three repos: alpha has a
# dev command, beta has none and gamma has one but is not cloned.
#
# @param $1 case name
# @returns the workspace path in WS
new_workspace() {
  WS="$WORK/$1"
  mkdir -p "$WS/scripts" "$WS/repos/alpha" "$WS/repos/beta"
  cp "$SOURCE_DIR/dev.sh" "$SOURCE_DIR/down.sh" "$SOURCE_DIR/config.sh" "$WS/scripts/"
  jq -n --arg dev "$FAKE_DEV" '{repos: [
    {name: "alpha", url: "x", dev: $dev},
    {name: "beta", url: "x"},
    {name: "gamma", url: "x", dev: $dev}
  ]}' > "$WS/workspace.json"
}

# Runs a command in the current workspace, keeping its output and exit code.
run() {
  set +e
  OUTPUT="$(cd "$WS" && "$@" 2>&1)"
  STATUS=$?
  set -e
}

# --- start, skip and log ---
new_workspace launch
run "$WS/scripts/dev.sh"
assert_eq 'dev.sh exits 0' 0 "$STATUS"
assert_has 'dev.sh says it started alpha' "started alpha (pid"
assert_has 'dev.sh prints where the log is' "log: $WS/.scratch/dev/alpha.log"
assert_has 'a repo with no dev command is named as skipped' 'skip    beta (no dev command)'
assert_has 'a repo that is not cloned is named as skipped' 'skip    gamma (not cloned'
if wait_for_file "$WS/repos/alpha/child.pid"; then
  pass 'the dev command runs in the background'
else
  fail 'the dev command runs in the background'
fi
dev_pid="$(cat "$WS/repos/alpha/dev.pid")"
child_pid="$(cat "$WS/repos/alpha/child.pid")"
OUTPUT="$(cat "$WS/.scratch/dev/alpha.log")"
assert_has 'the dev command runs from its repo folder and logs there' 'dev from alpha'
if alive "$dev_pid" && alive "$child_pid"; then
  pass 'the dev command and its child are running'
else
  fail 'the dev command and its child are running'
fi
if [[ -e "$WS/.scratch/dev/beta.log" ]]; then
  fail 'a skipped repo gets no log'
else
  pass 'a skipped repo gets no log'
fi

# --- a second run leaves the running copy alone ---
run "$WS/scripts/dev.sh"
assert_eq 'a second dev.sh exits 0' 0 "$STATUS"
assert_has 'a second run says alpha is already running' 'running alpha'
assert_lacks 'a second run does not start alpha again' 'started alpha'
assert_eq 'the first copy keeps running' "$dev_pid" "$(cat "$WS/repos/alpha/dev.pid")"

# --- down stops the group, children included ---
run "$WS/scripts/down.sh"
assert_eq 'down.sh exits 0' 0 "$STATUS"
assert_has 'down.sh says what it stopped' 'stopped alpha'
if alive "$dev_pid" || alive "$child_pid"; then
  fail 'down.sh stops the dev command and its child'
else
  pass 'down.sh stops the dev command and its child'
fi

run "$WS/scripts/down.sh"
assert_eq 'down.sh with nothing running exits 0' 0 "$STATUS"
assert_has 'down.sh with nothing running says so' 'Nothing running.'

# --- a start after down is a fresh start ---
rm -f "$WS/repos/alpha/dev.pid" "$WS/repos/alpha/child.pid"
run "$WS/scripts/dev.sh"
assert_has 'dev.sh starts again after down.sh' 'started alpha'
wait_for_file "$WS/repos/alpha/child.pid" || true
child_pid="$(cat "$WS/repos/alpha/child.pid")"

# --- a dev command that ignores TERM is still stopped ---
new_workspace stubborn
jq --arg dev 'trap "" TERM; echo $$ > dev.pid; while true; do sleep 1; done' \
  '.repos[0].dev = $dev' "$WS/workspace.json" > "$WS/workspace.tmp"
mv "$WS/workspace.tmp" "$WS/workspace.json"
run "$WS/scripts/dev.sh"
wait_for_file "$WS/repos/alpha/dev.pid" || true
stubborn_pid="$(cat "$WS/repos/alpha/dev.pid")"
run "$WS/scripts/down.sh"
assert_has 'down.sh reports the stubborn repo' 'stopped alpha'
if alive "$stubborn_pid"; then
  fail 'down.sh kills a dev command that ignores TERM'
else
  pass 'down.sh kills a dev command that ignores TERM'
fi

# --- a broken config stops dev.sh, and down.sh does not need the config ---
WS="$WORK/launch"
rm "$WS/workspace.json"
run "$WS/scripts/down.sh"
assert_has 'down.sh stops without a config' 'stopped alpha'
if alive "$child_pid"; then
  fail 'down.sh without a config stops the child'
else
  pass 'down.sh without a config stops the child'
fi
run "$WS/scripts/dev.sh"
assert_eq 'dev.sh fails on a missing config' 1 "$STATUS"
assert_has 'dev.sh names the config problem' 'workspace.json: not found'

echo
if [[ "$FAILURES" -gt 0 ]]; then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All dev launcher checks passed."
