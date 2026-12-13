#!/usr/bin/env bash
# Fixture checks for batch-ralph.sh, manual-worktree.sh and the worktree handling
# in ralph-once.sh. Status reads markdown in a temp main checkout. start, rerun,
# stop and clean use tiny git repos named after the sample config's backend and
# frontend, a stub afk-ralph that records the slug and never starts an agent, a
# stub install and env command that log what they were given, and stub claude,
# gh and docker that only record a call.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
PIDS="$WORK/pids"
FAILURES=0
CALLS=""

# A user's commit hooks and GIT_DIR must not apply to fixture repos.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS || true
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$WORK/empty-gitconfig"
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=Ralph
export GIT_AUTHOR_EMAIL=ralph@example.com
export GIT_COMMITTER_NAME=Ralph
export GIT_COMMITTER_EMAIL=ralph@example.com
: > "$PIDS"
: > "$GIT_CONFIG_GLOBAL"

cleanup() {
  local pid
  if [[ -n "${CALLS:-}" && -f "$CALLS" ]]; then
    while IFS= read -r pid; do
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
    done < <(sed -n 's/.* pid=\([0-9][0-9]*\)$/\1/p' "$CALLS")
  fi
  if [[ -f "$PIDS" ]]; then
    while IFS= read -r pid; do
      [[ "$pid" =~ ^[0-9]+$ ]] || continue
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
    done < "$PIDS"
  fi
  case "${WORK:-}" in
    /var/folders/*|/private/var/folders/*|/tmp/*|/private/tmp/*)
      rm -rf "$WORK"
      ;;
  esac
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

assert_missing() {
  local label="$1" path="$2"
  if [[ -e "$path" ]]; then
    fail "$label: $path exists"
  else
    pass "$label"
  fi
}

run_cmd() {
  local script="$1"
  shift
  set +e
  OUTPUT="$("$script" "$@" 2>&1)"
  CODE=$?
  set -e
}

install_batch() {
  local dest="$1"
  mkdir -p "$dest"
  cp "$SOURCE_DIR/batch-ralph.sh" "$dest/batch-ralph.sh"
  cp "$SOURCE_DIR/manual-worktree.sh" "$dest/manual-worktree.sh"
  cp "$SOURCE_DIR/ralph-worktree.sh" "$dest/ralph-worktree.sh"
  cp "$SOURCE_DIR/ralph-ticket-status.sh" "$dest/ralph-ticket-status.sh"
  cp "$SOURCE_DIR/ticket-lint.sh" "$dest/ticket-lint.sh"
  install_config "$dest"
  chmod +x "$dest/batch-ralph.sh" "$dest/manual-worktree.sh"
}

# The scripts read the repo names and fields through config.sh from the
# workspace.json one level above the scripts folder. The fixture writes its
# own, so backend and frontend hold whatever the workspace itself lists.
#
# @param $1 the fixture's scripts folder
install_config() {
  cp "$SOURCE_DIR/config.sh" "$1/config.sh"
  cat > "$1/../workspace.json" << 'EOF'
{
  "protectedBranches": ["main", "master", "staging"],
  "repos": [
    {"name": "backend", "url": "https://github.com/your-org/backend.git"},
    {"name": "frontend", "url": "https://github.com/your-org/frontend.git"}
  ]
}
EOF
}

# A ticket the lint accepts. Status-only write_issue tickets are for status,
# which does not lint.
ready_ticket() {
  printf '# 01\n\nStatus: ready-for-agent\n\nRepo: backend\n\n**Blocked by:** None\n\n**Verification:** Run tests\n\n- [ ] Done\n'
}

write_issue() {
  local dir="$1" name="$2" status="$3"
  mkdir -p "$dir"
  printf '# %s\n\nStatus: %s\n' "$name" "$status" > "$dir/$name"
}

slug_count() {
  local slug="$1" line count=0
  if [[ ! -f "$CALLS" ]]; then
    printf '0'
    return 0
  fi
  while IFS= read -r line; do
    if [[ "$line" == "slug=${slug} "* ]]; then
      count=$((count + 1))
    fi
  done < "$CALLS"
  printf '%s' "$count"
}

latest_line() {
  local slug="$1" line found=""
  while IFS= read -r line; do
    if [[ "$line" == "slug=${slug} "* ]]; then
      found="$line"
    fi
  done < "$CALLS"
  printf '%s' "$found"
}

wait_count() {
  local slug="$1" expected="$2" i got
  for i in $(seq 1 25); do
    got="$(slug_count "$slug")"
    if [[ "$got" == "$expected" ]]; then
      return 0
    fi
    sleep 0.2
  done
  fail "timed out waiting for $slug count $expected (got $(slug_count "$slug"))"
  printf '%s\n' "$(cat "$CALLS" 2>/dev/null || true)" >&2
  return 1
}

wait_dead() {
  local pid="$1" i
  for i in $(seq 1 25); do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.2
  done
  fail "pid $pid still alive"
  return 1
}

stop_slug() {
  local pid
  pid="$(latest_line "$1")"
  pid="${pid##* pid=}"
  kill "$pid" 2>/dev/null || true
  pkill -P "$pid" 2>/dev/null || true
  wait_dead "$pid"
}

latest_pid() {
  local line
  line="$(latest_line "$1")"
  printf '%s' "${line##* pid=}"
}

env_value() {
  sed -n "s/^$2=//p" "$1"
}

# --- status: four fixture slugs, four words, tickets from the main checkout ---

STATUS_ROOT="$WORK/status-case/ws"
STATUS_TREES="$STATUS_ROOT/worktrees"
install_batch "$STATUS_ROOT/scripts"
STATUS_SCRIPT="$STATUS_ROOT/scripts/batch-ralph.sh"

write_issue "$STATUS_ROOT/.scratch/blocked-slug/issues" "01-ready.md" "ready-for-agent"
write_issue "$STATUS_ROOT/.scratch/blocked-slug/issues" "02-blocked.md" "blocked-by-agent"
# Nothing the agent can pick: a human ticket and a plain blocked one wait on you.
write_issue "$STATUS_ROOT/.scratch/waiting-slug/issues" "01-done.md" "done"
write_issue "$STATUS_ROOT/.scratch/waiting-slug/issues" "9-human.md" "ready-for-human"
write_issue "$STATUS_ROOT/.scratch/waiting-slug/issues" "10-held.md" "blocked"
write_issue "$STATUS_ROOT/.scratch/running-slug/issues" "01-open.md" "ready-for-agent"
write_issue "$STATUS_ROOT/.scratch/done-slug/issues" "01-done.md" "done"
write_issue "$STATUS_ROOT/.scratch/done-slug/issues" "02-skip.md" "wontfix"
mkdir -p "$STATUS_TREES/blocked-slug" "$STATUS_TREES/waiting-slug" "$STATUS_TREES/done-slug"
# A ticket under a worktree is nothing the loop reads, so it must not decide.
write_issue "$STATUS_TREES/done-slug/.scratch/done-slug/issues" "01-done.md" "blocked-by-agent"
# pid 1 is alive and is not afk-ralph, so a recycled pid must not count.
mkdir -p "$STATUS_TREES/running-slug/.batch-ralph"
printf '1\n' > "$STATUS_TREES/running-slug/.batch-ralph/pid"
# The slot claims sit beside the slugs and are no slug of their own.
mkdir -p "$STATUS_TREES/.slots"

run_cmd "$STATUS_SCRIPT" status
assert_eq "status exit" "0" "$CODE"
assert_eq "status four words" "blocked-slug: blocked
done-slug: done
running-slug: stopped (agent not running)
waiting-slug: waiting on you" "$OUTPUT"

# Same running slug with a live afk-ralph process drops the dead-agent note.
cat > "$STATUS_TREES/running-slug/afk-ralph.sh" << 'EOF'
#!/usr/bin/env bash
child=""
trap '[[ -n "${child:-}" ]] && kill "$child" 2>/dev/null; exit 0' TERM INT
sleep 120 &
child=$!
wait "$child"
EOF
chmod +x "$STATUS_TREES/running-slug/afk-ralph.sh"
"$STATUS_TREES/running-slug/afk-ralph.sh" running-slug &
RUNNING_PID="$!"
printf '%s\n' "$RUNNING_PID" > "$STATUS_TREES/running-slug/.batch-ralph/pid"
printf '%s\n' "$RUNNING_PID" >> "$PIDS"

live_seen=0
live_i=0
for live_i in $(seq 1 25); do
  run_cmd "$STATUS_SCRIPT" status
  if printf '%s\n' "$OUTPUT" | grep -F -x 'running-slug: in progress' >/dev/null; then
    live_seen=1
    break
  fi
  sleep 0.2
done
if [[ "$live_seen" -eq 1 ]]; then
  pass "live agent is in progress"
else
  fail "live agent did not report in progress"
  printf '%s\n' "$OUTPUT" >&2
fi
assert_lacks "live agent is not marked dead" "running-slug: stopped"
assert_has "blocked slug unchanged while another is live" "blocked-slug: blocked"

# --- status adds the current ticket and stage from the log ---

cat > "$STATUS_TREES/running-slug/.batch-ralph/afk-ralph.log" << 'EOF'
=== Ralph iteration 2/20 (slug=running-slug) ===
[ralph] stage implementer: 01-earlier.md
[ralph] step 1: reading the ticket
[ralph] stage reviewer: 01-open.md
[ralph] stage reviewer left no commits on feat/running-slug, ending the iteration
EOF
mkdir -p "$STATUS_TREES/blocked-slug/.batch-ralph" "$STATUS_TREES/done-slug/.batch-ralph" \
  "$STATUS_TREES/waiting-slug/.batch-ralph"
printf '[ralph] stage implementer: 02-blocked.md\n' > "$STATUS_TREES/blocked-slug/.batch-ralph/afk-ralph.log"
printf '[ralph] stage reviewer: 01-done.md\n' > "$STATUS_TREES/done-slug/.batch-ralph/afk-ralph.log"
# The log's last ticket is finished, and what waits on you is the next one.
printf '[ralph] stage reviewer: 01-done.md\n' > "$STATUS_TREES/waiting-slug/.batch-ralph/afk-ralph.log"

run_cmd "$STATUS_SCRIPT" status
assert_eq "status names the ticket and stage" "blocked-slug: blocked (02-blocked.md, implementer)
done-slug: done
running-slug: in progress (01-open.md, reviewer)
waiting-slug: waiting on you" "$OUTPUT"

RUNNING_LOG="$STATUS_TREES/running-slug/.batch-ralph/afk-ralph.log"
printf '[ralph] stage reviewer: 01-open.md\n[ralph] usage limit hit in stage reviewer, waiting for the reset\n' > "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "a live agent waiting on the usage limit says so" \
  "running-slug: in progress (01-open.md, reviewer, waiting for the usage limit to reset)"
printf '[ralph] usage limit reset, resuming stage reviewer\n' >> "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "a resumed stage drops the wait" "running-slug: in progress (01-open.md, reviewer)"

kill "$RUNNING_PID" 2>/dev/null || true
pkill -P "$RUNNING_PID" 2>/dev/null || true
wait_dead "$RUNNING_PID"

# --- a slug with no agent is stopped, with the reason the log gives ---

printf '[ralph] stage reviewer: 01-open.md\n' > "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "a dead agent with no reason keeps its ticket and stage" \
  "running-slug: stopped (01-open.md, reviewer, agent not running)"
assert_lacks "a dead agent is not in progress" "running-slug: in progress"

printf '[ralph] stage reviewer: 01-open.md\n[ralph] stage reviewer left no commits on feat/running-slug, ending the iteration\n' > "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "a stage with no commits is the reason" "running-slug: stopped (01-open.md, the last stage left no commits)"

printf '[ralph] stage reviewer: 01-open.md\n[ralph] usage limit hit in stage reviewer, waiting for the reset\n[ralph] usage limit: no reset within 21600s, stopping\n' > "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "a usage limit that never reset is the reason" "running-slug: stopped (01-open.md, usage limit)"

printf '[ralph] stage reviewer: 01-open.md\n[ralph] 01-open.md stays ready-for-agent: open criteria remain\n' > "$RUNNING_LOG"
printf '# 01-open.md\n\nStatus: ready-for-agent\n\n- [x] First\n- [ ] Second\n\n## Comments\n\nOpen:\n- [ ] Second\n' \
  > "$STATUS_ROOT/.scratch/running-slug/issues/01-open.md"
run_cmd "$STATUS_SCRIPT" status
assert_has "one unticked box is the reason" "running-slug: stopped (01-open.md, 1 acceptance box unticked)"

printf '# 01-open.md\n\nStatus: ready-for-agent\n\n- [ ] First\n- [ ] Second\n- [x] Third\n' \
  > "$STATUS_ROOT/.scratch/running-slug/issues/01-open.md"
run_cmd "$STATUS_SCRIPT" status
assert_has "several unticked boxes are counted" "running-slug: stopped (01-open.md, 2 acceptance boxes unticked)"

# A clue from an earlier ticket must not explain this one.
printf '[ralph] stage reviewer: 00-earlier.md\n[ralph] 00-earlier.md stays ready-for-agent: open criteria remain\n[ralph] stage implementer: 01-open.md\n' > "$RUNNING_LOG"
run_cmd "$STATUS_SCRIPT" status
assert_has "an earlier ticket's reason is not reused" "running-slug: stopped (01-open.md, implementer, agent not running)"

# --- start and rerun against fixture repos ---

GIT_CASE="$WORK/git-case"
ROOT="$GIT_CASE/ws"
CALLS="$GIT_CASE/calls.log"
INSTALLS="$GIT_CASE/installs.log"
ENV_LOG="$GIT_CASE/env.log"
OUTSIDE_LOG="$GIT_CASE/outside.log"
BATCH="$ROOT/scripts/batch-ralph.sh"
MANUAL="$ROOT/scripts/manual-worktree.sh"
STUB_TOOLS="$GIT_CASE/bin"
install_batch "$ROOT/scripts"
mkdir -p "$ROOT/.scratch/alpha/issues" "$ROOT/.scratch/beta/issues" "$STUB_TOOLS"
: > "$INSTALLS"
: > "$ENV_LOG"
: > "$OUTSIDE_LOG"

# The sample config with the new fields: backend sets all of them, frontend
# copies one file and leaves install and the env commands empty.
FULL_CONFIG="$(jq '
  .repos |= map(
    if .name == "backend" then
      . + {install: "fake-install", copyFiles: [".env", "config/local.json", "missing.env"],
           envSetup: "env-hook setup", envTeardown: "env-hook teardown"}
    else
      . + {install: "", copyFiles: [".env"], envSetup: "", envTeardown: ""}
    end)
' "$ROOT/workspace.json")"
# The sample config as written, its repos holding nothing but a name and a url.
PLAIN_CONFIG="$(cat "$ROOT/workspace.json")"
printf '%s\n' "$FULL_CONFIG" > "$ROOT/workspace.json"

# The stage line comes first, so a slug that shows up in calls.log has its log.
cat > "$ROOT/scripts/afk-ralph.sh" << EOF
#!/usr/bin/env bash
child=""
trap '[[ -n "\${child:-}" ]] && kill "\$child" 2>/dev/null; exit 0' TERM INT
printf '[ralph] stage implementer: 01-one.md\n'
printf 'slug=%s worktree=%s cwd=%s pid=%s\n' "\${1-}" "\${RALPH_WORKTREE-}" "\$(pwd)" "\$\$" >> "$CALLS"
if [[ -n "\${STUB_IGNORE_TERM:-}" ]]; then
  ( trap '' TERM; exec sleep 120 ) &
else
  sleep 120 &
fi
child=\$!
wait "\$child"
EOF
chmod +x "$ROOT/scripts/afk-ralph.sh"

# The repo's install command, failing only in the folder a case names.
cat > "$STUB_TOOLS/fake-install" << EOF
#!/usr/bin/env bash
printf 'install cwd=%s\n' "\$(pwd)" >> "$INSTALLS"
[[ "\$(pwd)" != "\${FAIL_INSTALL_IN:-}" ]]
EOF

# The repo's envSetup and envTeardown, failing only for the "<field> <folder>"
# a case names.
cat > "$STUB_TOOLS/env-hook" << EOF
#!/usr/bin/env bash
printf '%s epic=%s slot=%s worktree=%s cwd=%s\n' "\$1" "\${EPIC_NAME-}" "\${EPIC_SLOT-}" "\${EPIC_WORKTREE-}" "\$(pwd)" >> "$ENV_LOG"
[[ "\$1 \$(pwd)" != "\${FAIL_ENV:-}" ]]
EOF

# Batch Ralph has no reason to call these, so any call is recorded and shows.
for tool in claude gh docker; do
  cat > "$STUB_TOOLS/$tool" << EOF
#!/usr/bin/env bash
printf '%s %s\n' "$tool" "\$*" >> "$OUTSIDE_LOG"
EOF
done
chmod +x "$STUB_TOOLS"/*
export PATH="$STUB_TOOLS:$PATH"

# The slot an epic's last envSetup was given.
setup_slot() {
  sed -n "s/^setup epic=$1 slot=\([0-9]*\) .*/\1/p" "$ENV_LOG" | tail -n 1
}

