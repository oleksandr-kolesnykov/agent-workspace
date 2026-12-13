#!/usr/bin/env bash
# Fixture checks for afk-ralph.sh. Copies the script into a temp tree so the
# issues directory is the one beside that copy, and swaps in a stub ralph-once
# that records MODEL and the slug. The stub never invokes an agent.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
AFK_SRC="$SOURCE_DIR/afk-ralph.sh"
WORK="$(mktemp -d)"
SLUG="fixture"
TEST_MODEL="fixture-model"
PROMISE='<promise>COMPLETE</promise>'
FAILURES=0

cleanup() {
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

# The lint reads the accepted repo names from workspace.json. The fixture writes
# its own, so the tickets' "Repo: backend" holds whatever the workspace itself lists.
#
# @param $1 the fixture's workspace root
write_sample_config() {
  cat > "$1/workspace.json" << 'EOF'
{
  "protectedBranches": ["main", "master", "staging"],
  "repos": [
    {"name": "backend", "url": "https://github.com/your-org/backend.git"},
    {"name": "frontend", "url": "https://github.com/your-org/frontend.git"}
  ]
}
EOF
}

setup_case() {
  CASE="$WORK/$1"
  mkdir -p "$CASE/scripts" "$CASE/.scratch/$SLUG/issues"
  cp "$AFK_SRC" "$CASE/scripts/afk-ralph.sh"
  cp "$SOURCE_DIR/ralph-ticket-status.sh" "$CASE/scripts/ralph-ticket-status.sh"
  cp "$SOURCE_DIR/ticket-lint.sh" "$SOURCE_DIR/config.sh" "$CASE/scripts/"
  write_sample_config "$CASE"
  cat > "$CASE/scripts/ralph-once.sh" <<EOF
#!/usr/bin/env bash
{
  printf 'model=%s\n' "\${MODEL-}"
  printf 'slug=%s\n' "\${1-}"
} >> "$CASE/calls.log"
if [[ "\${PRINT_COMPLETE:-}" == "1" ]]; then
  printf 'printed_complete=1\n' >> "$CASE/calls.log"
  printf '%s\n' '$PROMISE'
fi
# The first ready ticket ends the iteration with this status, as a real run would.
if [[ -n "\${NEW_STATUS:-}" ]]; then
  for ticket in "$CASE/.scratch/$SLUG/issues/"*.md; do
    if grep -q '^Status: ready-for-agent' "\$ticket"; then
      printf 'Status: %s\n' "\$NEW_STATUS" > "\$ticket"
      break
    fi
  done
fi
EOF
  chmod +x "$CASE/scripts/afk-ralph.sh" "$CASE/scripts/ralph-once.sh"
  MAX_ITER=3
}

write_ticket() {
  local name="$1" status="$2" blocked_by="${3:-None}"
  cat > "$CASE/.scratch/$SLUG/issues/$name" <<EOF
# ${name}

Status: ${status}

Repo: backend

**Blocked by:** ${blocked_by}

**Verification:** Run tests

- [ ] Done
EOF
}

write_raw_ticket() {
  local name="$1" body="$2"
  printf '%s\n' "$body" > "$CASE/.scratch/$SLUG/issues/$name"
}

run_afk() {
  local complete="${1:-}" new_status="${2:-}"
  set +e
  OUTPUT="$(
    PRINT_COMPLETE="$complete" \
      NEW_STATUS="$new_status" \
      MODEL="$TEST_MODEL" \
      "$CASE/scripts/afk-ralph.sh" "$SLUG" "$MAX_ITER" 2>&1
  )"
  CODE=$?
  set -e
}

