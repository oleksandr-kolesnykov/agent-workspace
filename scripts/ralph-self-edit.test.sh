#!/usr/bin/env bash
# Each runner is rewritten in place while it runs, the way a ticket that edits
# these scripts does from inside a run. Bash reads a script as it executes, so a
# runner that had anything left to read would execute the new text, and the
# new text leaves a marker when it runs.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
SLUG="fixture"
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
# its own, so the ticket's "Repo: backend" holds whatever the workspace itself lists.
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

new_case() {
  CASE="$WORK/$1"
  MARKER="$CASE/fragment-ran"
  STUB_BIN="$CASE/bin"
  mkdir -p "$CASE/scripts" "$CASE/.scratch/$SLUG/issues" "$STUB_BIN"
  cp "$SOURCE_DIR/ralph-ticket-status.sh" "$SOURCE_DIR/ralph-worktree.sh" "$SOURCE_DIR/ticket-lint.sh" \
    "$SOURCE_DIR/config.sh" "$CASE/scripts/"
  write_sample_config "$CASE"
  write_ready_ticket "01-ticket.md"
}

write_ready_ticket() {
  printf 'Status: ready-for-agent\n\nRepo: backend\n\n**Blocked by:** None\n\n**Verification:** Run tests\n\n- [ ] Done\n' \
    > "$CASE/.scratch/$SLUG/issues/$1"
}

# Writes a stub that truncates and rewrites the target. The same inode matters:
# an editor that renames a new file over the old one leaves bash on the old text.
# Blank lines carry bash to the marker whatever its offset. A repeated command
# would not: resuming mid-line fails first, and set -e stops there.
write_rewriting_stub() {
  local stub="$1" target="$2" after="$3"
  cat > "$stub" << EOF
#!/usr/bin/env bash
{
  yes '' | head -n 100000
  printf 'touch %s\n' "$MARKER"
} > "$target"
$after
EOF
  chmod +x "$stub"
}

assert_clean() {
  local label="$1" expected_code="$2"
  if [[ "$CODE" -ne "$expected_code" ]]; then
    fail "$label: expected exit $expected_code, got $CODE"
    printf '%s\n' "$OUTPUT" >&2
  else
    pass "$label exited $CODE"
  fi
  if [[ -e "$MARKER" ]]; then
    fail "$label ran a fragment of the new text"
    printf '%s\n' "$OUTPUT" >&2
  else
    pass "$label ran no fragment of the new text"
  fi
  if grep -q 'touch' "$CASE/scripts/$label"; then
    pass "$label was rewritten during the run"
  else
    fail "$label was not rewritten, so this case proved nothing"
  fi
}

run_in_case() {
  set +e
  OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$@" 2>&1)"
  CODE=$?
  set -e
}

# --- control: a script with lines left to read does run the fragment ---

new_case "control"
cat > "$CASE/scripts/control.sh" << EOF
#!/usr/bin/env bash
"$STUB_BIN/rewrite"
echo one
echo two
echo three
EOF
chmod +x "$CASE/scripts/control.sh"
write_rewriting_stub "$STUB_BIN/rewrite" "$CASE/scripts/control.sh" ""
run_in_case "$CASE/scripts/control.sh"
if [[ -e "$MARKER" ]]; then
  pass "control script runs the rewritten text, so the fixture can catch it"
else
  fail "control script ran no fragment, so this fixture proves nothing"
fi

# --- ralph-once: the agent rewrites it during the session ---

new_case "ralph-once"
cp "$SOURCE_DIR/ralph-once.sh" "$CASE/scripts/ralph-once.sh"
write_rewriting_stub "$STUB_BIN/claude" "$CASE/scripts/ralph-once.sh" \
  "printf '%s\n' '{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"done\",\"duration_ms\":1000}'"
run_in_case "$CASE/scripts/ralph-once.sh" "$SLUG"
assert_clean "ralph-once.sh" 0

# Exit status still comes from the run, not from the rewrite.
new_case "ralph-once-failure"
cp "$SOURCE_DIR/ralph-once.sh" "$CASE/scripts/ralph-once.sh"
write_rewriting_stub "$STUB_BIN/claude" "$CASE/scripts/ralph-once.sh" "exit 3"
run_in_case "$CASE/scripts/ralph-once.sh" "$SLUG"
assert_clean "ralph-once.sh" 3

# --- afk-ralph: an iteration rewrites the loop around it ---

new_case "afk-ralph"
cp "$SOURCE_DIR/afk-ralph.sh" "$CASE/scripts/afk-ralph.sh"
write_rewriting_stub "$CASE/scripts/ralph-once.sh" "$CASE/scripts/afk-ralph.sh" \
  "printf 'Status: done\n' > \"$CASE/.scratch/$SLUG/issues/01-ticket.md\"; printf '%s\n' '<promise>COMPLETE</promise>'"
run_in_case "$CASE/scripts/afk-ralph.sh" "$SLUG" 3
assert_clean "afk-ralph.sh" 0

# The loop's end is the exposed path: the promise exits from inside the loop.
new_case "afk-ralph-cap"
cp "$SOURCE_DIR/afk-ralph.sh" "$CASE/scripts/afk-ralph.sh"
write_ready_ticket "02-ticket.md"
write_rewriting_stub "$CASE/scripts/ralph-once.sh" "$CASE/scripts/afk-ralph.sh" \
  "printf 'Status: done\n' > \"$CASE/.scratch/$SLUG/issues/01-ticket.md\""
run_in_case "$CASE/scripts/afk-ralph.sh" "$SLUG" 1
assert_clean "afk-ralph.sh" 1

# --- batch-ralph: status reads tickets while the file changes ---

new_case "batch-ralph"
cp "$SOURCE_DIR/batch-ralph.sh" "$CASE/scripts/batch-ralph.sh"
mkdir -p "$CASE/worktrees/$SLUG"
printf 'Status: done\n' > "$CASE/.scratch/$SLUG/issues/01-ticket.md"
write_rewriting_stub "$STUB_BIN/sort" "$CASE/scripts/batch-ralph.sh" "exec /usr/bin/sort \"\$@\""
run_in_case "$CASE/scripts/batch-ralph.sh" status
assert_clean "batch-ralph.sh" 0

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