# How many times a field ran for an epic.
env_count() {
  grep -c "^$1 epic=$2 " "$ENV_LOG" || true
}

# The slot a claim file holds for an epic, empty when it holds none.
held_slot() {
  local claim
  for claim in "$ROOT/worktrees/.slots"/*; do
    [[ -f "$claim" ]] || continue
    if [[ "$(cat "$claim")" == "$1" ]]; then
      basename "$claim"
    fi
  done
}

# A workspace repo of its own, so a workspace worktree would show up in its list.
git -C "$ROOT" init -q -b main
git -C "$ROOT" add scripts/afk-ralph.sh
git -C "$ROOT" commit -q -m fixture

init_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  printf 'seed\n' > "$dir/README"
  # As in a real repo, or every worktree would count as dirty and refuse clean.
  printf '.env\nconfig/local.json\n' > "$dir/.gitignore"
  git -C "$dir" add .
  git -C "$dir" commit -q -m seed
}

init_repo "$ROOT/repos/backend"
git -C "$ROOT/repos/backend" checkout -q -b feat/alpha
printf 'keep\n' > "$ROOT/repos/backend/marker.txt"
git -C "$ROOT/repos/backend" add marker.txt
git -C "$ROOT/repos/backend" commit -q -m marker
MARKER="$(git -C "$ROOT/repos/backend" rev-parse HEAD)"
git -C "$ROOT/repos/backend" checkout -q main
init_repo "$ROOT/repos/frontend"
# Untracked, as real env files are: a worktree only has them if start copies them.
MAIN_BACKEND_ENV='API_SECRET=main'
printf '%s\n' "$MAIN_BACKEND_ENV" > "$ROOT/repos/backend/.env"
mkdir -p "$ROOT/repos/backend/config"
printf '{"local": true}\n' > "$ROOT/repos/backend/config/local.json"
printf 'FRONTEND_SECRET=main\n' > "$ROOT/repos/frontend/.env"
{ ready_ticket; printf 'note=original\n'; } > "$ROOT/.scratch/alpha/issues/01-one.md"
ready_ticket > "$ROOT/.scratch/beta/issues/01-one.md"

run_cmd "$BATCH" start 'Bad'
assert_eq "invalid slug exit" "1" "$CODE"
assert_has "invalid slug message" "invalid slug"
assert_missing "invalid slug created no worktrees" "$ROOT/worktrees"

# 49 characters: a name an envSetup builds from it could be cut.
run_cmd "$BATCH" start "$(printf 'a%.0s' $(seq 1 49))"
assert_eq "a slug too long exit" "1" "$CODE"
assert_has "a slug too long message" "invalid slug"
assert_missing "a slug too long created no worktrees" "$ROOT/worktrees"

run_cmd "$BATCH" start alpha beta
assert_eq "start exit" "0" "$CODE"
assert_has "start names alpha" "batch-ralph: started alpha"
assert_has "start names beta" "batch-ralph: started beta"
wait_count alpha 1
wait_count beta 1

WT_ALPHA="$ROOT/worktrees/alpha"
WT_BETA="$ROOT/worktrees/beta"
EXPECTED_CWD="$(cd "$ROOT" && pwd)"
ALPHA_LINE="$(latest_line alpha)"
BETA_LINE="$(latest_line beta)"
if [[ "$ALPHA_LINE" == *" worktree=$WT_ALPHA cwd=${EXPECTED_CWD} "* ]]; then
  pass "alpha launches from the main checkout with its worktree path"
else
  fail "alpha launch line: $ALPHA_LINE"
fi
if [[ "$BETA_LINE" == *" worktree=$WT_BETA cwd=${EXPECTED_CWD} "* ]]; then
  pass "beta launches from the main checkout with its worktree path"
else
  fail "beta launch line: $BETA_LINE"
fi

if [[ -e "$WT_ALPHA/repos/backend/.git" && -e "$WT_ALPHA/repos/frontend/.git" ]]; then
  pass "alpha has a worktree per repo in the config"
else
  fail "alpha worktree layout is missing"
fi
if [[ -e "$WT_BETA/repos/backend/.git" && -e "$WT_BETA/repos/frontend/.git" ]]; then
  pass "beta has a worktree per repo in the config"
else
  fail "beta worktree layout is missing"
fi

# No workspace worktree: no checkout of it, and nothing copied from the main one.
assert_eq "the workspace has no worktree" "1" "$(git -C "$ROOT" worktree list --porcelain | grep -c '^worktree ')"
assert_missing "the slug folder is no checkout" "$WT_ALPHA/.git"
assert_missing "the slug folder has no scripts" "$WT_ALPHA/scripts"
assert_missing "the slug folder has no tickets" "$WT_ALPHA/.scratch"

assert_eq "alpha backend branch" "feat/alpha" "$(git -C "$WT_ALPHA/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "alpha frontend branch" "feat/alpha" "$(git -C "$WT_ALPHA/repos/frontend" rev-parse --abbrev-ref HEAD)"
assert_eq "beta backend branch" "feat/beta" "$(git -C "$WT_BETA/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "beta frontend branch" "feat/beta" "$(git -C "$WT_BETA/repos/frontend" rev-parse --abbrev-ref HEAD)"
assert_eq "primary backend stays main" "main" "$(git -C "$ROOT/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "existing feat/alpha is not reset" "$MARKER" "$(git -C "$WT_ALPHA/repos/backend" rev-parse HEAD)"
if grep -q '^keep$' "$WT_ALPHA/repos/backend/marker.txt"; then
  pass "alpha backend worktree has the existing commit"
else
  fail "marker missing from alpha backend worktree"
fi
assert_missing "beta backend worktree did not take alpha's branch" "$WT_BETA/repos/backend/marker.txt"

# --- copyFiles: each listed file that exists is copied, a missing one is reported ---

assert_eq "backend env is copied" "main" "$(env_value "$WT_ALPHA/repos/backend/.env" API_SECRET)"
assert_eq "a file in a subfolder is copied" '{"local": true}' "$(cat "$WT_BETA/repos/backend/config/local.json")"
assert_eq "frontend env is copied" "FRONTEND_SECRET=main" "$(cat "$WT_BETA/repos/frontend/.env")"
assert_missing "a file frontend does not list is not copied" "$WT_ALPHA/repos/frontend/config/local.json"
assert_missing "a missing file is not made up" "$WT_ALPHA/repos/backend/missing.env"
assert_has "a missing file is reported" "repos/backend has no missing.env to copy, skipped"

# --- install runs where it is set and is skipped where it is empty ---

OUTPUT="$(cat "$INSTALLS")"
assert_has "backend installs in alpha's worktree" "install cwd=$WT_ALPHA/repos/backend"
assert_has "backend installs in beta's worktree" "install cwd=$WT_BETA/repos/backend"
assert_lacks "an empty install runs nothing" "repos/frontend"
assert_lacks "nothing installs in the main checkout" "cwd=$ROOT/repos"
assert_eq "one install per repo per slug" "2" "$(wc -l < "$INSTALLS" | tr -d ' ')"

# --- envSetup gets the epic, its slot and the worktree, and slots differ ---

OUTPUT="$(cat "$ENV_LOG")"
ALPHA_SLOT="$(setup_slot alpha)"
BETA_SLOT="$(setup_slot beta)"
assert_has "alpha's envSetup runs in its backend worktree" \
  "setup epic=alpha slot=$ALPHA_SLOT worktree=$WT_ALPHA/repos/backend cwd=$WT_ALPHA/repos/backend"
assert_has "beta's envSetup runs in its backend worktree" \
  "setup epic=beta slot=$BETA_SLOT worktree=$WT_BETA/repos/backend cwd=$WT_BETA/repos/backend"
assert_eq "slots count from 1 in start order" "1 2" "$ALPHA_SLOT $BETA_SLOT"
assert_lacks "an empty envSetup runs nothing" "repos/frontend"
assert_lacks "start runs no teardown" "teardown"
assert_eq "alpha holds its slot" "$ALPHA_SLOT" "$(held_slot alpha)"
assert_eq "the main checkout's env is untouched" "$MAIN_BACKEND_ENV" "$(cat "$ROOT/repos/backend/.env")"

# --- status reads main-checkout tickets while two slugs run ---

run_cmd "$BATCH" status
assert_eq "status shows both running slugs" "alpha: in progress (01-one.md, implementer)
beta: in progress (01-one.md, implementer)" "$OUTPUT"

ready_ticket | sed 's/^Status: .*/Status: blocked-by-agent/' > "$ROOT/.scratch/alpha/issues/01-one.md"
run_cmd "$BATCH" status
assert_has "a status change in the main checkout shows at once" "alpha: blocked (01-one.md, implementer)"
{ ready_ticket; printf 'note=original\n'; } > "$ROOT/.scratch/alpha/issues/01-one.md"

# --- a second start leaves what the first one made ---

printf 'API_SECRET=slug\n' > "$WT_ALPHA/repos/backend/.env"
ALPHA_ENV_BEFORE="$(cat "$WT_ALPHA/repos/backend/.env")"
run_cmd "$BATCH" start alpha
assert_eq "second start exit" "0" "$CODE"
assert_has "second start leaves the live agent" "already running"
assert_eq "second start does not launch again" "1" "$(slug_count alpha)"
assert_eq "second start keeps the slug's copied file" "$ALPHA_ENV_BEFORE" "$(cat "$WT_ALPHA/repos/backend/.env")"
assert_eq "second start does not install under a live agent" "2" "$(wc -l < "$INSTALLS" | tr -d ' ')"
assert_eq "second start does not run envSetup again" "1" "$(env_count setup alpha)"
assert_eq "second start keeps the slot" "$ALPHA_SLOT" "$(held_slot alpha)"

# --- two epics started at the same moment get different slots ---

"$MANUAL" pair-one > /dev/null 2>&1 &
PAIR_ONE_PID=$!
"$MANUAL" pair-two > /dev/null 2>&1 &
PAIR_TWO_PID=$!
wait "$PAIR_ONE_PID" "$PAIR_TWO_PID" || true
PAIR_ONE_SLOT="$(held_slot pair-one)"
PAIR_TWO_SLOT="$(held_slot pair-two)"
if [[ -n "$PAIR_ONE_SLOT" && -n "$PAIR_TWO_SLOT" && "$PAIR_ONE_SLOT" != "$PAIR_TWO_SLOT" ]]; then
  pass "two epics started together get different slots"
else
  fail "two epics started together: slots [$PAIR_ONE_SLOT] and [$PAIR_TWO_SLOT]"
fi

# --- rerun restarts one slug ---

BETA_PID="$(latest_line beta)"
BETA_PID="${BETA_PID##* pid=}"
stop_slug alpha

run_cmd "$BATCH" status
assert_has "status sees alpha stopped" "alpha: stopped (01-one.md, implementer, agent not running)"

run_cmd "$BATCH" rerun alpha
assert_eq "rerun exit" "0" "$CODE"
assert_has "rerun names alpha" "batch-ralph: started alpha"
assert_lacks "rerun does not name beta" "beta"
wait_count alpha 2
assert_eq "rerun leaves beta's call count" "1" "$(slug_count beta)"
BETA_AFTER="$(latest_line beta)"
BETA_AFTER="${BETA_AFTER##* pid=}"
assert_eq "rerun leaves beta's pid" "$BETA_PID" "$BETA_AFTER"
if kill -0 "$BETA_PID" 2>/dev/null; then
  pass "beta is still running after rerun alpha"
else
  fail "beta died when alpha was rerun"
fi
assert_eq "rerun of a finished set does not run envSetup again" "1" "$(env_count setup alpha)"

stop_slug beta
run_cmd "$BATCH" rerun beta
assert_eq "rerun of a stopped slug exit" "0" "$CODE"
wait_count beta 2

run_cmd "$BATCH" rerun gamma
assert_eq "unknown rerun exit" "1" "$CODE"
assert_has "unknown rerun message" "no worktree for gamma"
assert_eq "unknown rerun leaves alpha" "2" "$(slug_count alpha)"
assert_eq "unknown rerun leaves beta" "2" "$(slug_count beta)"

run_cmd "$BATCH" start ghost
assert_eq "missing issues exit" "1" "$CODE"
assert_has "missing issues message" "no issues for ghost"
assert_eq "missing issues does not launch" "0" "$(slug_count ghost)"
assert_eq "missing issues leaves alpha" "2" "$(slug_count alpha)"
assert_missing "missing issues created no worktree" "$ROOT/worktrees/ghost"

# --- the ticket lint gates start and rerun, per slug ---

mkdir -p "$ROOT/.scratch/delta/issues" "$ROOT/.scratch/epsilon/issues"
ready_ticket | grep -v '^Repo:' > "$ROOT/.scratch/delta/issues/01-no-repo.md"
ready_ticket > "$ROOT/.scratch/epsilon/issues/01-one.md"
run_cmd "$BATCH" start delta epsilon
assert_eq "lint failure exit" "1" "$CODE"
assert_has "lint failure names the ticket" "ticket-lint: 01-no-repo.md: no Repo line"
assert_eq "lint failure does not launch" "0" "$(slug_count delta)"
assert_missing "lint failure created no worktree" "$ROOT/worktrees/delta"
assert_eq "lint failure takes no slot" "" "$(held_slot delta)"
assert_has "lint failure leaves the next slug" "batch-ralph: started epsilon"
wait_count epsilon 1

# rerun lints the main checkout's ticket, which is the one the agent reads.
stop_slug alpha
ready_ticket | grep -v '^Repo:' > "$ROOT/.scratch/alpha/issues/01-one.md"
run_cmd "$BATCH" rerun alpha
assert_eq "rerun lint failure exit" "1" "$CODE"
assert_has "rerun lint failure names the ticket" "ticket-lint: 01-one.md: no Repo line"
assert_eq "rerun lint failure does not launch" "2" "$(slug_count alpha)"

# --- a failed install stops that slug only, and the next start repeats it ---

mkdir -p "$ROOT/.scratch/zeta/issues" "$ROOT/.scratch/eta/issues"
ready_ticket > "$ROOT/.scratch/zeta/issues/01-one.md"
ready_ticket > "$ROOT/.scratch/eta/issues/01-one.md"
export FAIL_INSTALL_IN="$ROOT/worktrees/zeta/repos/backend"
run_cmd "$BATCH" start zeta eta
unset FAIL_INSTALL_IN
assert_eq "install failure exit" "1" "$CODE"
assert_has "install failure names the command" "install for repos/backend failed: fake-install"
assert_eq "install failure does not launch" "0" "$(slug_count zeta)"
assert_eq "install failure runs no envSetup" "0" "$(env_count setup zeta)"
assert_has "install failure leaves the next slug" "batch-ralph: started eta"
wait_count eta 1

run_cmd "$BATCH" start zeta
assert_eq "start after a failed install exit" "0" "$CODE"
wait_count zeta 1
assert_eq "a failed install runs again" "2" "$(grep -c "install cwd=$ROOT/worktrees/zeta/repos/backend" "$INSTALLS")"
assert_eq "the start after it runs envSetup" "1" "$(env_count setup zeta)"

# status shows such a slug as agent not running, so rerun has to finish the set.
mkdir -p "$ROOT/.scratch/iota/issues"
ready_ticket > "$ROOT/.scratch/iota/issues/01-one.md"
export FAIL_INSTALL_IN="$ROOT/worktrees/iota/repos/backend"
run_cmd "$BATCH" start iota
assert_eq "partial set start exit" "1" "$CODE"
assert_missing "a failed start stops before the next repo" "$ROOT/worktrees/iota/repos/frontend"
run_cmd "$BATCH" rerun iota
assert_eq "rerun with a failing install exit" "1" "$CODE"
assert_eq "rerun does not launch over a partial set" "0" "$(slug_count iota)"
unset FAIL_INSTALL_IN
run_cmd "$BATCH" rerun iota
assert_eq "rerun after a failed start exit" "0" "$CODE"
wait_count iota 1
assert_eq "rerun repeats the failed install" "3" "$(grep -c "install cwd=$ROOT/worktrees/iota/repos/backend" "$INSTALLS")"
assert_eq "rerun adds the missing worktree" "feat/iota" "$(git -C "$ROOT/worktrees/iota/repos/frontend" rev-parse --abbrev-ref HEAD)"
assert_eq "rerun copies the missing worktree's files" "FRONTEND_SECRET=main" "$(cat "$ROOT/worktrees/iota/repos/frontend/.env")"

# --- a failing envSetup stops its own epic and names the command ---

mkdir -p "$ROOT/.scratch/kappa/issues" "$ROOT/.scratch/lambda/issues"
ready_ticket > "$ROOT/.scratch/kappa/issues/01-one.md"
ready_ticket > "$ROOT/.scratch/lambda/issues/01-one.md"
KAPPA="$ROOT/worktrees/kappa"
export FAIL_ENV="setup $KAPPA/repos/backend"
run_cmd "$BATCH" start kappa lambda
unset FAIL_ENV
assert_eq "envSetup failure exit" "1" "$CODE"
assert_has "envSetup failure names the command" "envSetup for repos/backend failed: env-hook setup"
assert_eq "envSetup failure does not launch" "0" "$(slug_count kappa)"
assert_has "envSetup failure leaves the next slug" "batch-ralph: started lambda"
wait_count lambda 1
KAPPA_SLOT="$(setup_slot kappa)"
assert_eq "a failed envSetup keeps its slot" "$KAPPA_SLOT" "$(held_slot kappa)"

run_cmd "$BATCH" rerun kappa
assert_eq "rerun after a failed envSetup exit" "0" "$CODE"
wait_count kappa 1
assert_eq "rerun repeats the failed envSetup" "2" "$(env_count setup kappa)"
assert_eq "rerun keeps the slot" "$KAPPA_SLOT" "$(setup_slot kappa)"
assert_eq "rerun installs nothing again" "1" "$(grep -c "install cwd=$KAPPA/repos/backend" "$INSTALLS")"

# --- the manual helper makes the same set from the config and launches nothing ---

run_cmd "$MANUAL"
assert_eq "manual helper usage exit" "2" "$CODE"
run_cmd "$MANUAL" 'Bad'
assert_eq "manual helper invalid slug exit" "1" "$CODE"
assert_has "manual helper invalid slug message" "invalid slug"

run_cmd "$MANUAL" theta
assert_eq "manual helper exit" "0" "$CODE"
assert_has "manual helper names the backend checkout" "$ROOT/worktrees/theta/repos/backend"
assert_has "manual helper names the frontend checkout" "$ROOT/worktrees/theta/repos/frontend"
assert_has "manual helper names the session root" "Start the session from $ROOT"
assert_eq "manual backend branch" "feat/theta" "$(git -C "$ROOT/worktrees/theta/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "manual frontend branch" "feat/theta" "$(git -C "$ROOT/worktrees/theta/repos/frontend" rev-parse --abbrev-ref HEAD)"
assert_eq "manual files are copied" "main" "$(env_value "$ROOT/worktrees/theta/repos/backend/.env" API_SECRET)"
assert_eq "manual set installs" "1" "$(grep -c "cwd=$ROOT/worktrees/theta/repos" "$INSTALLS")"
assert_eq "manual set runs envSetup" "1" "$(env_count setup theta)"
assert_eq "manual helper launches nothing" "0" "$(slug_count theta)"
assert_eq "the workspace still has no worktree" "1" "$(git -C "$ROOT" worktree list --porcelain | grep -c '^worktree ')"

run_cmd "$MANUAL" theta
assert_eq "manual helper runs again" "0" "$CODE"
assert_eq "a second run installs nothing" "1" "$(grep -c "cwd=$ROOT/worktrees/theta/repos" "$INSTALLS")"
assert_eq "a second run runs no envSetup" "1" "$(env_count setup theta)"

# The repo list comes from the config: a third repo there gets a worktree too.
init_repo "$ROOT/repos/mobile"
jq '.repos += [{"name": "mobile", "url": "u"}]' <<< "$FULL_CONFIG" > "$ROOT/workspace.json"
run_cmd "$MANUAL" omicron
printf '%s\n' "$FULL_CONFIG" > "$ROOT/workspace.json"
assert_eq "a third repo exit" "0" "$CODE"
assert_has "the manual helper names a third repo" "$ROOT/worktrees/omicron/repos/mobile"
assert_eq "a third repo gets its branch" "feat/omicron" "$(git -C "$ROOT/worktrees/omicron/repos/mobile" rev-parse --abbrev-ref HEAD)"

# --- with the new fields empty, nothing extra happens ---

printf '%s\n' "$PLAIN_CONFIG" > "$ROOT/workspace.json"
INSTALLS_BEFORE="$(wc -l < "$INSTALLS" | tr -d ' ')"
ENV_BEFORE="$(wc -l < "$ENV_LOG" | tr -d ' ')"
run_cmd "$MANUAL" plain
assert_eq "an empty config exit" "0" "$CODE"
assert_eq "an empty config makes the worktrees" "feat/plain" "$(git -C "$ROOT/worktrees/plain/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "an empty config installs nothing" "$INSTALLS_BEFORE" "$(wc -l < "$INSTALLS" | tr -d ' ')"
assert_eq "an empty config runs no env command" "$ENV_BEFORE" "$(wc -l < "$ENV_LOG" | tr -d ' ')"
assert_missing "an empty config copies nothing" "$ROOT/worktrees/plain/repos/backend/.env"
assert_eq "an empty config takes no slot" "" "$(held_slot plain)"
run_cmd "$BATCH" clean plain
assert_eq "an empty config cleans" "0" "$CODE"
assert_eq "an empty config tears nothing down" "$ENV_BEFORE" "$(wc -l < "$ENV_LOG" | tr -d ' ')"
printf '%s\n' "$FULL_CONFIG" > "$ROOT/workspace.json"

# --- stop ends one slug's agent and what it started ---

run_cmd "$BATCH" stop
assert_eq "stop with no slug is a usage error" "2" "$CODE"
run_cmd "$BATCH" stop 'Bad'
assert_eq "stop invalid slug exit" "1" "$CODE"
run_cmd "$BATCH" stop ghost
assert_eq "stop unknown slug exit" "1" "$CODE"
assert_has "stop unknown slug message" "no worktree for ghost"

KAPPA_PID="$(latest_pid kappa)"
KAPPA_CHILD="$(pgrep -P "$KAPPA_PID")"
LAMBDA_PID="$(latest_pid lambda)"
run_cmd "$BATCH" stop kappa
assert_eq "stop exit" "0" "$CODE"
assert_has "stop names the slug" "batch-ralph: stopped kappa"
wait_dead "$KAPPA_PID"
wait_dead "$KAPPA_CHILD"
pass "stop ended the agent and its child"
if kill -0 "$LAMBDA_PID" 2>/dev/null; then
  pass "stop leaves the next slug running"
else
  fail "stop kappa ended lambda"
fi
assert_eq "stop leaves the worktree" "feat/kappa" "$(git -C "$KAPPA/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "stop runs no teardown" "0" "$(env_count teardown kappa)"
assert_eq "stop keeps the slot" "$KAPPA_SLOT" "$(held_slot kappa)"
run_cmd "$BATCH" status
assert_has "status reads a stopped slug" "kappa: stopped (01-one.md, implementer, agent not running)"

run_cmd "$BATCH" stop kappa
assert_eq "a second stop exit" "0" "$CODE"
assert_has "a second stop says so" "batch-ralph: kappa is not running"

# A finished slug keeps its pid file, and that pid can come back as a neighbour's.
cp "$ROOT/worktrees/lambda/.batch-ralph/pid" "$KAPPA/.batch-ralph/pid"
run_cmd "$BATCH" stop kappa
assert_has "a recycled pid is not this slug's agent" "batch-ralph: kappa is not running"
if kill -0 "$LAMBDA_PID" 2>/dev/null; then
  pass "stop leaves the slug that holds a recycled pid"
else
  fail "stop kappa ended lambda through a recycled pid"
fi
rm "$KAPPA/.batch-ralph/pid"

run_cmd "$BATCH" rerun kappa
assert_eq "rerun after stop exit" "0" "$CODE"
wait_count kappa 2
assert_eq "rerun after stop keeps the slot" "$KAPPA_SLOT" "$(held_slot kappa)"

# A session that ignores the polite signal must not outlive stop.
stop_slug kappa
export STUB_IGNORE_TERM=1
run_cmd "$BATCH" rerun kappa
unset STUB_IGNORE_TERM
wait_count kappa 3
KAPPA_PID="$(latest_pid kappa)"
KAPPA_CHILD="$(pgrep -P "$KAPPA_PID")"
run_cmd "$BATCH" stop kappa
assert_eq "stop of a stubborn child exit" "0" "$CODE"
wait_dead "$KAPPA_CHILD"
pass "stop kills a child that ignores TERM"

# --- clean removes one slug, and refuses what it would lose ---

run_cmd "$BATCH" clean
assert_eq "clean with no slug is a usage error" "2" "$CODE"
run_cmd "$BATCH" clean 'Bad'
assert_eq "clean invalid slug exit" "1" "$CODE"
run_cmd "$BATCH" clean ghost
assert_eq "clean unknown slug exit" "1" "$CODE"
assert_has "clean unknown slug message" "no worktree for ghost"

run_cmd "$BATCH" clean lambda
assert_eq "clean refuses a running agent" "1" "$CODE"
assert_has "clean says to stop first" "lambda is running, stop it first"
assert_eq "a refused clean keeps the worktree" "feat/lambda" "$(git -C "$ROOT/worktrees/lambda/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "a refused clean runs no teardown" "0" "$(env_count teardown lambda)"

printf 'unsaved\n' > "$KAPPA/repos/frontend/work.txt"
run_cmd "$BATCH" clean kappa
assert_eq "clean refuses uncommitted work" "1" "$CODE"
assert_has "clean names the dirty checkout" "commit or discard the changes in $KAPPA/repos/frontend"
assert_eq "uncommitted work survives" "unsaved" "$(cat "$KAPPA/repos/frontend/work.txt")"
assert_eq "a dirty clean keeps the worktree before it" "feat/kappa" "$(git -C "$KAPPA/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "a dirty clean runs no teardown" "0" "$(env_count teardown kappa)"
rm "$KAPPA/repos/frontend/work.txt"

# A failing teardown keeps everything, so the clean can run again.
export FAIL_ENV="teardown $KAPPA/repos/backend"
run_cmd "$BATCH" clean kappa
unset FAIL_ENV
assert_eq "a failing teardown fails the clean" "1" "$CODE"
assert_has "a failing teardown names the command" "envTeardown for repos/backend failed: env-hook teardown"
assert_eq "a failing teardown keeps the worktree" "feat/kappa" "$(git -C "$KAPPA/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "a failing teardown keeps the slot" "$KAPPA_SLOT" "$(held_slot kappa)"

LAMBDA_SLOT="$(held_slot lambda)"
run_cmd "$BATCH" clean kappa
assert_eq "clean exit" "0" "$CODE"
assert_has "clean names the slug" "batch-ralph: cleaned kappa"
assert_missing "clean removes the slug folder" "$KAPPA"
OUTPUT="$(cat "$ENV_LOG")"
assert_has "clean runs envTeardown in the worktree with the epic and slot" \
  "teardown epic=kappa slot=$KAPPA_SLOT worktree=$KAPPA/repos/backend cwd=$KAPPA/repos/backend"
assert_lacks "an empty envTeardown runs nothing" "teardown epic=kappa slot=$KAPPA_SLOT worktree=$KAPPA/repos/frontend"
assert_eq "clean frees the slot" "" "$(held_slot kappa)"
assert_eq "clean lets git forget the worktree" "0" "$(git -C "$ROOT/repos/backend" worktree list | grep -c "worktrees/kappa" || true)"
if git -C "$ROOT/repos/backend" show-ref --verify --quiet refs/heads/feat/kappa; then
  pass "clean keeps the branch"
else
  fail "clean deleted feat/kappa"
fi
assert_eq "clean leaves other slugs' slots" "$LAMBDA_SLOT" "$(held_slot lambda)"
assert_eq "clean runs no other slug's teardown" "0" "$(env_count teardown lambda)"
run_cmd "$BATCH" status
assert_lacks "status drops a cleaned slug" "kappa"
assert_has "status keeps the rest" "lambda: in progress"

run_cmd "$BATCH" rerun kappa
assert_eq "rerun after clean exit" "1" "$CODE"
assert_has "rerun after clean message" "no worktree for kappa"

# The freed slot is the lowest free one, so the next epic takes it.
run_cmd "$MANUAL" nu
assert_eq "an epic after clean exit" "0" "$CODE"
assert_eq "the freed slot goes to the next epic" "$KAPPA_SLOT" "$(setup_slot nu)"

# A slug with no slot of its own, after a start that never got that far.
mkdir -p "$ROOT/worktrees/half/repos"
run_cmd "$BATCH" clean half
assert_eq "clean of a set with no slot exit" "0" "$CODE"
assert_missing "clean of a set with no slot removes it" "$ROOT/worktrees/half"

# A failed install leaves a worktree but no slot, so there is no envSetup to undo.
mkdir -p "$ROOT/.scratch/xi/issues"
ready_ticket > "$ROOT/.scratch/xi/issues/01-one.md"
export FAIL_INSTALL_IN="$ROOT/worktrees/xi/repos/backend"
run_cmd "$BATCH" start xi
unset FAIL_INSTALL_IN
assert_eq "a failed install leaves a worktree" "feat/xi" "$(git -C "$ROOT/worktrees/xi/repos/backend" rev-parse --abbrev-ref HEAD)"
assert_eq "a failed install takes no slot" "" "$(held_slot xi)"
run_cmd "$BATCH" clean xi
assert_eq "clean after a failed install exit" "0" "$CODE"
assert_eq "clean after a failed install runs no teardown" "0" "$(env_count teardown xi)"
assert_missing "clean after a failed install removes the set" "$ROOT/worktrees/xi"

# --- the scripts carry no stack of their own ---

assert_eq "batch Ralph calls no docker" "0" "$(grep -c '^docker ' "$OUTSIDE_LOG" || true)"
CONTAINER_LINES="$(grep -nwE 'docker|psql|redis-cli|pg_isready|pnpm|npm' "$SOURCE_DIR"/*.sh | grep -v '\.test\.sh:' || true)"
assert_eq "no database, Redis, container or installer command in the scripts" "" "$CONTAINER_LINES"

# --- the rules and the deny reach the worktrees ---

# The shipped rules may have no path-scoped globs; any that exist must reach a worktree.
RULE_GLOBS="$(grep -h '^  - "' "$SOURCE_DIR"/../.claude/rules/*.md || true)"
if [[ -n "$RULE_GLOBS" ]]; then
  assert_eq "every rule glob reaches a worktree" "0" "$(grep -vc '^  - "\*\*/repos/' <<< "$RULE_GLOBS" || true)"
else
  pass "no path-scoped rule globs to check"
fi
if grep -qx '/worktrees/' "$SOURCE_DIR/../.gitignore"; then
  pass "worktrees are gitignored"
else
  fail "worktrees are not gitignored"
fi

# --- prompt a slug receives ---

PROMPT_ROOT="$WORK/prompt-case/ws"
mkdir -p "$PROMPT_ROOT/scripts" "$PROMPT_ROOT/.scratch/prompt-slug/issues"
cp "$SOURCE_DIR/ralph-once.sh" "$PROMPT_ROOT/scripts/ralph-once.sh"
cp "$SOURCE_DIR/ralph-ticket-status.sh" "$PROMPT_ROOT/scripts/ralph-ticket-status.sh"
cp "$SOURCE_DIR/ralph-worktree.sh" "$PROMPT_ROOT/scripts/ralph-worktree.sh"
cp "$SOURCE_DIR/ticket-lint.sh" "$PROMPT_ROOT/scripts/ticket-lint.sh"
install_config "$PROMPT_ROOT/scripts"
chmod +x "$PROMPT_ROOT/scripts/ralph-once.sh"
ready_ticket > "$PROMPT_ROOT/.scratch/prompt-slug/issues/01.md"
PROMPT_SCRIPT="$PROMPT_ROOT/scripts/ralph-once.sh"

set +e
OUTPUT="$(PRINT_PROMPT=1 "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "prompt exit" "0" "$CODE"
# zsh aborts the command at "echo =====", which cut short the first command of most runs.
assert_has "prompt names an output separator zsh accepts" 'Separate the output of chained commands with "echo ---"'

# Claude Code loads rules and skills itself, so the prompt names neither path.
assert_lacks "prompt names no rule path" ".claude/rules"
assert_lacks "prompt names no skill path" "SKILL.md"
assert_has "prompt routes file changes through the edit tools" "Edit files with the editor tool (Edit and Write)"
assert_has "prompt names the guard on shell writes" "The guard hook refuses shell writes to source files"
assert_has "prompt names the guard on history" "refuses --no-verify, force pushes, git reset --hard and husky bypass"

# The workspace is a target beside the component repos.
assert_has "prompt lists the workspace target" 'Workspace ("Repo: workspace"): stay in'
assert_has "component target cds by absolute path" "cd $PROMPT_ROOT/repos/<name> && git status"
assert_has "workspace target stays in the root" "stay in $PROMPT_ROOT and do not cd into a component repo"
assert_lacks "main checkout run has no worktree note" "sits under the Checkout"

# --- the iteration runs claude from the workspace root ---

STUB_BIN="$WORK/prompt-case/bin"
STUB_LOG="$WORK/prompt-case/stub.log"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/claude" << EOF
#!/usr/bin/env bash
printf 'claude cwd=%s flags=%s\n' "\$(pwd)" "\${*:1:\$((\$# - 1))}" >> "$STUB_LOG"
EOF
chmod +x "$STUB_BIN/claude"

# Started from another directory: the settings allowlist is read from the cwd.
set +e
OUTPUT="$(cd "$WORK" && env -u PRINT_PROMPT -u MODEL PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "iteration exit" "0" "$CODE"
# The session id is new on every run, so only its shape is checked.
assert_eq "iteration runs claude from the root, no model flag, with a session id to resume" \
  "claude cwd=$(cd "$PROMPT_ROOT" && pwd) flags=-p --agent implementer --permission-mode auto --output-format stream-json --verbose --session-id <id>" \
  "$(sed -E 's/--session-id [0-9a-f-]{36}$/--session-id <id>/' "$STUB_LOG")"

: > "$STUB_LOG"
set +e
OUTPUT="$(env -u PRINT_PROMPT MODEL=fixture-model PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "model override exit" "0" "$CODE"
assert_eq "model override reaches claude" \
  "claude cwd=$(cd "$PROMPT_ROOT" && pwd) flags=-p --agent implementer --permission-mode auto --output-format stream-json --verbose --model fixture-model --session-id <id>" \
  "$(sed -E 's/--session-id [0-9a-f-]{36}$/--session-id <id>/' "$STUB_LOG")"

# --- with a worktree set: the checkout moves, the tickets do not ---

PROMPT_WORKTREE="$PROMPT_ROOT/worktrees/prompt-slug"
mkdir -p "$PROMPT_WORKTREE/repos/backend"

set +e
OUTPUT="$(PRINT_PROMPT=1 RALPH_WORKTREE="$PROMPT_WORKTREE" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "worktree prompt exit" "0" "$CODE"
assert_has "the stages get the worktree checkout" "**Checkout:** $PROMPT_WORKTREE/repos/backend"
assert_has "the cd example names the worktree" "cd $PROMPT_WORKTREE/repos/<name> && git status"
assert_has "the prompt keeps code under the Checkout" "sits under the Checkout, not under $PROMPT_ROOT/repos"
assert_has "the ticket stays in the main checkout" "**Ticket:** $PROMPT_ROOT/.scratch/prompt-slug/issues/01.md"
assert_has "the PRD stays in the main checkout" "**PRD:** $PROMPT_ROOT/prds/prompt-slug.md"

set +e
OUTPUT="$(PRINT_PROMPT=1 RALPH_WORKTREE="$PROMPT_ROOT/worktrees/missing" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "a missing checkout refuses" "1" "$CODE"
assert_has "a missing checkout names itself" "no checkout at $PROMPT_ROOT/worktrees/missing/repos/backend"

# --- a workspace ticket runs only without a worktree ---

mkdir -p "$PROMPT_ROOT/.scratch/workspace-slug/issues"
ready_ticket | sed 's/^Repo: backend/Repo: workspace/' > "$PROMPT_ROOT/.scratch/workspace-slug/issues/01.md"

: > "$STUB_LOG"
set +e
OUTPUT="$(env -u PRINT_PROMPT RALPH_WORKTREE="$PROMPT_WORKTREE" PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" workspace-slug 2>&1)"
CODE=$?
set -e
assert_eq "a workspace ticket refuses a worktree" "1" "$CODE"
assert_has "the refusal says why" "a workspace ticket runs only on the main checkout"
assert_eq "the refusal starts no session" "" "$(cat "$STUB_LOG")"
assert_eq "the refusal leaves the ticket as it was" "ready-for-agent" \
  "$(sed -n 's/^Status: //p' "$PROMPT_ROOT/.scratch/workspace-slug/issues/01.md")"

