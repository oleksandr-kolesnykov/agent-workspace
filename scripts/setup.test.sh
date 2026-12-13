#!/usr/bin/env bash
# Fixture checks for setup.sh, update.sh and the two workspace.json readers
# (scripts/config.sh and .claude/hooks/workspace_config.py). Each case runs in a
# temp copy of the workspace whose repo URLs are local bare repos. Stub claude
# and gh stand in for the real ones, so no network and no account are needed.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCE_ROOT="$(dirname "$SOURCE_DIR")"
WORK="$(mktemp -d)"
FAILURES=0
OUTPUT=""
STATUS=0

# A user's commit hooks and GIT_DIR must not apply to fixture repos.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS || true
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$WORK/empty-gitconfig"
export GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=Ralph
export GIT_AUTHOR_EMAIL=ralph@example.com
export GIT_COMMITTER_NAME=Ralph
export GIT_COMMITTER_EMAIL=ralph@example.com
: > "$GIT_CONFIG_GLOBAL"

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

# --- stubs: claude does nothing, gh is signed in unless GH_SIGNED_OUT is set ---
STUB_BIN="$WORK/bin"
mkdir -p "$STUB_BIN"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_BIN/claude"
cat > "$STUB_BIN/gh" << 'EOF'
#!/usr/bin/env bash
if [[ "$1 $2" == "auth status" && -n "${GH_SIGNED_OUT:-}" ]]; then
  echo "You are not logged into any GitHub hosts." >&2
  exit 1
fi
exit 0
EOF
chmod +x "$STUB_BIN/claude" "$STUB_BIN/gh"

# --- remotes: one bare repo per sample repo name, each with one commit ---
REMOTES="$WORK/remotes"
for name in backend frontend; do
  git init --quiet --bare --initial-branch=main "$REMOTES/$name.git"
  git clone --quiet "$REMOTES/$name.git" "$WORK/seed-$name" 2> /dev/null
  echo "$name" > "$WORK/seed-$name/README.md"
  git -C "$WORK/seed-$name" add README.md
  git -C "$WORK/seed-$name" commit --quiet -m "first"
  git -C "$WORK/seed-$name" push --quiet origin main
done

# Copies the scripts and the hook reader into a new temp workspace.
#
# @param $1 case name
# @returns the workspace path in WS
new_workspace() {
  WS="$WORK/$1"
  mkdir -p "$WS/scripts" "$WS/.claude/hooks"
  cp "$SOURCE_DIR/setup.sh" "$SOURCE_DIR/update.sh" "$SOURCE_DIR/config.sh" "$WS/scripts/"
  cp "$SOURCE_ROOT/.claude/hooks/workspace_config.py" "$WS/.claude/hooks/"
  write_config "$(sample_config)"
}

# A sample config whose URLs point at the local bare repos. It is written here,
# so the cases hold whatever the workspace's own workspace.json lists.
sample_config() {
  jq -n --arg remotes "$REMOTES" '{
    protectedBranches: ["main", "master", "staging"],
    repos: [
      {name: "backend", url: "\($remotes)/backend.git"},
      {name: "frontend", url: "\($remotes)/frontend.git"}
    ]
  }'
}

write_config() {
  printf '%s\n' "$1" > "$WS/workspace.json"
}

# Runs a command in the current workspace, keeping its output and exit code.
run() {
  set +e
  OUTPUT="$(cd "$WS" && PATH="$STUB_BIN:$PATH" "$@" 2>&1)"
  STATUS=$?
  set -e
}

shell_reader() {
  run "$WS/scripts/config.sh" "$@"
}

python_reader() {
  run python3 "$WS/.claude/hooks/workspace_config.py" "$@"
}

# --- the ignore file leaves repos/ searchable ---
if grep -qx 'repos/\?' "$SOURCE_ROOT/.gitignore" || grep -qx '/repos/\?' "$SOURCE_ROOT/.gitignore"; then
  fail 'repos/ stays out of the ignore file'
else
  pass 'repos/ stays out of the ignore file'
fi
OUTPUT="$(cat "$SOURCE_ROOT/.gitignore")"
assert_has 'the ignore file explains why repos/ is not ignored' 'Not gitignored so search tools pick them up'

