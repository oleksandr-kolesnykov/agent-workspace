#!/usr/bin/env bash
# Feeds .claude/hooks/post-edit.py sample PostToolUse payloads and asserts the answer.
# The hook runs from a temp workspace copy with its own workspace.json, whose
# formatFile and lintFile name fake commands that log how they were called.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
SETTINGS="$SOURCE_DIR/../.claude/settings.json"
# Physical path: the fakes log $PWD, and macOS temp dirs are symlinks.
WORK="$(cd "$(mktemp -d)" && pwd -P)"
HOOK="$WORK/.claude/hooks/post-edit.py"
FAILURES=0

export CLAUDE_PROJECT_DIR="$WORK"
export TOOL_LOG="$WORK/tools.log"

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

# The hooks read workspace.json beside their own folder, so the workspace carries a copy of them.
mkdir -p "$WORK/.claude/hooks" "$WORK/fakes"
cp "$SOURCE_DIR"/../.claude/hooks/*.py "$WORK/.claude/hooks/"

# HANG_TOOL leaves a child behind holding the output open, so the hook must end the whole group.
write_fake() {
  cat > "$WORK/fakes/$1" <<'FAKE'
#!/usr/bin/env bash
tool="$(basename "$0")"
echo "$tool|$PWD|$*" >> "$TOOL_LOG"
if [[ "${HANG_TOOL:-}" == "$tool" ]]; then
  sleep 30
fi
if [[ "${FAIL_TOOL:-}" == "$tool" ]]; then
  echo "fake output from $tool"
  exit 1
fi
FAKE
  chmod +x "$WORK/fakes/$1"
}
write_fake format-tool
write_fake lint-tool
export PATH="$WORK/fakes:$PATH"

# write_config <backend entry fields> <frontend entry fields>: extra JSON fields per repo.
write_config() {
  jq -n --argjson backend "{$1}" --argjson frontend "{$2}" '{repos: [
    ({name: "backend", url: "https://example.com/backend.git"} + $backend),
    ({name: "frontend", url: "https://example.com/frontend.git"} + $frontend)
  ]}' > "$WORK/workspace.json"
}

run_hook() {
  local payload
  payload="$(jq -n --arg path "$WORK/$1" \
    '{hook_event_name: "PostToolUse", tool_name: "Edit", tool_input: {file_path: $path}}')"
  : > "$TOOL_LOG"
  set +e
  OUTPUT="$(printf '%s' "$payload" | python3 "$HOOK" 2>&1)"
  CODE=$?
  set -e
}

tools_that_ran() {
  cut -d'|' -f1 "$TOOL_LOG" | paste -sd' ' -
}

tool_call() {
  grep "^$1|" "$TOOL_LOG" || true
}

context() {
  printf '%s' "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext'
}

# A clean file: the listed commands ran in that order and the agent hears nothing.
expect_tools() {
  local expected="$1" path="$2" ran
  run_hook "$path"
  ran="$(tools_that_ran)"
  if [[ "$CODE" -eq 0 && -z "$OUTPUT" && "$ran" == "$expected" ]]; then
    pass "runs [$expected] on $path"
  else
    fail "expected [$expected] on $path, ran [$ran] (exit $CODE: $OUTPUT)"
  fi
}

expect_context() {
  local description="$1" needle="$2" path="$3" event
  run_hook "$path"
  event="$(printf '%s' "$OUTPUT" | jq -r '.hookSpecificOutput.hookEventName' 2>/dev/null || true)"
  if [[ "$CODE" -eq 0 && "$event" == "PostToolUse" && "$(context)" == *"$needle"* ]]; then
    pass "$description"
  else
    fail "$description: expected context [$needle] (exit $CODE: $OUTPUT)"
  fi
}

expect_tool_call() {
  local description="$1" tool="$2" needle="$3"
  if [[ "$(tool_call "$tool")" == *"$needle"* ]]; then
    pass "$description"
  else
    fail "$description: expected [$needle] in [$(tool_call "$tool")]"
  fi
}

mkdir -p "$WORK/repos/backend" "$WORK/repos/frontend" "$WORK/worktrees/feature-x/repos/backend"

write_config \
  '"formatFile": "format-tool --write", "lintFile": "lint-tool --max-warnings 0", "lintGlob": ["src/**/*.ts", "test/**/*.{ts,tsx}"]' \
  '"lintFile": "lint-tool", "lintGlob": "*.js"'

# --- files matching lintGlob get formatFile, then lintFile ---

expect_tools 'format-tool lint-tool' repos/backend/src/users/user.service.ts
expect_tools 'format-tool lint-tool' repos/backend/src/main.ts
expect_tools 'format-tool lint-tool' repos/backend/test/e2e/users.spec.tsx
expect_tools 'format-tool lint-tool' worktrees/feature-x/repos/backend/src/users/user.service.ts
expect_tools 'lint-tool' repos/frontend/next.config.js