set +e
OUTPUT="$(env -u RALPH_WORKTREE PRINT_PROMPT=1 "$PROMPT_SCRIPT" workspace-slug 2>&1)"
CODE=$?
set -e
assert_eq "a workspace ticket runs without a worktree" "0" "$CODE"
assert_has "its checkout is the main checkout" "**Checkout:** $PROMPT_ROOT"

# --- the Ticket line carries the repo path, never this machine's ---

OUTPUT="$(PRINT_PROMPT=1 "$PROMPT_SCRIPT" prompt-slug 2>&1)"
assert_has "Ticket line is the repo path" "The Ticket line is prds/prompt-slug.md."
assert_lacks "Ticket line has no absolute path" "The Ticket line is /"

# --- the implementer agent carries the verify and PR steps ---

OUTPUT="$(cat "$SOURCE_DIR/../.claude/agents/implementer.md")"

# Each repo's verify and test commands come from workspace.json, not a hand-listed table.
assert_has "implementer reads verify from the config" "./scripts/config.sh field <name> verify"
assert_has "implementer reads test from the config" "./scripts/config.sh field <name> test"
assert_has "an empty command falls back to the repo's own" "An empty \`verify\` or \`test\`: find the repo's own command"

assert_has "implementer names the git-workflow skill" "Follow the git-workflow skill"
assert_has "workspace verify runs the template's tests" "run the template's tests, ./scripts/test.sh."
assert_has "workspace verify skips docs-only tickets" "Docs-only ticket: no tests needed."
assert_has "repo PR base comes from the config" "the repo's \`baseBranch\` in \`workspace.json\`, or the repo's default branch when that is empty"
assert_has "workspace PR targets its default branch" "The workspace PR targets the workspace's default branch."