# --- both readers answer the same questions ---
new_workspace readers
write_config "$(sample_config | jq '.repos[0] += {verify: "make check", copyFiles: [".env", "config/local.json"]}')"
for reader in shell_reader python_reader; do
  $reader repos
  assert_eq "$reader lists repo names" $'backend\nfrontend' "$OUTPUT"
  $reader field backend verify
  assert_eq "$reader returns one field" 'make check' "$OUTPUT"
  $reader field backend copyFiles
  assert_eq "$reader returns a list one item per line" $'.env\nconfig/local.json' "$OUTPUT"
  $reader field frontend verify
  assert_eq "$reader reads a missing optional field as empty" '0:' "$STATUS:$OUTPUT"
  $reader protected-branches
  assert_eq "$reader returns the protected branches" $'main\nmaster\nstaging' "$OUTPUT"
  $reader field nope url
  assert_eq "$reader names an unknown repo" '1:workspace.json: no repo named "nope"' "$STATUS:$OUTPUT"
done
write_config "$(sample_config | jq 'del(.protectedBranches)')"
for reader in shell_reader python_reader; do
  $reader protected-branches
  assert_eq "$reader defaults the protected branches to main and master" $'main\nmaster' "$OUTPUT"
done

# --- both readers fail with one clear line ---
# Asserts a reader exits non-zero with exactly one line that holds the reason.
expect_config_error() {
  local reader="$1" label="$2" needle="$3"
  $reader repos
  if [[ "$STATUS" -ne 0 && "$OUTPUT" == *"$needle"* && "$OUTPUT" != *$'\n'* ]]; then
    pass "$reader fails on $label"
  else
    fail "$reader fails on $label: status $STATUS, output [$OUTPUT]"
  fi
}

for reader in shell_reader python_reader; do
  new_workspace "errors-$reader"
  rm "$WS/workspace.json"
  expect_config_error $reader 'a missing file' 'workspace.json: not found'
  write_config '{"repos": ['
  expect_config_error $reader 'invalid JSON' 'workspace.json: not valid JSON'
  write_config '{"repos": ["backend", {"name": "frontend", "url": "x"}]}'
  expect_config_error $reader 'a repo that is not an object' 'repo 1 is not an object'
  write_config '{"repos": [{"url": "x"}]}'
  expect_config_error $reader 'a repo without name' 'repo 1 has no "name"'
  write_config '{"repos": [{"name": "backend"}]}'
  expect_config_error $reader 'a repo without url' 'repo "backend" has no "url"'
  write_config '{"repos": [{"name": "backend", "url": "a"}, {"name": "backend", "url": "b"}]}'
  expect_config_error $reader 'a duplicate name' 'repo name "backend" appears more than once'
  write_config '{"repos": [{"name": "group/backend", "url": "a"}]}'
  expect_config_error $reader 'a name with a slash' 'repo name "group/backend" contains a slash'
  write_config '{"repos": {}}'
  expect_config_error $reader 'repos that are not a list' '"repos" is missing or not a list'
done

# --- setup clones every repo, then skips what is already there ---
new_workspace setup
run "$WS/scripts/setup.sh"
assert_eq 'setup exits 0' 0 "$STATUS"
assert_eq 'setup clones backend' 'backend' "$(cat "$WS/repos/backend/README.md" 2> /dev/null)"
assert_eq 'setup clones frontend' 'frontend' "$(cat "$WS/repos/frontend/README.md" 2> /dev/null)"
run "$WS/scripts/setup.sh"
assert_eq 'setup again exits 0' 0 "$STATUS"
assert_has 'setup skips a cloned repo' 'skip  repos/backend (already cloned)'
assert_lacks 'setup clones nothing twice' 'clone repos/'

write_config "$(sample_config | jq '.repos[1].url = "'"$WORK"'/nowhere.git"')"
rm -rf "$WS/repos/frontend"
run "$WS/scripts/setup.sh"
assert_eq 'a failed clone fails setup' 1 "$STATUS"
assert_has 'setup names the failed clone' 'FAIL  repos/frontend'

