#!/usr/bin/env bash
# Fixture checks for ticket-lint.sh, and for ralph-once refusing a slug that
# fails it. afk-ralph and batch-ralph have their lint cases in their own tests.
# A stub claude records each session, so no agent runs.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
SLUG="fixture"
FAILURES=0

# Copies the lint and its readers into a workspace root of its own, with a
# sample config (backend, frontend) written here, so a case can swap the config
# and the names hold whatever the workspace itself lists.
#
# @param $1 the workspace root to fill
install_lint() {
  mkdir -p "$1/scripts"
  cp "$SOURCE_DIR/ticket-lint.sh" "$SOURCE_DIR/ralph-ticket-status.sh" "$SOURCE_DIR/config.sh" "$1/scripts/"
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

LINT_ROOT="$WORK/lint-root"
install_lint "$LINT_ROOT"
LINT="$LINT_ROOT/scripts/ticket-lint.sh"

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

new_slug() {
  ISSUES="$WORK/$1/.scratch/$SLUG/issues"
  mkdir -p "$ISSUES"
}

# Every check passes on this text. A case removes or swaps one line.
good_ticket() {
  cat << 'EOF'
# 01 - A ticket

Status: ready-for-agent

Repo: backend

**What to build:** Something.

**Blocked by:** None (can start immediately)

**Verification:** Run tests

## Acceptance criteria

- [ ] It works
EOF
}

lint() {
  set +e
  OUTPUT="$("$LINT" "$ISSUES" 2>&1)"
  CODE=$?
  set -e
}

# The text is an argument, not a pipe: a piped helper runs in a subshell, and
# its failures would never reach FAILURES.
expect_pass() {
  local label="$1" text="$2"
  new_slug "pass-$label"
  printf '%s\n' "$text" > "$ISSUES/01-ticket.md"
  lint
  assert_eq "$label passes" "0" "$CODE"
  assert_eq "$label prints nothing" "" "$OUTPUT"
}

expect_fail() {
  local label="$1" needle="$2" text="$3"
  new_slug "fail-$label"
  printf '%s\n' "$text" > "$ISSUES/01-ticket.md"
  lint
  assert_eq "$label fails" "1" "$CODE"
  assert_has "$label names the ticket and the gap" "ticket-lint: 01-ticket.md: $needle"
}

# --- the five checks ---

expect_pass "good-ticket" "$(good_ticket)"

expect_fail "missing-repo" "no Repo line" "$(good_ticket | grep -v '^Repo:')"
expect_fail "empty-repo" "no Repo line" "$(good_ticket | sed 's/^Repo: backend/Repo:/')"
expect_fail "unknown-repo" 'Repo is "mobile", not one of backend, frontend, workspace' \
  "$(good_ticket | sed 's/^Repo: backend/Repo: mobile/')"
expect_fail "two-repos" 'Repo is "backend frontend", not one of backend, frontend, workspace' \
  "$(good_ticket | sed 's/^Repo: backend/Repo: backend frontend/')"
expect_fail "bold-repo" "no Repo line" "$(good_ticket | sed 's/^Repo: backend/**Repo:** backend/')"
expect_fail "repo-prefix" 'Repo is "back"' "$(good_ticket | sed 's/^Repo: backend/Repo: back/')"
for repo in frontend workspace; do
  expect_pass "repo-$repo" "$(good_ticket | sed "s/^Repo: backend/Repo: $repo/")"
done

# --- the accepted names come from the config ---

# A stranger's names work without editing the lint, and the sample names stop
# working once the config no longer lists them.
CUSTOM_ROOT="$WORK/custom-root"
install_lint "$CUSTOM_ROOT"
printf '%s\n' '{"repos": [{"name": "billing-service", "url": "u1"}, {"name": "web", "url": "u2"}]}' \
  > "$CUSTOM_ROOT/workspace.json"
SAMPLE_LINT="$LINT"
LINT="$CUSTOM_ROOT/scripts/ticket-lint.sh"
expect_pass "config-repo" "$(good_ticket | sed 's/^Repo: backend/Repo: billing-service/')"
expect_pass "config-workspace" "$(good_ticket | sed 's/^Repo: backend/Repo: workspace/')"
expect_fail "repo-not-in-config" 'Repo is "backend", not one of billing-service, web, workspace' "$(good_ticket)"

# A broken config fails the slug with the reader's line, not a Repo verdict.
printf '%s\n' '{"repos": [{"name": "web"}]}' > "$CUSTOM_ROOT/workspace.json"
new_slug "broken-config"
good_ticket > "$ISSUES/01-ticket.md"
lint
assert_eq "broken config fails" "1" "$CODE"
assert_has "broken config prints the reader's line" 'workspace.json: repo "web" has no "url"'
assert_lacks "broken config judges no ticket" "01-ticket.md"

rm "$CUSTOM_ROOT/workspace.json"
lint
assert_eq "missing config fails" "1" "$CODE"
assert_has "missing config is named" "workspace.json: not found"
LINT="$SAMPLE_LINT"

expect_fail "missing-status" "no Status line" "$(good_ticket | grep -v '^Status:')"
expect_fail "bold-status" "no Status line" "$(good_ticket | sed 's/^Status: ready-for-agent/**Status:** ready-for-agent/')"
expect_fail "empty-status" "no Status line" "$(good_ticket | sed 's/^Status: ready-for-agent/Status:/')"

expect_fail "missing-blocked-by" "no Blocked by line" "$(good_ticket | grep -v 'Blocked by')"
expect_fail "empty-blocked-by" "no Blocked by line" "$(good_ticket | sed 's/^\*\*Blocked by:\*\*.*/**Blocked by:**/')"
expect_pass "plain-blocked-by" "$(good_ticket | sed 's/^\*\*Blocked by:\*\*/Blocked by:/')"

expect_fail "missing-verification" "no Verification line or heading" "$(good_ticket | grep -v 'Verification')"
expect_fail "empty-verification" "no Verification line or heading" "$(good_ticket | sed 's/^\*\*Verification:\*\*.*/**Verification:**/')"
expect_fail "wrong-heading-level" "no Verification line or heading" "$(good_ticket | sed 's/^\*\*Verification:\*\*.*/### Verification/')"
expect_fail "verification-in-prose" "no Verification line or heading" "$(good_ticket | sed 's/^\*\*Verification:\*\*.*/The Verification is in the text./')"

# Both forms real tickets use.
expect_pass "inline-verification" "$(good_ticket)"
expect_pass "heading-verification" "$(good_ticket | sed 's/^\*\*Verification:\*\*.*/## Verification/')"

expect_fail "no-checkbox" "no acceptance checkbox" "$(good_ticket | grep -v '^- \[')"
expect_pass "checked-box" "$(good_ticket | sed 's/^- \[ \]/- [x]/')"

expect_pass "windows-line-endings" "$(printf '%s\r\n' 'Status: done' 'Repo: backend' '**Blocked by:** None' '## Verification' '- [ ] Done')"

# Every gap at once, so a ticket is fixed in one pass.
expect_fail "empty-ticket" "no Status line" "# Empty"
assert_has "empty ticket lists Repo too" "01-ticket.md: no Repo line"
assert_has "empty ticket lists Blocked by too" "01-ticket.md: no Blocked by line"
assert_has "empty ticket lists Verification too" "01-ticket.md: no Verification line or heading"
assert_has "empty ticket lists the checkbox too" "01-ticket.md: no acceptance checkbox"

# --- blockers exist ---

new_slug "blockers"
good_ticket > "$ISSUES/01-first.md"
good_ticket > "$ISSUES/2-second.md"
good_ticket | sed 's/^\*\*Blocked by:\*\*.*/**Blocked by:** 01 - First, 02 - Second/' > "$ISSUES/03-third.md"
lint
assert_eq "existing blockers pass" "0" "$CODE"

good_ticket | sed 's/^\*\*Blocked by:\*\*.*/**Blocked by:** 01 - First, 07 - Gone, 012 - Also gone/' > "$ISSUES/03-third.md"
lint
assert_eq "missing blocker fails" "1" "$CODE"
assert_has "missing blocker is named" "ticket-lint: 03-third.md: Blocked by names 7, which has no ticket"
assert_has "every missing blocker is named" "ticket-lint: 03-third.md: Blocked by names 12, which has no ticket"
assert_lacks "existing blocker is not named" "names 1,"

# Same parser as the pick: a number inside a title is not a blocker.
good_ticket | sed 's/^\*\*Blocked by:\*\*.*/**Blocked by:** 01 - Steps 7, 8 and 9/' > "$ISSUES/03-third.md"
lint
assert_eq "a number in a title is not a blocker" "0" "$CODE"

# --- a slug ---

new_slug "several"
good_ticket > "$ISSUES/01-good.md"
good_ticket | grep -v '^Repo:' > "$ISSUES/02-no-repo.md"
good_ticket | grep -v '^- \[' > "$ISSUES/03-no-box.md"
lint
assert_eq "several tickets fail once" "1" "$CODE"
assert_has "first offender named" "02-no-repo.md: no Repo line"
assert_has "second offender named" "03-no-box.md: no acceptance checkbox"
assert_lacks "good ticket not named" "01-good.md"

# A finished ticket is still a ticket: a slug is checked whole.
new_slug "finished"
good_ticket | sed 's/^Status: ready-for-agent/Status: done/' | grep -v '^Repo:' > "$ISSUES/01-done.md"
lint
assert_eq "a done ticket is checked too" "1" "$CODE"

new_slug "empty"
lint
assert_eq "no tickets pass" "0" "$CODE"

ISSUES="$WORK/not-there"
lint
assert_eq "missing directory fails" "1" "$CODE"
assert_has "missing directory is named" "no issues dir: $WORK/not-there"

set +e
OUTPUT="$("$LINT" 2>&1)"
CODE=$?
set -e
assert_eq "no argument fails" "1" "$CODE"
assert_has "no argument prints usage" "usage: ticket-lint.sh <issues-dir>"

# --- ralph-once refuses a slug that fails ---

STUB_BIN="$WORK/bin"
STUB_LOG="$WORK/claude.log"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" << EOF
#!/usr/bin/env bash
printf 'claude\n' >> "$STUB_LOG"
EOF
chmod +x "$STUB_BIN/claude"

ROOT_DIR="$WORK/runner"
ISSUES="$ROOT_DIR/.scratch/$SLUG/issues"
mkdir -p "$ISSUES"
install_lint "$ROOT_DIR"
cp "$SOURCE_DIR/ralph-once.sh" "$SOURCE_DIR/ralph-worktree.sh" "$ROOT_DIR/scripts/"
: > "$STUB_LOG"
good_ticket > "$ISSUES/01-next.md"
# Not the next ticket, so only a lint before the pick stops the run.
good_ticket | sed 's/^Status: ready-for-agent/Status: ready-for-human/' | grep -v '^Repo:' > "$ISSUES/02-later.md"
set +e
OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_eq "ralph-once lint failure exit" "1" "$CODE"
assert_has "ralph-once names the ticket" "ticket-lint: 02-later.md: no Repo line"
assert_lacks "ralph-once prints no promise" "promise"
assert_eq "ralph-once starts no session" "0" "$(grep -c '^claude$' "$STUB_LOG" || true)"

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