call_count() {
  if [[ ! -f "$CASE/calls.log" ]]; then
    printf '0'
    return 0
  fi
  grep -c '^slug=' "$CASE/calls.log" || true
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

assert_not_called() {
  local label="$1" count
  count="$(call_count)"
  if [[ "$count" == "0" ]]; then
    pass "$label did not call ralph-once"
  else
    fail "$label called ralph-once $count time(s)"
    cat "$CASE/calls.log" >&2
  fi
}

assert_called_with_env() {
  local label="$1" count log
  count="$(call_count)"
  if [[ "$count" == "0" ]]; then
    fail "$label did not call ralph-once"
    printf '%s\n' "$OUTPUT" >&2
    return 0
  fi
  log="$(cat "$CASE/calls.log")"
  if [[ "$log" == *"model=${TEST_MODEL}"* && "$log" == *"slug=${SLUG}"* ]]; then
    pass "$label passed MODEL and slug ($count call(s))"
  else
    fail "$label env log: $log"
  fi
}

expect_stop() {
  local label="$1" needle="$2"
  run_afk 1
  assert_not_called "$label"
  assert_lacks "$label prints no promise" "$PROMISE"
  assert_lacks "$label prints no success line" "All ready tickets done"
  if [[ "$CODE" -eq 0 ]]; then
    fail "$label exited 0"
    printf '%s\n' "$OUTPUT" >&2
  else
    pass "$label exited $CODE"
  fi
  assert_has "$label names the ticket" "$needle"
}

# A ticket waiting on a person or a dependency does not stop the slug: the
# later ready ticket still runs.
for status in ready-for-human needs-info needs-triage deferred blocked; do
  setup_case "waiting-$status"
  write_ticket "01-done.md" "done"
  write_ticket "02-waiting.md" "$status"
  write_ticket "03-later.md" "ready-for-agent"
  MAX_ITER=1
  run_afk "" "done"
  assert_eq "lowest $status still calls ralph-once" "1" "$(call_count)"
  assert_lacks "lowest $status is not a stop" "afk-ralph: stopping"
done

# With only a waiting ticket left, the promise is not success and names it.
setup_case "only-waiting"
write_ticket "01-skip.md" "wontfix"
write_ticket "02-waiting.md" "ready-for-human"
run_afk 1
assert_has "only waiting names the ticket" "02-waiting.md is still ready-for-human"
if [[ "$CODE" -eq 0 ]]; then
  fail "only waiting exited 0"
else
  pass "only waiting exited $CODE"
fi

# Any blocked-by-agent ticket stops the slug, including when an earlier ticket is ready.
setup_case "blocked-by-agent-after-ready"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "03-later-block.md" "blocked-by-agent"
write_ticket "02-block.md" "blocked-by-agent"
expect_stop "blocked-by-agent among ready" "blocked-by-agent: 02-block.md, 03-later-block.md"

setup_case "blocked-by-agent-only"
write_ticket "01-done.md" "done"
write_ticket "02-blocked.md" "blocked-by-agent"
expect_stop "blocked-by-agent ticket" "blocked-by-agent: 02-blocked.md"

# 10 sorts after 9 in the stop sentence. A name sort would list 10 first.
setup_case "numeric-order"
write_ticket "10-agent.md" "blocked-by-agent"
write_ticket "9-agent.md" "blocked-by-agent"
expect_stop "numeric order" "blocked-by-agent: 9-agent.md, 10-agent.md"

setup_case "missing-status"
write_raw_ticket "01-blank.md" "# no status line"
write_ticket "02-agent.md" "ready-for-agent"
expect_stop "missing status" "ticket-lint: 01-blank.md: no Status line"

# The lint runs before the loop, whichever ticket is broken.
setup_case "lint-failure"
write_ticket "01-agent.md" "ready-for-agent"
write_raw_ticket "02-no-repo.md" "$(grep -v '^Repo:' "$CASE/.scratch/$SLUG/issues/01-agent.md")"
expect_stop "lint failure" "ticket-lint: 02-no-repo.md: no Repo line"
assert_lacks "lint failure starts no loop" "Starting AFK Ralph"

# Lowest open ticket is ready-for-agent, so the loop still shells out.
# A later human ticket must not skip that call.
setup_case "calls-ralph-once"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-human.md" "ready-for-human"
MAX_ITER=1
run_afk ""
assert_called_with_env "ready-for-agent"
assert_eq "ready-for-agent call count" "1" "$(call_count)"
assert_lacks "ready-for-agent prints no promise" "$PROMISE"
if [[ "$CODE" -eq 0 ]]; then
  fail "ready-for-agent exited 0 without the promise"
else
  pass "ready-for-agent exited $CODE"
fi

# The loop keeps calling until the cap while each iteration finishes a ticket.
setup_case "loops-until-cap"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-agent.md" "ready-for-agent"
write_ticket "03-agent.md" "ready-for-agent"
MAX_ITER=2
run_afk "" "done"
assert_called_with_env "iteration cap"
assert_eq "iteration cap call count" "2" "$(call_count)"
assert_has "iteration cap message" "Hit iteration cap (2) without COMPLETE"
if [[ "$CODE" -eq 0 ]]; then
  fail "iteration cap exited 0"
else
  pass "iteration cap exited $CODE"
fi

# An iteration that changes nothing stops at once: a rerun hits the same wall.
setup_case "no-progress"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-agent.md" "ready-for-agent"
MAX_ITER=5
run_afk ""
assert_eq "no progress call count" "1" "$(call_count)"
assert_has "no progress names the ticket" "afk-ralph: stopping; 01-agent.md is still next after iteration 1"
assert_lacks "no progress prints no cap message" "Hit iteration cap"
assert_lacks "no progress prints no success line" "All ready tickets done"
if [[ "$CODE" -eq 0 ]]; then
  fail "no progress exited 0"
else
  pass "no progress exited $CODE"
fi

# The same stop follows the pick, not the lowest ready number.
setup_case "no-progress-after-blocker"
write_ticket "01-waits.md" "ready-for-agent" "02 - Second"
write_ticket "02-second.md" "ready-for-agent"
MAX_ITER=5
run_afk ""
assert_has "no progress names the picked ticket" "02-second.md is still next"

# Finishing a ticket is progress, so the loop moves on to the next one.
setup_case "progress"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-agent.md" "ready-for-agent"
MAX_ITER=2
run_afk "" "done"
assert_eq "progress call count" "2" "$(call_count)"
assert_lacks "progress does not stop early" "is still next"

# A ticket the agent blocks is reported as blocked-by-agent, not as no progress,
# and the next ready ticket does not run.
setup_case "blocked-in-iteration"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-agent.md" "ready-for-agent"
MAX_ITER=5
run_afk "" "blocked-by-agent"
assert_eq "blocked in iteration call count" "1" "$(call_count)"
assert_has "blocked in iteration names the ticket" "blocked-by-agent: 01-agent.md"
assert_lacks "blocked in iteration is not no progress" "is still next"

# All terminal tickets still complete when ralph-once prints the promise.
setup_case "all-done"
write_ticket "01-done.md" "done"
write_ticket "02-also.md" "done"
run_afk 1
assert_called_with_env "all done"
assert_eq "all done call count" "1" "$(call_count)"
assert_eq "all done exit" "0" "$CODE"
assert_has "all done success line" "All ready tickets done"
if [[ -f "$CASE/calls.log" ]] && grep -q 'printed_complete=1' "$CASE/calls.log"; then
  pass "all done ran the complete promise"
else
  fail "all done did not print the promise from ralph-once"
fi

setup_case "done-and-wontfix"
write_ticket "01-done.md" "done"
write_ticket "02-skip.md" "wontfix"
run_afk 1
assert_eq "done and wontfix exit" "0" "$CODE"
assert_has "done and wontfix success line" "All ready tickets done"
assert_called_with_env "done and wontfix"

# Terminal tickets do not invent the promise. A silent stub hits the cap.
setup_case "all-done-silent"
write_ticket "01-done.md" "done"
MAX_ITER=2
run_afk ""
assert_eq "silent all-done call count" "2" "$(call_count)"
assert_lacks "silent all-done prints no promise" "$PROMISE"
assert_lacks "silent all-done prints no success line" "All ready tickets done"
if [[ "$CODE" -eq 0 ]]; then
  fail "silent all-done exited 0"
else
  pass "silent all-done exited $CODE"
fi

# The promise is not success while any ticket is still unfinished.
setup_case "false-complete"
write_ticket "01-agent.md" "ready-for-agent"
write_ticket "02-human.md" "ready-for-human"
MAX_ITER=4
run_afk 1
assert_eq "false complete call count" "1" "$(call_count)"
assert_lacks "false complete prints no success line" "All ready tickets done"
assert_has "false complete names the open ticket" "01-agent.md is still ready-for-agent"
if [[ "$CODE" -eq 0 ]]; then
  fail "false complete exited 0"
  printf '%s\n' "$OUTPUT" >&2
else
  pass "false complete exited $CODE"
fi

# A batch started from a terminal keeps that terminal with stderr on the log, and
# status reads its stage lines from that log. script gives the run a terminal.
# Linux ships util-linux script, which takes the command through -c; macOS ships
# BSD script, which has no -c and takes the command after the file.
setup_case "terminal-log"
write_ticket "01-agent.md" "ready-for-agent"
TERMINAL_COMMAND=": > /dev/tty && touch '$CASE/has-terminal'; PRINT_COMPLETE=1 NEW_STATUS=done '$CASE/scripts/afk-ralph.sh' '$SLUG' 3 >> '$CASE/run.log' 2>&1"
if script -q -c true /dev/null < /dev/null > /dev/null 2>&1; then
  script -q -c "$TERMINAL_COMMAND" /dev/null < /dev/null > /dev/null 2>&1 || true
else
  script -q /dev/null bash -c "$TERMINAL_COMMAND" < /dev/null > /dev/null 2>&1 || true
fi
if [[ ! -f "$CASE/has-terminal" ]]; then
  fail "script gave the run no terminal, so this fixture proves nothing"
elif grep -qF "$PROMISE" "$CASE/run.log"; then
  pass "a run with a terminal still writes the iteration to its log"
else
  fail "the iteration went to the terminal, not the log"
  cat "$CASE/run.log" >&2
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
