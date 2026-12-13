#!/usr/bin/env bash
# Fixture checks for the ticket pick in ralph-ticket-status.sh, and for what
# ralph-once and afk-ralph do with it. A stub claude records each session, so
# no agent runs.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
SLUG="fixture"
PROMISE='<promise>COMPLETE</promise>'
FAILURES=0

source "$SOURCE_DIR/ralph-ticket-status.sh"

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

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$label"
  else
    fail "$label: expected [$expected] got [$actual]"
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

new_issues() {
  ISSUES="$WORK/$1/.scratch/$SLUG/issues"
  mkdir -p "$ISSUES"
}

write_ticket() {
  local name="$1" status="$2" blocked_by="${3:-**Blocked by:** None}" repo="${4:-backend}"
  printf '# %s\n\nStatus: %s\n\nRepo: %s\n\n%s\n\n**Verification:** Run tests\n\n- [ ] Done\n' \
    "$name" "$status" "$repo" "$blocked_by" > "$ISSUES/$name"
}

picked() {
  basename "$(next_ticket "$ISSUES")" 2>/dev/null || true
}

# --- blockers_of ---

new_issues "blockers"
TICKET_FILE="$ISSUES/ticket.md"

blockers() {
  printf '%s\n' "$1" > "$TICKET_FILE"
  blockers_of "$TICKET_FILE" | tr '\n' ' '
}

assert_eq "bold line" "3 " "$(blockers '**Blocked by:** 03 - Ralph finishes a ticket headless')"
assert_eq "plain line" "3 " "$(blockers 'Blocked by: 03 - Ralph finishes a ticket headless')"
assert_eq "two blockers" "13 25 " "$(blockers '**Blocked by:** 13 - Stage runner in Ralph, 25 - Pipeline smoke run')"
assert_eq "commas in titles" "6 8 23 " \
  "$(blockers '**Blocked by:** 06 - Frontend ESLint, structure check and baseline, 08 - Backend ESLint, Prettier, day-1 check and baseline, 23 - Ralph hardening')"
assert_eq "a number in a title is not a blocker" "4 " "$(blockers '**Blocked by:** 04 - Steps 1, 2 and 3, then 5 - 6 more')"
assert_eq "leading zeros are not octal" "8 9 " "$(blockers '**Blocked by:** 08 - Eight, 09 - Nine')"
assert_eq "no blockers" "" "$(blockers '**Blocked by:** None. Can start immediately.')"
assert_eq "empty value" "" "$(blockers 'Blocked by:')"
assert_eq "no line at all" "" "$(blockers 'No such line')"
assert_eq "a mention in prose is not the line" "" "$(blockers 'The `Blocked by: 12 - Other` value in prose')"
assert_eq "windows line ending" "3 " "$(blockers "$(printf '**Blocked by:** 03 - Title\r')")"

# --- next_ticket ---

new_issues "lowest"
write_ticket "02-second.md" "ready-for-agent"
write_ticket "01-first.md" "ready-for-agent"
assert_eq "lowest ready ticket" "01-first.md" "$(picked)"
assert_eq "picks a full path" "$ISSUES/01-first.md" "$(next_ticket "$ISSUES")"

new_issues "numeric"
write_ticket "10-ten.md" "ready-for-agent"
write_ticket "9-nine.md" "ready-for-agent"
assert_eq "9 comes before 10" "9-nine.md" "$(picked)"

new_issues "other-statuses"
write_ticket "01-done.md" "done"
write_ticket "02-human.md" "ready-for-human"
write_ticket "03-blocked.md" "blocked"
write_ticket "04-agent-blocked.md" "blocked-by-agent"
write_ticket "05-agent.md" "ready-for-agent"
assert_eq "skips tickets that are not ready" "05-agent.md" "$(picked)"

new_issues "unfinished-blocker"
write_ticket "01-waits.md" "ready-for-agent" "**Blocked by:** 03 - Later"
write_ticket "02-free.md" "ready-for-agent"
write_ticket "03-later.md" "ready-for-agent"
assert_eq "skips a ticket with an open blocker" "02-free.md" "$(picked)"

new_issues "finished-blockers"
write_ticket "01-done.md" "done"
write_ticket "02-skip.md" "wontfix"
write_ticket "03-next.md" "ready-for-agent" "**Blocked by:** 01 - Done, 02 - Skip"
assert_eq "done and wontfix release a ticket" "03-next.md" "$(picked)"

new_issues "one-open-of-two"
write_ticket "01-done.md" "done"
write_ticket "02-human.md" "ready-for-human"
write_ticket "03-next.md" "ready-for-agent" "**Blocked by:** 01 - Done, 02 - Human"
assert_eq "one open blocker holds a ticket" "" "$(picked)"

new_issues "comma-title-blocker"
write_ticket "01-open.md" "ready-for-human"
write_ticket "02-next.md" "ready-for-agent" "**Blocked by:** 03 - Tests, 1 of many"
write_ticket "03-tests.md" "done"
assert_eq "a comma in a title invents no blocker" "02-next.md" "$(picked)"

