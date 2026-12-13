#!/usr/bin/env bash
# Feeds .claude/hooks/stop-gate.py sample Stop payloads and asserts the answer.
# The fixture is a real workspace: git clones of a bare remote under repos/, and
# a worktree under worktrees/, so the hook reads the same git state as a session.
# A session's own commit is one the guard saw the command for first, as in a chat.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOKS_SOURCE="$SOURCE_DIR/../.claude/hooks"
SETTINGS="$SOURCE_DIR/../.claude/settings.json"
MARK_STAGE="$SOURCE_DIR/mark-stage.sh"
# Physical path: the hook prints the paths git resolves, and macOS temp dirs are symlinks.
WORK="$(cd "$(mktemp -d)" && pwd -P)"
FAILURES=0
SESSION_NUMBER=0

# A commit hook or a git setting of the person running this must not change the fixture.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX RALPH_STAGE || true
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$WORK/empty-gitconfig"
: > "$GIT_CONFIG_GLOBAL"
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.test
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.test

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

# commit_file <checkout> <path>: one commit that writes that file, made outside any session.
commit_file() {
  mkdir -p "$(dirname "$1/$2")"
  echo "$RANDOM" >> "$1/$2"
  git -C "$1" add -- "$2"
  git -C "$1" commit -q -m "change $2"
}

# guard_sees <command>: the PreToolUse call a session's Bash command makes before it runs.
guard_sees() {
  jq -n --arg session "$SESSION" --arg command "$1" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", session_id: $session, tool_input: {command: $command}}' \
    | python3 "$GUARD"
}

# session_commit <checkout> <path>: the same commit, made by the current session's own command.
session_commit() {
  guard_sees "git commit -m \"change $2\""
  commit_file "$1" "$2"
}

# new_clone <relative path>: a clone on main with one pushed commit.
new_clone() {
  local name
  name="$(basename "$1")"
  git init -q --bare -b main "$WORK/remotes/$name.git"
  git clone -q "$WORK/remotes/$name.git" "$PROJECT/$1" 2> /dev/null
  git -C "$PROJECT/$1" checkout -q -b main 2> /dev/null || true
  commit_file "$PROJECT/$1" src/start.ts
  git -C "$PROJECT/$1" push -q -u origin main
}

