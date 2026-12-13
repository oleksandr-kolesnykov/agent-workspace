#!/usr/bin/env bash
# Feeds .claude/hooks/guard.py sample PreToolUse payloads and asserts the answer.
# Nothing here runs the commands: each one is only a string in a payload.
# The hooks run from a temp workspace copy, so each case sets its own workspace.json.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(cd "$(mktemp -d)" && pwd -P)"
WS="$WORK/ws"
GUARD="$WS/.claude/hooks/guard.py"
FAILURES=0

cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WS/.claude/hooks"
cp "$SOURCE_DIR"/../.claude/hooks/*.py "$WS/.claude/hooks/"

# write_config <json>: the workspace.json the guard reads next.
write_config() {
  printf '%s\n' "$1" > "$WS/workspace.json"
}

BASE_CONFIG='{"repos": [
  {"name": "backend", "url": "https://example.test/backend.git"},
  {"name": "frontend", "url": "https://example.test/frontend.git"}
]}'
write_config "$(jq '. + {protectedBranches: ["main", "master", "staging"]}' <<< "$BASE_CONFIG")"

fail() {
  echo "FAIL: $*" >&2
  FAILURES=$((FAILURES + 1))
}

pass() {
  echo "PASS: $*"
}

# The guard must see exactly what Claude Code sends, newlines included.
bash_payload() {
  jq -n --arg command "$1" '{tool_name: "Bash", tool_input: {command: $command}}'
}

run_guard() {
  set +e
  OUTPUT="$(printf '%s' "$1" | python3 "$GUARD" 2>&1)"
  CODE=$?
  set -e
}

expect_block() {
  local needle="$1" command="$2"
  run_guard "$(bash_payload "$command")"
  if [[ "$CODE" -eq 2 && "$OUTPUT" == *"$needle"* ]]; then
    pass "blocks: $command"
  else
    fail "expected block [$needle] for: $command (exit $CODE: $OUTPUT)"
  fi
}

expect_allow() {
  local command="$1"
  run_guard "$(bash_payload "$command")"
  if [[ "$CODE" -eq 0 ]]; then
    pass "allows: $command"
  else
    fail "expected allow for: $command (exit $CODE: $OUTPUT)"
  fi
}

# Claude Code also sends the directory the command starts in, which a `cd` in an earlier call may have moved.
bash_payload_in() {
  jq -n --arg cwd "$1" --arg command "$2" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $command}}'
}

expect_block_in() {
  local directory="$1" needle="$2" command="$3"
  run_guard "$(bash_payload_in "$WS/$directory" "$command")"
  if [[ "$CODE" -eq 2 && "$OUTPUT" == *"$needle"* ]]; then
    pass "blocks in ${directory:-the workspace root}: $command"
  else
    fail "expected block [$needle] in ${directory:-the workspace root} for: $command (exit $CODE: $OUTPUT)"
  fi
}

expect_allow_in() {
  local directory="$1" command="$2"
  run_guard "$(bash_payload_in "$WS/$directory" "$command")"
  if [[ "$CODE" -eq 0 ]]; then
    pass "allows in ${directory:-the workspace root}: $command"
  else
    fail "expected allow in ${directory:-the workspace root} for: $command (exit $CODE: $OUTPUT)"
  fi
}

SKIPPED='never skip git hooks'
FORCE='no force push'
DELETE='do not delete a protected branch'
RESET='git reset --hard'
HUSKY='do not bypass husky'
WRITE='Use the Edit or Write tool'
ADD='never `git add -A`'
MIGRATION_FILE='creates and changes migration files'
MIGRATION_RUN='generates and runs migrations'

# --- skipped hooks ---

expect_block "$SKIPPED" 'git commit --no-verify -m "fix"'
expect_block "$SKIPPED" 'git commit -n -m "fix"'
expect_block "$SKIPPED" 'git commit -an -m "fix"'
expect_block "$SKIPPED" 'git commit -nm "fix"'
expect_block "$SKIPPED" 'git push --no-verify origin feat/x'
expect_block "$SKIPPED" 'git -C repos/backend commit --no-verify -m "fix"'
expect_allow 'git commit -m "fix"'
expect_allow 'git commit -am "fix"'
expect_allow 'git commit -m "-n"'
expect_allow 'git commit -mn'
expect_allow 'git push -n origin feat/x'

# --- git reads any prefix of a long flag, so the guard does too ---

expect_block "$SKIPPED" 'git commit --no-verif -m "fix"'
expect_block "$SKIPPED" 'git commit --no-v -m "fix"'
expect_block "$SKIPPED" 'git push --no-verif origin feat/x'
expect_block "$FORCE" 'git push --forc origin main'
expect_block "$FORCE" 'git push --f origin feat/x'
expect_block "$FORCE" 'git push --mirr origin'
expect_block "$FORCE" 'git push --force-with-leas'
expect_block "$FORCE" 'git push --force-with-leas origin main'
expect_block "$FORCE" 'git push --force-with-lease --push-opt ci.skip origin main'
expect_block "$RESET" 'git reset --har'
expect_block "$RESET" 'git reset --h HEAD~1'
expect_block "$RESET" 'cd repos/backend && git reset --har'
expect_block "$WRITE" "sed --in-pl 's/a/b/' src/a.ts"
expect_allow 'git commit --no-edit --amend'
expect_allow 'git merge --no-ff feat/x'
expect_allow 'git log --no-merges'
expect_allow 'git push --force-with-leas origin feat/x'
expect_allow 'git push --force-with-lease --push-opt ci.skip origin feat/x'
expect_allow 'git push --force-if-includes origin feat/x'
expect_allow 'git push --follow-tags origin feat/x'
expect_allow 'git reset --help'
expect_allow "sed --expression 's/a/b/' src/a.ts"

# --- force push ---

expect_block "$FORCE" 'git push --force'
expect_block "$FORCE" 'git push -f origin feat/x'
expect_block "$FORCE" 'git push -uf origin feat/x'
expect_block "$FORCE" 'git push origin feat/x --force'
expect_block "$FORCE" 'git push origin +feat/x'
expect_block "$FORCE" 'git push origin +HEAD:main'
expect_block "$FORCE" 'git push --mirror origin'
expect_block "$FORCE" 'git push --force-with-lease origin main'
expect_block "$FORCE" 'git push --force-with-lease origin staging'
expect_block "$FORCE" 'git push --force-with-lease origin HEAD:refs/heads/main'
expect_block "$FORCE" 'git push --force-with-lease origin feat/x:master'
expect_block "$FORCE" 'git push --force-with-lease origin feat/x staging'
expect_block "$FORCE" 'git push --force-with-lease'
expect_block "$FORCE" 'git push --force-with-lease origin'
expect_block "$FORCE" 'git push --force-with-lease origin HEAD'
expect_block "$FORCE" 'git push --force-with-lease origin "$BRANCH"'
expect_allow 'git push --force-with-lease origin feat/x'
expect_allow 'git push --force-with-lease origin HEAD:feat/x'
expect_allow 'git push --force-with-lease=feat/x:abc123 origin feat/x'
expect_allow 'git push -u origin feat/x'
expect_allow 'git push origin main'
expect_allow 'git push -o ci.skip origin feat/x'

# --- deleting a protected branch on the remote ---

expect_block "$DELETE" 'git push origin --delete main'
expect_block "$DELETE" 'git push origin :staging'
expect_block "$DELETE" 'git push -d origin master'
expect_block "$DELETE" 'git push --delete origin main'
expect_block "$DELETE" 'git push origin --delet main'
expect_block "$DELETE" 'git push origin --delete refs/heads/main'
expect_block "$DELETE" 'git push origin :refs/heads/main'
expect_block "$DELETE" 'git push origin --delete feat/x staging'
expect_block "$DELETE" 'git push origin feat/x :main'
expect_block "$DELETE" 'git push origin --delete "$BRANCH"'
expect_block "$DELETE" 'git -C repos/backend push origin --delete main'
expect_block "$DELETE" 'cd repos/backend && git push origin :staging'
expect_block 'on the remote (main, master, staging)' 'git push origin --delete main'
expect_allow 'git push origin --delete feat/x'
expect_allow 'git push origin :feat/x'
expect_allow 'git push -d origin feat/x'
expect_allow 'git push origin --delete refs/heads/feat/x'
expect_allow 'git push origin --dry-run main'
expect_allow 'git push origin main:main'
expect_allow 'git push origin :'

# --- hard reset ---

expect_block "$RESET" 'git reset --hard'
expect_block "$RESET" 'git reset --hard HEAD~1'
expect_block "$RESET" 'git reset HEAD~1 --hard'
expect_allow 'git reset HEAD~1'
expect_allow 'git reset --soft HEAD~1'

# --- husky bypass ---

expect_block "$HUSKY" 'HUSKY=0 git commit -m "fix"'
expect_block "$HUSKY" 'HUSKY_SKIP_HOOKS=1 git commit -m "fix"'
expect_block "$HUSKY" 'env HUSKY=0 git commit -m "fix"'
expect_block "$HUSKY" 'export HUSKY=0'
expect_block "$HUSKY" 'git -c core.hooksPath=/dev/null commit -m "fix"'
expect_block "$HUSKY" 'git --config-env=core.hooksPath=EMPTY commit -m "fix"'
expect_block "$HUSKY" 'git config core.hooksPath /dev/null'
expect_block "$HUSKY" 'git config --unset core.hooksPath'
expect_block "$HUSKY" 'rm -rf .husky'
expect_block "$HUSKY" 'rm repos/backend/.husky/pre-commit'
expect_block "$HUSKY" 'mv .husky .husky.off'
expect_block "$HUSKY" 'chmod -x .husky/pre-commit'
expect_allow 'git config core.hooksPath'
expect_allow 'git config --get core.hooksPath'
expect_allow 'echo HUSKY=0'
expect_allow 'ls .husky'

# --- scripted source writes ---

expect_block "$WRITE" 'echo x > src/a.ts'
expect_block "$WRITE" 'echo x >> scripts/ralph-once.sh'
expect_block "$WRITE" 'echo x 2> src/a.ts'
expect_block "$WRITE" 'echo x &> src/a.ts'
expect_block "$WRITE" 'printf x >| README.md'
expect_block "$WRITE" '> src/a.ts'
expect_block "$WRITE" 'echo x > .husky/pre-commit'
expect_block "$WRITE" 'echo x >> .gitignore'
expect_block "$WRITE" 'echo x | tee src/a.ts'
expect_block "$WRITE" 'echo x | tee -a docs/a.md'
expect_block "$WRITE" "$(printf "cat > src/a.ts <<'EOF'\nbody\nEOF")"
expect_block "$WRITE" "sed -i 's/a/b/' src/a.ts"
expect_block "$WRITE" "sed -i '' 's/a/b/' src/a.ts"
expect_block "$WRITE" "sed -i.bak 's/a/b/' src/a.ts"
expect_block "$WRITE" "sed -Ei 's/a/b/' src/a.ts"
expect_block "$WRITE" "sed --in-place 's/a/b/' src/a.ts"
expect_block "$WRITE" "grep -l x src | xargs sed -i 's/a/b/'"
expect_block "$WRITE" "find src -name '*.ts' -exec sed -i 's/a/b/' {} +"
expect_block "$WRITE" "sed -i 's/a/b/' \"\$FILE\""
expect_block "$WRITE" "perl -pi -e 's/a/b/' src/a.ts"
expect_block "$WRITE" "$(printf "python3 - <<'PY'\nopen('src/a.ts', 'w').write('x')\nPY")"
expect_block "$WRITE" "$(printf "python3 <<EOF\nfrom pathlib import Path\nPath('scripts/a.sh').write_text('x')\nEOF")"
expect_block "$WRITE" "$(printf "python <<'PY'\nimport glob\nfor path in glob.glob('src/*.ts'):\n    open(path, mode='w').close()\nPY")"
expect_block "$WRITE" "python3 -c \"open('src/a.ts', 'w').write('x')\""
expect_block "$WRITE" "node -e \"require('fs').writeFileSync('src/a.ts', 'x')\""
expect_block "$WRITE" "python3 <<< \"open('src/a.ts', 'w').write('x')\""
expect_allow 'echo x > /dev/null'
expect_allow 'pnpm test > /tmp/out.ts 2>&1'
expect_allow 'pnpm test 2>&1 | tee /tmp/out.md'
expect_allow 'pnpm test > "$TMPDIR/out.json"'
expect_allow 'pnpm test > build.log 2>&1'
expect_allow 'pnpm test >> .batch-ralph/run.log'
expect_allow 'cat src/a.ts'
expect_allow 'cat < src/a.ts'
expect_allow 'tee /private/tmp/session/note.md < /dev/null'
expect_allow "sed -n '1,20p' src/a.ts"
expect_allow "sed 's/a/b/' src/a.ts"
expect_allow "sed -i 's/a/b/' /tmp/note.txt"
expect_allow "perl -ne 'print' src/a.ts"
expect_allow "$(printf "python3 - <<'PY'\nprint(open('src/a.ts').read())\nPY")"
expect_allow "$(printf "python3 - <<'PY'\nimport json\nopen('/tmp/out.json', 'w').write(json.dumps(1))\nPY")"
expect_allow "python3 -c \"import json; print(json.load(open('package.json')))\""
expect_allow "$(printf "python3 - <<'PY'\nopen('/tmp/x.txt', 'w').write(response.json())\nPY")"
expect_allow 'python3 scripts/report.py'

# --- a variable the same command set to a temp directory is a temp path ---

expect_allow 'S=/private/tmp/claude-502/session/scratchpad; gh pr view 7 --json body -q .body > $S/pr-body.md'
expect_allow 'S=/private/tmp/session && mkdir -p $S && gh pr view 7 --json body -q .body > "$S/body.md" && grep -n Ticket "$S/body.md"'
expect_allow 'TMP=$(mktemp -d) && gh pr view 7 --json body -q .body > "$TMP/old.md"'
expect_allow 'TMP="$(mktemp -d)"; echo x > "${TMP}/note.json"'
expect_allow "$(printf "S=/tmp/work; cat > \$S/compare.js <<'EOF'\nconsole.log(1)\nEOF")"
expect_allow "S=/tmp/work; sed -i '' 's/a/b/' \$S/note.md"
expect_allow 'S=/tmp/work; W=$S/nested; echo x > $W/a.ts'
expect_allow 'S=/tmp/work; echo x | tee $S/a.md'
expect_block "$WRITE" 'S=src; echo x > $S/a.ts'
expect_block "$WRITE" 'S=/tmp/work; S=src; echo x > $S/a.ts'
expect_block "$WRITE" 'S=/tmp/work; echo x > $SRC/a.ts'
expect_block "$WRITE" 'echo x > $S/a.ts'
expect_block "$WRITE" 'S=/tmp/work; echo x > src/$S/a.ts'

# --- rules reach every way of running a command ---

for wrapped in \
  'cd repos/backend && git reset --hard' \
  'cd /Users/me/repos/backend; git reset --hard HEAD~1' \
  'true && git reset --hard' \
  'git status | git reset --hard' \
  '( git reset --hard )' \
  '{ git reset --hard; }' \
  'if true; then git reset --hard; fi' \
  'for x in a; do git reset --hard; done' \
  'FOO=1 git reset --hard' \
  'env FOO=1 git reset --hard' \
  'command git reset --hard' \
  'nohup git reset --hard' \
  '/usr/bin/git reset --hard' \
  'git -C repos/backend reset --hard' \
  'git -c color.ui=never reset --hard' \
  'git --no-pager reset --hard' \
  'gi\t reset --hard' \
  'echo a | xargs git reset --hard' \
  "bash -c 'git reset --hard'" \
  "sh -lc 'cd repos/backend && git reset --hard'" \
  'eval "git reset --hard"' \
  'echo "$(git reset --hard)"' \
  'echo `git reset --hard`' \
  'echo $(echo $(git reset --hard))' \
  "$(printf 'bash <<EOF\ngit reset --hard\nEOF')" \
  "$(printf 'git status\ngit reset --hard')" \
  "$(printf "git commit -m \"\$(cat <<'EOF'\ndon't (stop\nEOF\n)\" && git reset --hard")"; do
  expect_block "$RESET" "$wrapped"
done

expect_block "$FORCE" 'cd repos/backend && git push --force'
expect_block "$SKIPPED" 'cd repos/backend && git commit --no-verify -m fix'
expect_block "$HUSKY" 'cd repos/backend && HUSKY=0 git commit -m fix'
expect_block "$WRITE" "cd repos/backend && sed -i 's/a/b/' src/a.ts"
expect_block "$WRITE" 'echo x > repos/backend/src/a.ts'

# --- text that only mentions a banned command ---

expect_allow 'git commit -m "guard blocks --no-verify and git reset --hard"'
expect_allow 'git log --grep="--force"'
expect_allow "grep -rn 'git push --force' docs"
expect_allow "rg -e '--no-verify' scripts"
expect_allow 'echo "git reset --hard" # git reset --hard'
expect_allow "echo 'HUSKY=0 > src/a.ts; \$(git reset --hard)'"
expect_allow 'gh pr create --title "Guard" --body "Blocks git reset --hard > a.ts"'
expect_allow "$(printf "git commit -m \"\$(cat <<'EOF'\nBlocks git reset --hard.\n\nIt's (still) fine; git push --force > a.ts\nEOF\n)\"")"
expect_allow "$(printf "cat <<'EOF'\ngit reset --hard\nEOF")"
expect_allow "$(printf "cat <<EOF | grep x\ngit push --force\nEOF")"
expect_allow "$(printf "grep -c x <<-EOF\n\tgit reset --hard\n\tEOF\ngit status")"

# --- malformed text must not crash into a non-blocking exit ---

for broken in '"unterminated' "'unterminated" 'echo $(' 'echo `x' 'cat <<' 'cat <<EOF' 'echo \' '>' '<<<' ')' '&>'; do
  expect_allow "$broken"
done
expect_block "$RESET" "$(printf 'git reset --hard\n"unterminated')"

# --- the workspace git add rule goes by where the add runs, not by the command's text ---

for everything in \
  'git add -A' \
  'git add .' \
  'git add --all' \
  'git add --al' \
  'git add -- .' \
  'git add ./' \
  'git add *' \
  'git add -Av' \
  'git add -f .' \
  'git add :/' \
  'git stage -A' \
  'git -C . add -A' \
  'git -C repos/backend/../.. add -A' \
  'git status && git add --all' \
  'ls repos/ && git add -A' \
  'ls repos/backend; git add .' \
  'cd repos && git add .' \
  'cd docs && git add -A' \
  'cd repos/backend && cd ../.. && git add -A' \
  'cd repos/backend && cd "$CLAUDE_PROJECT_DIR" && git add -A' \
  'cd repos/backend && cd && git add -A' \
  '(cd repos/backend && git status); git add -A' \
  'HEAD_COMMIT=$(cd repos/backend && git rev-parse HEAD); git add -A' \
  'echo `cd repos/backend && git rev-parse HEAD`; git add -A' \
  "bash -c 'cd repos/backend && git status'; git add -A" \
  'pushd repos/backend && git status && popd && git add -A' \
  'bash -c "git add -A"' \
  'if true; then git add -A; fi'; do
  expect_block "$ADD" "$everything"
done

for in_component_repo in \
  'cd repos/backend && git add -A' \
  'cd repos/backend && git add .' \
  'cd repos/backend && git status && git add --all && git commit -m "fix"' \
  'cd repos/backend/src && git add .' \
  'cd repos && cd backend && git add -A' \
  'cd "$CLAUDE_PROJECT_DIR/repos/backend" && git add -A' \
  'git -C repos/backend add -A' \
  'git -C repos/backend add -- .' \
  'cd repos && git -C backend add -A' \
  'cd worktrees/slug/repos/backend && git add -A' \
  'git -C worktrees/slug/repos/backend add .' \
  '(cd repos/backend && git add -A)' \
  "bash -c 'cd repos/backend && git add -A'" \
  'pushd repos/backend && git add -A' \
  'for name in backend frontend; do git -C "repos/$name" add -A; done' \
  "$(printf 'cd repos/backend\ngit add -A')"; do
  expect_allow "$in_component_repo"
done

expect_allow 'git add scripts/guard.test.sh'
expect_allow 'git add docs/ README.md'
expect_allow 'git add -- docs/a.md'
expect_allow 'git add -u'
expect_allow 'git add -u .'
expect_allow 'git add --update'
expect_allow 'git commit -m "never git add -A at the root"'
expect_allow 'echo "git add ."'

expect_block_in '' "$ADD" 'git add -A'
expect_block_in 'docs' "$ADD" 'git add -A'
expect_block_in 'repos/backend' "$ADD" 'cd ../.. && git add -A'
expect_block_in 'repos/backend' "$ADD" 'git -C ../.. add .'
expect_block_in 'repos/backend' "$ADD" 'cd "$CLAUDE_PROJECT_DIR" && git add -A'
expect_allow_in 'repos/backend' 'git add -A'
expect_allow_in 'repos/backend' 'git add .'
expect_allow_in 'repos/backend' 'git -C ../frontend add -A'
expect_allow_in 'repos/backend/src' 'git add .'
expect_allow_in 'worktrees/slug/repos/backend' 'git add -A'
expect_allow_in '' 'cd repos/backend && git add -A'

# --- protected branches come from the config ---

expect_block 'protected branches (main, master, staging)' 'git push --force'
write_config "$(jq '. + {protectedBranches: ["develop", "release"]}' <<< "$BASE_CONFIG")"
expect_block "$FORCE" 'git push --force-with-lease origin develop'
expect_block "$FORCE" 'git push --force-with-lease origin feat/x:release'
expect_block 'protected branches (develop, release)' 'git push -f origin feat/x'
expect_allow 'git push --force-with-lease origin main'
expect_allow 'git push --force-with-lease origin feat/x'
expect_allow 'git push origin develop'
expect_allow 'git commit -m "direct commit on a protected branch"'
expect_block "$DELETE" 'git push origin --delete develop'
expect_block "$DELETE" 'git push origin :release'
expect_allow 'git push origin --delete main'
expect_allow 'git push origin :staging'

write_config "$BASE_CONFIG"
expect_block "$FORCE" 'git push --force-with-lease origin main'
expect_block "$FORCE" 'git push --force-with-lease origin master'
expect_block 'protected branches (main, master)' 'git push --force'
expect_allow 'git push --force-with-lease origin staging'
expect_allow 'git push --force-with-lease origin feat/x'
expect_block "$DELETE" 'git push origin --delete master'
expect_allow 'git push origin --delete staging'

write_config '{"repos": ['
expect_block "$FORCE" 'git push --force-with-lease origin main'
expect_block "$FORCE" 'git push --force'
expect_allow 'git push --force-with-lease origin feat/x'
expect_block "$DELETE" 'git push origin --delete main'
expect_allow 'git push origin --delete feat/x'
write_config "$BASE_CONFIG"

# --- Edit and Write ---

write_payload() {
  jq -n --arg path "$1" --arg content "$2" \
    '{tool_name: "Write", tool_input: {file_path: $path, content: $content}}'
}

expect_exit() {
  local label="$1" expected="$2" payload="$3"
  run_guard "$payload"
  if [[ "$CODE" -eq "$expected" ]]; then
    pass "$label"
  else
    fail "$label: expected exit $expected, got $CODE ($OUTPUT)"
  fi
}

EM_DASH="$(printf '\342\200\224')"
expect_exit "an em dash in an Edit is no longer the guard's business" 0 \
  "$(jq -n --arg new "a $EM_DASH b" '{tool_name: "Edit", tool_input: {file_path: "a.md", old_string: "a", new_string: $new}}')"
expect_exit "an em dash in a Write is no longer the guard's business" 0 "$(write_payload "$WORK/new.md" "a $EM_DASH b")"
expect_exit "Other tools pass" 0 '{"tool_name": "Read", "tool_input": {"file_path": "a.md"}}'

# --- migration files: only where a repo names a migrationsDir ---

MIGRATIONS="$WS/repos/backend/db/migrations"
WORKTREE_MIGRATIONS="$WS/worktrees/slug/repos/backend/db/migrations"
mkdir -p "$MIGRATIONS" "$WORKTREE_MIGRATIONS" "$WS/repos/frontend/db/migrations"
: > "$MIGRATIONS/1-existing.sql"
: > "$WORKTREE_MIGRATIONS/1-existing.sql"

migration_edit_payload() {
  jq -n --arg path "$1" '{tool_name: "Edit", tool_input: {file_path: $path, old_string: "a", new_string: "b"}}'
}

expect_migration_block() {
  local label="$1" payload="$2"
  run_guard "$payload"
  if [[ "$CODE" -eq 2 && "$OUTPUT" == *"migration"* ]]; then
    pass "$label"
  else
    fail "$label: expected a migration block, got exit $CODE ($OUTPUT)"
  fi
}

write_config "$BASE_CONFIG"
expect_exit "with no migrationsDir, a new file under a migrations folder passes" 0 \
  "$(write_payload "$MIGRATIONS/2-new.sql" "x")"
expect_exit "with no migrationsDir, an edit under a migrations folder passes" 0 \
  "$(migration_edit_payload "$MIGRATIONS/1-existing.sql")"

write_config "$(jq '.repos[0] += {migrationsDir: "db/migrations"}' <<< "$BASE_CONFIG")"
expect_migration_block "Write of a new migration file is blocked" "$(write_payload "$MIGRATIONS/2-new.sql" "x")"
expect_migration_block "Write of a new migration file in a worktree is blocked" \
  "$(write_payload "$WORKTREE_MIGRATIONS/2-new.sql" "x")"
expect_migration_block "Edit of an existing migration file is blocked" \
  "$(migration_edit_payload "$MIGRATIONS/1-existing.sql")"
expect_migration_block "Write over an existing migration file is blocked" "$(write_payload "$MIGRATIONS/1-existing.sql" "x")"
expect_migration_block "Edit of an existing migration file in a worktree is blocked" \
  "$(migration_edit_payload "$WORKTREE_MIGRATIONS/1-existing.sql")"
RALPH_STAGE=implementer expect_migration_block "a Ralph stage cannot edit a migration file" \
  "$(migration_edit_payload "$MIGRATIONS/1-existing.sql")"
expect_exit "a repo without migrationsDir keeps its migrations folder open" 0 \
  "$(write_payload "$WS/repos/frontend/db/migrations/1-new.sql" "x")"
expect_exit "a file beside the migrations folder is not a migration" 0 \
  "$(write_payload "$WS/repos/backend/db/schema.sql" "x")"
expect_exit "a folder that only starts with the same name is not a migration" 0 \
  "$(write_payload "$WS/repos/backend/db/migrations-old/1.sql" "x")"

write_config "$(jq '.repos[0] += {migrationsDir: "./db/migrations/"}' <<< "$BASE_CONFIG")"
expect_migration_block "a migrationsDir written with ./ and a trailing slash still matches" \
  "$(write_payload "$MIGRATIONS/2-new.sql" "x")"
write_config "$BASE_CONFIG"

# --- migration files from the shell: only where a repo names a migrationsDir ---

MIGRATION_SHELL_WRITES=(
  'touch repos/backend/db/migrations/2-new.sql'
  'cp /tmp/new.sql repos/backend/db/migrations/2-new.sql'
  'cp /tmp/new.sql repos/backend/db/migrations/'
  'mv repos/backend/db/migrations/1-existing.sql repos/backend/db/migrations/1-renamed.sql'
  'mv repos/backend/db/migrations/1-existing.sql /tmp/'
  'rm repos/backend/db/migrations/1-existing.sql'
  'rm -rf repos/backend/db/migrations'
  'sudo rm repos/backend/db/migrations/1-existing.sql'
  'pnpm schema:dump | tee repos/backend/db/migrations/2-new.dump'
  'pnpm schema:dump > repos/backend/db/migrations/2-new.dump'
  'cd repos/backend && touch db/migrations/2-new.sql'
  'cd repos/backend/db && rm -rf migrations'
  'cd repos/backend/db/migrations && rm 1-existing.sql'
  'touch worktrees/slug/repos/backend/db/migrations/2-new.sql'
  'cd worktrees/slug/repos/backend && rm db/migrations/1-existing.sql'
)
for shell_write in "${MIGRATION_SHELL_WRITES[@]}"; do
  expect_allow "$shell_write"
done

write_config "$(jq '.repos[0] += {migrationsDir: "db/migrations"}' <<< "$BASE_CONFIG")"
for shell_write in "${MIGRATION_SHELL_WRITES[@]}"; do
  expect_block "$MIGRATION_FILE" "$shell_write"
done
expect_block_in 'repos/backend' "$MIGRATION_FILE" 'touch db/migrations/2-new.sql'
expect_block_in 'worktrees/slug/repos/backend' "$MIGRATION_FILE" 'rm db/migrations/1-existing.sql'
# A redirection into a source file is stopped by the scripted-write rule, which runs first.
expect_block 'Blocked' 'echo x > repos/backend/db/migrations/2-new.sql'

for read_only in \
  'ls repos/backend/db/migrations' \
  'cat repos/backend/db/migrations/1-existing.sql' \
  'git diff repos/backend/db/migrations' \
  'git log --oneline -- repos/backend/db/migrations' \
  'cd repos/backend && git status db/migrations' \
  'cp repos/backend/db/migrations/1-existing.sql /tmp/copy.sql' \
  'cat repos/backend/db/migrations/1-existing.sql > /tmp/copy.sql' \
  'touch repos/backend/db/schema.txt' \
  'touch repos/backend/db/migrations-old/1.txt' \
  'touch repos/frontend/db/migrations/1-new.sql' \
  'rm repos/frontend/db/migrations/1-old.sql' \
  'cd repos/frontend && touch db/migrations/1-new.sql'; do
  expect_allow "$read_only"
done
expect_allow_in 'repos/frontend' 'touch db/migrations/1-new.sql'

# --- commands that generate or run migrations: only in a repo that names a migrationsDir ---

MIGRATION_TOOL_COMMANDS=(
  'pnpm typeorm migration:generate src/migrations/AddUser'
  'pnpm typeorm migration:create src/migrations/AddUser'
  'pnpm migration:run'
  'npm run migration:revert'
  'npx prisma migrate dev --name add_user'
  'alembic revision --autogenerate -m "add user"'
  'alembic -c alembic.ini upgrade head'
  'alembic downgrade -1'
  'python manage.py makemigrations'
  './manage.py migrate'
  'bin/rails db:migrate'
  'RAILS_ENV=test bundle exec rake db:rollback'
  'npx knex migrate:make add_user'
  'npx knex migrate:latest'
  'npx knex migrate:rollback'
  'npx sequelize-cli db:migrate'
  'npx sequelize-cli migration:generate --name add-user'
)
for tool_command in "${MIGRATION_TOOL_COMMANDS[@]}"; do
  expect_block "$MIGRATION_RUN" "cd repos/backend && $tool_command"
  expect_block_in 'repos/backend' "$MIGRATION_RUN" "$tool_command"
  expect_allow "cd repos/frontend && $tool_command"
  expect_allow_in 'repos/frontend' "$tool_command"
  expect_allow "$tool_command"
done
expect_block "$MIGRATION_RUN" 'cd worktrees/slug/repos/backend && pnpm migration:run'
expect_block "$MIGRATION_RUN" '(cd repos/backend && pnpm migration:run)'
expect_block "$MIGRATION_RUN" 'pnpm --dir repos/backend migration:run'
expect_block "$MIGRATION_RUN" 'pnpm --dir=repos/backend migration:run'
expect_block "$MIGRATION_RUN" 'npm --prefix repos/backend run migration:run'
expect_block "$MIGRATION_RUN" 'python repos/backend/manage.py migrate'
expect_block "$MIGRATION_RUN" 'alembic -c repos/backend/alembic.ini upgrade head'
expect_block "$MIGRATION_RUN" 'docker compose exec backend bin/rails db:migrate'
expect_block "$MIGRATION_RUN" "bash -c 'cd repos/backend && pnpm migration:run'"
expect_block_in 'worktrees/slug/repos/backend' "$MIGRATION_RUN" 'pnpm migration:run'
expect_allow 'cd repos/backend && pnpm test'
expect_allow 'cd repos/backend && alembic history'
expect_allow 'cd repos/backend && python manage.py showmigrations'
expect_allow 'cd repos/backend && npx prisma generate'
expect_allow 'cd repos/backend && bin/rails db:migrate:status'
expect_allow 'grep -n migration:run repos/backend/package.json'
expect_allow 'cd repos/backend && rg db:migrate'
expect_allow 'cd repos/backend && git commit -m "document db:migrate"'
expect_allow 'cd repos/backend && git log --grep migration:run'
expect_allow '(cd repos/backend && pnpm test); pnpm migration:run'
expect_allow 'docker compose exec frontend bin/rails db:migrate'

write_config "$BASE_CONFIG"
for tool_command in "${MIGRATION_TOOL_COMMANDS[@]}"; do
  expect_allow "cd repos/backend && $tool_command"
done
expect_allow_in 'repos/backend' 'pnpm migration:run'

# --- settings: hooks and the password-manager deny list stay, nothing stack- or project-specific ---

SETTINGS="$SOURCE_DIR/../.claude/settings.json"
for hook in 'PreToolUse:guard.py' 'PostToolUse:post-edit.py' 'Stop:stop-gate.py'; do
  if jq -e --arg event "${hook%%:*}" --arg file "${hook#*:}" \
    '.hooks[$event][].hooks[] | select(.command | contains($file))' "$SETTINGS" > /dev/null; then
    pass "settings register ${hook#*:} on ${hook%%:*}"
  else
    fail "settings do not register ${hook#*:} on ${hook%%:*}"
  fi
done
if jq -e '.permissions.deny | index("mcp__1password__*") and index("Bash(security find-*)")' "$SETTINGS" > /dev/null; then
  pass 'settings keep the password-manager deny list'
else
  fail 'settings lost the password-manager deny list'
fi
if jq -e '[.permissions.allow[], (.permissions.ask // [])[]] | map(select(startswith("mcp__"))) | length == 0' \
  "$SETTINGS" > /dev/null; then
  pass 'settings allow and ask no MCP tool'
else
  fail 'settings still allow or ask an MCP tool'
fi
if jq -e '[.permissions[]?[]] | map(select(test("repos/|pnpm|npm|npx|yarn"))) | length == 0' "$SETTINGS" > /dev/null; then
  pass 'settings name no repo path and no package manager'
else
  fail 'settings still name a repo path or a package manager'
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