# Lint fixes stay on the ticket's files, because a repo-wide fix rewrites the frozen violations.
assert_has "lint fix is scoped to the ticket" "run the linter's fix on only the files this ticket changed"
assert_has "repo-wide lint fix is forbidden" "Keep the fix off the whole repo"

# --- progress streams, and only the final message can carry the promise ---

cat > "$STUB_BIN/claude" << 'EOF'
#!/usr/bin/env bash
cat << 'STREAM'
{"type":"system","subtype":"init"}
{"type":"assistant","message":{"content":[{"type":"text","text":"\n[ralph] step 1: picking a ticket\nmore detail"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"grep '<promise>COMPLETE</promise>' scripts/afk-ralph.sh"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"repos/backend/package.json"}}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"I will not print <promise>COMPLETE</promise> yet"}]}}
not json at all
{"type":"result","subtype":"success","result":"final report","duration_ms":61000,"permission_denials":[{"tool_name":"Bash"}]}
STREAM
EOF
set +e
OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "stream exit" "0" "$CODE"
assert_has "stream shows the step marker" "[ralph] step 1: picking a ticket"
assert_lacks "stream keeps one line per message" "more detail"
assert_has "stream shows the tool call" "[Read] repos/backend/package.json"
assert_has "stream passes a line that is not JSON" "not json at all"
assert_has "stream prints the final message" "final report"
assert_has "stream prints the run summary" "[ralph] success in 61s, permission denials: 1"
assert_lacks "tool calls and messages cannot fake the promise" "<promise>COMPLETE</promise>"

cat > "$STUB_BIN/claude" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"type":"result","subtype":"success","result":"<promise>COMPLETE</promise>","duration_ms":1000}'
EOF
set +e
OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "promise run exit" "0" "$CODE"
assert_has "final message keeps the promise" "<promise>COMPLETE</promise>"

cat > "$STUB_BIN/claude" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"type":"result","subtype":"error_during_execution","duration_ms":1000}'
exit 3
EOF
set +e
OUTPUT="$(env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" "$PROMPT_SCRIPT" prompt-slug 2>&1)"
CODE=$?
set -e
assert_eq "claude failure survives the filter" "3" "$CODE"
assert_has "failed run still prints the summary" "[ralph] error_during_execution in 1s, permission denials: 0"

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