# new_workspace: a fresh project per case, so one case's commits never reach the next.
new_workspace() {
  PROJECT="$WORK/workspace-$((SESSION_NUMBER + 1))"
  export CLAUDE_PROJECT_DIR="$PROJECT"
  mkdir -p "$PROJECT"
  git init -q -b main "$PROJECT"
  commit_file "$PROJECT" README.md
  # The hooks read workspace.json beside their own folder, so each project carries a copy of both.
  mkdir -p "$PROJECT/.claude/hooks"
  cp "$HOOKS_SOURCE"/*.py "$PROJECT/.claude/hooks/"
  HOOK="$PROJECT/.claude/hooks/stop-gate.py"
  GUARD="$PROJECT/.claude/hooks/guard.py"
  write_config backend frontend
  mkdir -p "$WORK/remotes"
  rm -rf "$WORK/remotes"/*
  new_clone repos/backend
  BACKEND="$PROJECT/repos/backend"
  next_session
}

# write_config <name>...: the repos the project's workspace.json names.
write_config() {
  printf '%s\n' "$@" \
    | jq -R '{name: ., url: "https://example.test/\(.).git"}' \
    | jq -s '{repos: .}' > "$PROJECT/workspace.json"
}

next_session() {
  SESSION_NUMBER=$((SESSION_NUMBER + 1))
  SESSION="session-$SESSION_NUMBER"
}

run_hook() {
  local active="${1:-false}" payload
  payload="$(jq -n --arg session "$SESSION" --argjson active "$active" \
    '{hook_event_name: "Stop", session_id: $session, stop_hook_active: $active}')"
  set +e
  OUTPUT="$(printf '%s' "$payload" | python3 "$HOOK" 2>&1)"
  CODE=$?
  set -e
}

reason() {
  printf '%s' "$OUTPUT" | jq -r '.reason'
}

expect_silent() {
  local name="$1"
  run_hook
  if [[ "$CODE" -eq 0 && -z "$OUTPUT" ]]; then
    pass "$name"
  else
    fail "$name: exit $CODE, output: $OUTPUT"
  fi
}

expect_block() {
  local name="$1" active="${2:-false}"
  run_hook "$active"
  if [[ "$CODE" -eq 0 ]] && [[ "$(printf '%s' "$OUTPUT" | jq -r '.decision' 2> /dev/null)" == "block" ]]; then
    pass "$name"
  else
    fail "$name: exit $CODE, output: $OUTPUT"
  fi
}

expect_reason() {
  local name="$1" needle="$2"
  if reason | grep -qF -- "$needle"; then
    pass "$name"
  else
    fail "$name: no \"$needle\" in: $(reason)"
  fi
}

expect_no_reason() {
  local name="$1" needle="$2"
  if reason | grep -qF -- "$needle"; then
    fail "$name: \"$needle\" in: $(reason)"
  else
    pass "$name"
  fi
}

# Runs each Mark line of the last block as written, so a wrong command fails here and not in a session.
run_mark_commands() {
  local arguments
  while read -r arguments; do
    # Word splitting is the point: the line is the command's arguments.
    # shellcheck disable=SC2086
    "$MARK_STAGE" $arguments
  done < <(reason | sed -n 's/^Mark: scripts\/mark-stage\.sh //p')
}

# ---- blocked ----

new_workspace
session_commit "$BACKEND" src/first.ts
session_commit "$BACKEND" src/second.ts
base="$(git -C "$BACKEND" rev-parse --short origin/main)"
expect_block 'a source commit of this session ahead of upstream blocks the stop'
expect_reason 'the message names the checkout' "Checkout: $BACKEND"
expect_reason 'the message names the range' "Range: $base..HEAD (2 unreviewed)"
expect_reason 'the message lists the first touched file' '  src/first.ts'
expect_reason 'the message lists the second touched file' '  src/second.ts'
expect_reason 'the message asks for the reviewer agent' 'reviewer agent'
expect_reason 'the message gives the mark command' \
  "Mark: scripts/mark-stage.sh $BACKEND reviewer $base..HEAD"
expect_reason 'the message withholds the mark from a blocked review' 'A blocked review earns no mark'
expect_reason 'the message counts the block' 'Block 1 of 2'
expect_no_reason 'a pushed file stays out of the list' 'src/start.ts'

new_workspace
git -C "$BACKEND" checkout -q -b feat/never-pushed
session_commit "$BACKEND" src/new.ts
base="$(git -C "$BACKEND" rev-parse --short origin/main)"
expect_block 'a branch with no upstream blocks the stop'
expect_reason 'the range starts where the branch left the remote' "Range: $base..HEAD (1 unreviewed)"

new_workspace
git -C "$BACKEND" worktree add -q -b feat/slug "$PROJECT/worktrees/slug/repos/backend"
session_commit "$PROJECT/worktrees/slug/repos/backend" src/in-worktree.ts
expect_block 'a commit in a worktree blocks the stop'
expect_reason 'the message names the worktree' "Checkout: $PROJECT/worktrees/slug/repos/backend"
expect_reason 'the message lists the worktree file' '  src/in-worktree.ts'

new_workspace
new_clone repos/frontend
git -C "$PROJECT/repos/frontend" worktree add -q -b feat/slug "$PROJECT/worktrees/slug/repos/frontend"
session_commit "$BACKEND" src/one.ts
session_commit "$PROJECT/repos/frontend" src/two.tsx
session_commit "$PROJECT/worktrees/slug/repos/frontend" src/three.tsx
expect_block 'commits in several checkouts block once'
expect_reason 'the message names the first repo' "Checkout: $BACKEND"
expect_reason 'the message names the second repo' "Checkout: $PROJECT/repos/frontend"
expect_reason 'the message names the second repo'"'"'s worktree' "Checkout: $PROJECT/worktrees/slug/repos/frontend"

new_workspace
write_config backend mobile
new_clone repos/frontend
new_clone repos/mobile
session_commit "$PROJECT/repos/frontend" src/unlisted.tsx
session_commit "$PROJECT/repos/mobile" src/listed.ts
expect_block 'a repo the config names blocks the stop'
expect_reason 'the message names the configured repo' "Checkout: $PROJECT/repos/mobile"
expect_no_reason 'a clone the config does not name is not checked' "$PROJECT/repos/frontend"

new_workspace
session_commit "$BACKEND" src/before-break.ts
printf '{"repos": [' > "$PROJECT/workspace.json"
session_commit "$BACKEND" src/code.ts
run_hook
if [[ "$CODE" -eq 1 && "$OUTPUT" == "workspace.json: not valid JSON" ]]; then
  pass 'a broken config lets the stop through and names the problem in one line'
else
  fail "a broken config: exit $CODE, output: $OUTPUT"
fi

new_workspace
session_commit "$BACKEND" src/code.ts
session_commit "$BACKEND" CHANGELOG.md
expect_block 'a source commit blocks with a docs commit beside it'
expect_reason 'the range counts only the source commit' '(1 unreviewed)'
expect_no_reason 'a docs-only commit stays out of the list' 'CHANGELOG.md'

new_workspace
session_commit "$BACKEND" src/café.ts
expect_block 'a source file with a non-ASCII name blocks the stop'
expect_reason 'the message lists a non-ASCII name as written' '  src/café.ts'

new_workspace
session_commit "$BACKEND" src/reviewed.ts
expect_block 'a first commit blocks before it is marked'
run_mark_commands
session_commit "$BACKEND" src/later.ts
base="$(git -C "$BACKEND" rev-parse --short HEAD^)"
expect_block 'a commit after the marked ones blocks the stop'
expect_reason 'the range starts after the marked commit' "Range: $base..HEAD (1 unreviewed)"
expect_no_reason 'a marked commit stays out of the list' 'src/reviewed.ts'

new_workspace
guard_sees 'cd repos/backend && git add src/chained.ts && git commit -m "chained"'
commit_file "$BACKEND" src/chained.ts
expect_block 'a commit behind a cd and an add is still this session'"'"'s'

new_workspace
guard_sees "bash -c 'git -C repos/backend cherry-pick abc123'"
commit_file "$BACKEND" src/picked.ts
expect_block 'a cherry-pick inside a nested shell is still this session'"'"'s'

# ---- another session's commits ----

new_workspace
commit_file "$BACKEND" src/terminal.ts
expect_silent 'a commit made outside the session stops freely'

new_workspace
session_commit "$BACKEND" src/theirs.ts
next_session
expect_silent 'a commit another session made stops freely'

new_workspace
git -C "$BACKEND" worktree add -q -b feat/slug "$PROJECT/worktrees/slug/repos/backend"
commit_file "$PROJECT/worktrees/slug/repos/backend" src/ralph.ts
session_commit "$BACKEND" src/mine.ts
expect_block 'a session commit blocks beside a Ralph commit in a worktree'
expect_reason 'the message names the session checkout' "Checkout: $BACKEND"
expect_no_reason 'the Ralph worktree stays out of the message' 'worktrees/slug'
expect_no_reason 'the Ralph file stays out of the list' 'src/ralph.ts'

new_workspace
commit_file "$BACKEND" src/before.ts
session_commit "$BACKEND" src/mine.ts
base="$(git -C "$BACKEND" rev-parse --short HEAD^)"
expect_block 'a session commit on top of an older unpushed one blocks the stop'
expect_reason 'the range starts at the session commit' "Range: $base..HEAD (1 unreviewed)"
expect_no_reason 'the older commit stays out of the list' 'src/before.ts'

new_workspace
guard_sees 'git log --oneline -5'
guard_sees 'gh pr create --title "x" --body "runs git merge and git commit"'
guard_sees 'echo "git commit -m x"'
commit_file "$BACKEND" src/unrelated.ts
expect_silent 'a command that only mentions a commit claims nothing'

new_workspace
guard_sees 'git commit -m "refused by the permission prompt"'
expect_silent 'a noted command that made no commit claims nothing'

new_workspace
RALPH_STAGE=implementer guard_sees 'git commit -m "inside a stage"'
commit_file "$BACKEND" src/stage.ts
expect_silent 'a commit a Ralph stage made is not recorded for the session'

# ---- exempt ----

new_workspace
expect_silent 'a checkout level with upstream stops freely'

new_workspace
session_commit "$BACKEND" src/code.ts
RALPH_STAGE=implementer expect_silent 'inside a stage the gate does not fire'

new_workspace
session_commit "$PROJECT" scripts/tool.sh
expect_silent 'workspace-only commits stop freely'

new_workspace
session_commit "$BACKEND" README.md
session_commit "$BACKEND" docs/guide.mdx
expect_silent 'docs-only component commits stop freely'

new_workspace
session_commit "$BACKEND" src/code.ts
git -C "$BACKEND" push -q origin main
expect_silent 'pushed commits stop freely'

new_workspace
session_commit "$BACKEND" src/code.ts
expect_block 'an unreviewed commit blocks before its mark'
run_mark_commands
expect_silent 'the mark command from the message clears the gate'

new_workspace
git -C "$BACKEND" worktree add -q -b feat/slug "$PROJECT/worktrees/slug/repos/backend"
session_commit "$PROJECT/worktrees/slug/repos/backend" src/code.ts
expect_block 'a worktree commit blocks before its mark'
run_mark_commands
expect_silent 'a mark made for a worktree clears the gate'

new_workspace
git -C "$BACKEND" checkout -q -b feat/merge
git clone -q "$WORK/remotes/backend.git" "$WORK/other-clone"
commit_file "$WORK/other-clone" src/from-main.ts
git -C "$WORK/other-clone" push -q origin main
rm -rf "$WORK/other-clone"
git -C "$BACKEND" fetch -q origin
guard_sees 'git merge --no-edit origin/main'
git -C "$BACKEND" merge -q --no-edit origin/main
expect_silent 'commits merged in from a remote branch stop freely'

mkdir -p "$WORK/not-a-repo/repos/backend/.git"
CLAUDE_PROJECT_DIR="$WORK/not-a-repo" expect_silent 'a project with no git directory stops freely'

new_workspace
write_config backend broken
mkdir -p "$PROJECT/repos/broken/.git"
session_commit "$BACKEND" README.md
expect_silent 'a broken clone is skipped'

# ---- exhausted ----

new_workspace
session_commit "$BACKEND" src/code.ts
expect_block 'the first stop is blocked'
expect_block 'the second stop is blocked, with the stop hook already active' true
expect_reason 'the second block says so' 'Block 2 of 2'
expect_silent 'the third stop goes through'
expect_silent 'the fourth stop goes through'
next_session
session_commit "$BACKEND" src/more.ts
expect_block 'another session gets its own two blocks'
expect_reason 'the other session starts its own count' 'Block 1 of 2'

new_workspace
expect_silent 'a clean stop spends no block'
session_commit "$BACKEND" src/code.ts
expect_block 'the first block comes after the clean stop'
expect_reason 'the clean stop was not counted' 'Block 1 of 2'

new_workspace
SESSION='../../escaped'
session_commit "$BACKEND" src/code.ts
expect_block 'a session id with slashes still blocks'
if [[ -f "$PROJECT/.git/stop-gate/______escaped" && -f "$PROJECT/.git/stop-gate/______escaped.commits" ]]; then
  pass 'a session id with slashes stays in the state folder'
else
  fail 'a session id with slashes left the state folder'
fi

# ---- settings ----

if jq -e '.hooks.Stop[].hooks[]
  | select((.command | contains(".claude/hooks/stop-gate.py")) and .timeout == 30)' "$SETTINGS" > /dev/null; then
  pass 'settings run the hook on Stop with a 30 second timeout'
else
  fail 'settings do not run the hook on Stop with a 30 second timeout'
fi

if jq -e '.hooks.PreToolUse[] | select(.matcher | test("Bash"))
  | .hooks[] | select(.command | contains(".claude/hooks/guard.py"))' "$SETTINGS" > /dev/null; then
  pass 'settings run the guard on Bash, which records the session commits'
else
  fail 'settings do not run the guard on Bash, so no commit would be recorded'
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