# --- files outside lintGlob are left alone ---

expect_tools '' repos/backend/README.md
expect_tools '' repos/backend/src/users/user.service.js
expect_tools '' repos/backend/test/e2e/users.spec.js
expect_tools '' repos/backend/scripts/seed.ts
expect_tools '' repos/frontend/src/app/page.js

# --- files outside a configured repo are left alone ---

expect_tools '' repos/mobile/src/index.ts
expect_tools '' scripts/ralph-once.sh
expect_tools '' worktrees/feature-x/prds/feature-x.md
expect_tools '' ../outside/repos/backend/src/index.ts

# --- how the commands are called ---

run_hook repos/backend/src/users/user.service.ts
expect_tool_call 'formatFile keeps its own arguments' format-tool '--write'
expect_tool_call 'the path is the last argument' format-tool '--write src/users/user.service.ts'
expect_tool_call 'lintFile gets the path last too' lint-tool '--max-warnings 0 src/users/user.service.ts'
expect_tool_call 'commands run from the repo root' lint-tool "lint-tool|$WORK/repos/backend|"

run_hook worktrees/feature-x/repos/backend/src/users/user.service.ts
expect_tool_call 'a worktree file runs in the worktree' lint-tool "lint-tool|$WORK/worktrees/feature-x/repos/backend|"

run_hook "repos/backend/src/odd name's \$file.ts"
expect_tool_call 'a path with shell characters arrives as one argument' format-tool "--write src/odd name's \$file.ts"

# --- problems come back as additional context ---

export FAIL_TOOL=lint-tool
expect_context 'lintFile output reaches the agent' 'fake output from lint-tool' repos/backend/src/main.ts
expect_context 'the context names the file' 'repos/backend/src/main.ts' repos/backend/src/main.ts

export FAIL_TOOL=format-tool
expect_context 'formatFile output reaches the agent' 'fake output from format-tool' repos/backend/src/main.ts
if [[ "$(tools_that_ran)" == 'format-tool' ]]; then
  pass 'a formatFile failure stops before lintFile'
else
  fail "a formatFile failure should stop before lintFile, ran [$(tools_that_ran)]"
fi
unset FAIL_TOOL

export HANG_TOOL=lint-tool POST_EDIT_BUDGET_SECONDS=1
started="$SECONDS"
expect_context 'a hanging command is reported, not waited for' 'did not finish within 1 seconds' repos/backend/src/main.ts
if [[ $((SECONDS - started)) -lt 10 ]]; then
  pass 'the budget ends the run'
else
  fail "the run took $((SECONDS - started)) seconds with a 1 second budget"
fi
unset HANG_TOOL POST_EDIT_BUDGET_SECONDS

write_config '"lintFile": "missing-lint-tool"' ''
expect_context 'a command that is not installed is reported' 'missing-lint-tool' repos/backend/src/main.ts

# --- no lintGlob: every file in the repo ---

write_config '"formatFile": "format-tool"' ''
expect_tools 'format-tool' repos/backend/README.md
expect_tools 'format-tool' repos/backend/deep/folder/file.txt

# --- nothing to run: the edit stands and the agent hears nothing ---

write_config '"lintGlob": "**/*.ts"' ''
expect_tools '' repos/backend/src/main.ts
expect_tools '' repos/frontend/src/main.ts

rm "$WORK/workspace.json"
expect_tools '' repos/backend/src/main.ts

# --- a broken config is named, and the edit still stands ---

printf '{"repos": [' > "$WORK/workspace.json"
expect_context 'invalid JSON is named' 'workspace.json: not valid JSON' repos/backend/src/main.ts

write_config '"lintFile": "lint-tool", "lintGlob": 3' ''
expect_context 'a bad lintGlob is named' '"lintGlob" is not a pattern' repos/backend/src/main.ts

write_config '"lintFile": ["lint-tool"]' ''
expect_context 'a command that is not a string is named' '"lintFile" is not a command string' repos/backend/src/main.ts

# --- the hook names no tool or repo ---

if grep -E -i 'prettier|eslint|backend|frontend' "$SOURCE_DIR/../.claude/hooks/post-edit.py" > /dev/null; then
  fail 'the hook names a tool or repo'
else
  pass 'the hook names no tool or repo'
fi

# --- wiring ---

if jq -e '.hooks.PostToolUse[] | select(.matcher == "Edit|Write") | .hooks[]
  | select((.command | contains(".claude/hooks/post-edit.py")) and .timeout == 60)' "$SETTINGS" > /dev/null; then
  pass 'settings run the hook after Edit and Write with a 60 second timeout'
else
  fail 'settings do not run the hook after Edit and Write with a 60 second timeout'
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