new_issues "missing-blocker"
write_ticket "02-next.md" "ready-for-agent" "**Blocked by:** 01 - Gone"
assert_eq "a missing blocker holds a ticket" "" "$(picked)"

new_issues "self-blocker"
write_ticket "01-self.md" "ready-for-agent" "**Blocked by:** 01 - Self"
assert_eq "a ticket cannot release itself" "" "$(picked)"

new_issues "padded-blocker"
write_ticket "8-done.md" "done"
write_ticket "9-next.md" "ready-for-agent" "**Blocked by:** 08 - Done"
assert_eq "blocker numbers compare as numbers" "9-next.md" "$(picked)"

new_issues "empty"
assert_eq "an empty directory picks nothing" "" "$(picked)"

# --- what ralph-once and afk-ralph do with the pick ---

STUB_BIN="$WORK/bin"
STUB_LOG="$WORK/claude.log"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" << EOF
#!/usr/bin/env bash
printf 'claude\n' >> "$STUB_LOG"
EOF
chmod +x "$STUB_BIN/claude"

# The runners read the repo names from workspace.json. The fixture writes its
# own, so the tickets' backend and frontend hold whatever the workspace itself lists.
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

new_root() {
  ROOT_DIR="$WORK/$1"
  ISSUES="$ROOT_DIR/.scratch/$SLUG/issues"
  mkdir -p "$ROOT_DIR/scripts" "$ISSUES"
  cp "$SOURCE_DIR/ralph-once.sh" "$SOURCE_DIR/afk-ralph.sh" "$SOURCE_DIR/ralph-ticket-status.sh" \
    "$SOURCE_DIR/ralph-worktree.sh" "$SOURCE_DIR/ticket-lint.sh" "$SOURCE_DIR/config.sh" "$ROOT_DIR/scripts/"
  write_sample_config "$ROOT_DIR"
  : > "$STUB_LOG"
}

run_script() {
  local script="$1"
  shift
  set +e
  OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$ROOT_DIR/scripts/$script" "$@" 2>&1)"
  CODE=$?
  set -e
}

claude_runs() {
  grep -c '^claude$' "$STUB_LOG" || true
}

new_root "prompt"
write_ticket "01-waits.md" "ready-for-agent" "**Blocked by:** 02 - Free"
write_ticket "02-free.md" "ready-for-agent"
set +e
OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_eq "prompt exit" "0" "$CODE"
assert_has "prompt receives the picked path" "Your ticket is $ISSUES/02-free.md."
assert_has "prompt says not to pick" "do not look for another ticket"
# The runner prints the promise itself: a stage that knew the word could end the loop early.
assert_lacks "prompt never mentions the promise" "promise"
assert_lacks "prompt names no other ticket" "01-waits.md"
assert_has "prompt takes the repo from the Repo line" "The target repo is repos/backend, from the ticket's Repo line."

OUTPUT="$(cat "$SOURCE_DIR/../.claude/agents/implementer.md")"
assert_has "implementer names both Verification forms" 'either the inline **Verification:** line or the ## Verification heading'

new_root "prompt-workspace"
write_ticket "01-scripts.md" "ready-for-agent" "" "workspace"
set +e
OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_eq "workspace prompt exit" "0" "$CODE"
assert_has "workspace is not under repos/" "The target repo is workspace, from the ticket's Repo line."

# The text points at the backend, and only the Repo line counts.
new_root "prompt-ignores-the-text"
write_ticket "01-text.md" "ready-for-agent" "" "frontend"
printf 'This ticket changes repos/backend.\n' >> "$ISSUES/01-text.md"
set +e
OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_has "the Repo line beats the ticket's text" "The target repo is repos/frontend,"

new_root "nothing-runnable"
write_ticket "01-human.md" "ready-for-human"
write_ticket "02-waits.md" "ready-for-agent" "**Blocked by:** 01 - Human"
run_script ralph-once.sh "$SLUG"
assert_eq "nothing runnable exit" "0" "$CODE"
assert_has "nothing runnable prints the promise" "$PROMISE"
assert_eq "nothing runnable starts no session" "0" "$(claude_runs)"

# Status is ready-for-agent, so only the promise check can stop this loop.
new_root "afk-rejects-a-stuck-promise"
write_ticket "01-waits.md" "ready-for-agent" "**Blocked by:** 02 - Open"
write_ticket "02-open.md" "ready-for-human"
run_script afk-ralph.sh "$SLUG" 3
assert_eq "stuck promise exit" "1" "$CODE"
assert_has "stuck promise names the ticket" "not exiting successfully; 01-waits.md is still ready-for-agent"
assert_lacks "stuck promise prints no success line" "All ready tickets done"
assert_eq "stuck promise starts no session" "0" "$(claude_runs)"

new_root "afk-accepts-a-true-promise"
write_ticket "01-done.md" "done"
write_ticket "02-skip.md" "wontfix"
run_script afk-ralph.sh "$SLUG" 3
assert_eq "true promise exit" "0" "$CODE"
assert_has "true promise prints the success line" "All ready tickets done after 1 iteration(s)."
assert_eq "true promise starts no session" "0" "$(claude_runs)"

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