write_config '{"repos": [{"name": "backend"}]}'
run "$WS/scripts/setup.sh"
assert_eq 'setup stops on a broken config' '1' "$STATUS"
assert_has 'setup shows the reader error' 'repo "backend" has no "url"'

# --- setup names each missing tool ---
# A PATH holding only the tools a case keeps, so the others are missing.
#
# @param $@ the tool names to keep
tools_only() {
  local tool
  TOOLS="$WORK/tools-$RANDOM"
  mkdir -p "$TOOLS"
  ln -s "$(command -v dirname)" "$TOOLS/dirname"
  ln -s "$(command -v bash)" "$TOOLS/bash"
  for tool in "$@"; do
    cp "$STUB_BIN/claude" "$TOOLS/$tool"
  done
  [[ " $* " == *" gh "* ]] && cp "$STUB_BIN/gh" "$TOOLS/gh"
  return 0
}

new_workspace tools
BASH_PATH="$(command -v bash)"
tools_only git gh
set +e
OUTPUT="$(cd "$WS" && PATH="$TOOLS" "$BASH_PATH" scripts/setup.sh 2>&1)"
STATUS=$?
set -e
assert_eq 'missing tools fail setup' 1 "$STATUS"
assert_has 'setup names jq' 'missing: jq'
assert_has 'setup names python3' 'missing: python3'
assert_has 'setup names Claude Code' 'missing: claude (Claude Code)'
assert_lacks 'setup does not name a tool that is there' 'missing: git'
if [[ -d "$WS/repos" ]]; then
  fail 'setup clones nothing when a tool is missing'
else
  pass 'setup clones nothing when a tool is missing'
fi

tools_only jq python3 claude
set +e
OUTPUT="$(cd "$WS" && PATH="$TOOLS" "$BASH_PATH" scripts/setup.sh 2>&1)"
STATUS=$?
set -e
assert_has 'setup names git' 'missing: git'
assert_has 'setup names gh' 'missing: gh (GitHub CLI)'

set +e
OUTPUT="$(cd "$WS" && GH_SIGNED_OUT=1 PATH="$STUB_BIN:$PATH" scripts/setup.sh 2>&1)"
STATUS=$?
set -e
assert_eq 'a signed-out gh fails setup' 1 "$STATUS"
assert_has 'setup names a signed-out gh' 'missing: a signed-in gh: run gh auth login'

# --- update pulls every clone in the config and reports each ---
new_workspace update
run "$WS/scripts/setup.sh"
echo "second" >> "$WORK/seed-backend/README.md"
git -C "$WORK/seed-backend" commit --quiet -am "second"
git -C "$WORK/seed-backend" push --quiet origin main
run "$WS/scripts/update.sh"
assert_eq 'update exits 0' 0 "$STATUS"
assert_has 'update reports backend' 'ok   repos/backend (main)'
assert_has 'update reports frontend' 'ok   repos/frontend (main)'
assert_eq 'update pulls the new commit' $'backend\nsecond' "$(cat "$WS/repos/backend/README.md")"

git -C "$WS/repos/frontend" checkout --quiet -b side
echo "side" >> "$WS/repos/frontend/README.md"
git -C "$WS/repos/frontend" commit --quiet -am "side"
echo "local edit" >> "$WS/repos/frontend/README.md"
run "$WS/scripts/update.sh"
assert_eq 'a skipped repo fails update' 1 "$STATUS"
assert_has 'update keeps going after a skip' 'ok   repos/backend (main)'
assert_has 'update skips a repo it cannot switch' 'SKIP repos/frontend: could not switch to main'
git -C "$WS/repos/frontend" checkout --quiet -- README.md

write_config "$(sample_config | jq '.repos += [{name: "extra", url: "x"}]')"
run "$WS/scripts/update.sh"
assert_has 'update reports a repo that is not cloned' 'SKIP repos/extra: not cloned, run ./scripts/setup.sh'

echo
if [[ "$FAILURES" -gt 0 ]]; then
  echo "$FAILURES check(s) failed."
  exit 1
fi
echo "All checks passed."
