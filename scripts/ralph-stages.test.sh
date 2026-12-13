#!/usr/bin/env bash
# Fixture checks for the stage runner in ralph-once.sh and for mark-stage.sh.
# Each case is a throwaway workspace with a real component repo and a bare
# origin. Stub claude and gh record what they are given, and the stub stages
# commit, block or stay idle as the case asks, so no agent runs.
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
SLUG="fixture"
BRANCH="feat/$SLUG"
PR_URL="https://example.test/pr/7"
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

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$label"
  else
    fail "$label: expected [$expected] got [$actual]"
    printf '%s\n' "${OUTPUT:-}" >&2
  fi
}

assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$label"
  else
    fail "$label: missing [$needle]"
    printf '%s\n' "$haystack" >&2
  fi
}

assert_omits() {
  local label="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "$label: unexpectedly saw [$needle]"
    printf '%s\n' "$haystack" >&2
  else
    pass "$label"
  fi
}

# --- stubs: shared by every case, and told where to write by the environment ---

STUB_BIN="$WORK/bin"
mkdir -p "$STUB_BIN"

cat > "$STUB_BIN/claude" << 'EOF'
#!/usr/bin/env bash
agent=""
session=""
resume=""
args=("$@")
for index in "${!args[@]}"; do
  [[ "${args[$index]}" == "--agent" ]] && agent="${args[$((index + 1))]}"
  [[ "${args[$index]}" == "--session-id" ]] && session="${args[$((index + 1))]}"
  [[ "${args[$index]}" == "--resume" ]] && resume="${args[$((index + 1))]}"
done
printf 'stage=%s session=%s resume=%s\n' "$RALPH_STAGE" "$session" "$resume" >> "$CASE/session-ids.log"
printf '%s\n' "${args[$((${#args[@]} - 1))]}" > "$CASE/prompt-$RALPH_STAGE.txt"
printf 'stage=%s agent=%s ticket=%s status=%s cwd=%s\n' "$RALPH_STAGE" "$agent" "$RALPH_TICKET" \
  "$(grep -m1 '^Status:' "$RALPH_TICKET")" "$(pwd)" >> "$CASE/sessions.log"
printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s says hello"}]}}\n' "$RALPH_STAGE"

commit_work() {
  printf '%s\n' "$1" >> "$CHECKOUT_UNDER_TEST/work.txt"
  git -C "$CHECKOUT_UNDER_TEST" add work.txt
  git -C "$CHECKOUT_UNDER_TEST" commit -q -m "$1"
}

block() {
  perl -pi -e 's/^Status:.*/Status: blocked-by-agent/' "$RALPH_TICKET"
  printf '\n## Comments\n\nBlocked in %s.\n' "$RALPH_STAGE" >> "$RALPH_TICKET"
}

review_path="$(dirname "$(dirname "$RALPH_TICKET")")/reviews/$(basename "$RALPH_TICKET")"

# The usage limit as Claude Code reports it: the whole final message, then a failed exit.
hit_usage_limit() {
  printf '%s\n' "{\"type\":\"result\",\"subtype\":\"success\",\"duration_ms\":1000,\"result\":\"You've hit your 5-hour limit · resets 7:30pm (Europe/Kiev)\"}"
  exit 1
}

if [[ "$RALPH_STAGE" == "implementer" ]]; then
  printf 'call\n' >> "$CASE/implementer-calls"
  case "${STAGE_ACTION:-work}:$(wc -l < "$CASE/implementer-calls" | tr -d ' ')" in
    limit:1 | limit-lost:1)
      printf 'half\n' > "$CHECKOUT_UNDER_TEST/half-done.txt"
      hit_usage_limit
      ;;
    limit-forever:*)
      hit_usage_limit
      ;;
    limit-lost:2)
      echo "No conversation found with session ID: $resume" >&2
      exit 1
      ;;
    limit:* | limit-lost:*)
      STAGE_ACTION=work
      ;;
  esac
fi

case "$RALPH_STAGE:${STAGE_ACTION:-work}" in
  implementer:block | reviewer:block)
    [[ "$RALPH_STAGE" == "reviewer" ]] && commit_work "review: partial fix"
    block
    ;;
  implementer:idle)
    ;;
  implementer:crash)
    exit 3
    ;;
  implementer:open-box | implementer:work | implementer:no-review | implementer:no-pr)
    git -C "$CHECKOUT_UNDER_TEST" checkout -q "$BRANCH" 2> /dev/null \
      || git -C "$CHECKOUT_UNDER_TEST" checkout -q -b "$BRANCH" "origin/$BASE_BRANCH"
    commit_work "implement $(basename "$RALPH_TICKET")"
    git -C "$CHECKOUT_UNDER_TEST" push -q origin "$BRANCH"
    if [[ "$STAGE_ACTION" != "no-pr" && ! -f "$CASE/pr-body.txt" ]]; then
      printf 'Implemented:\n- a thing\n\nTicket: prds/fixture.md\n' > "$CASE/pr-body.txt"
    fi
    if [[ "$STAGE_ACTION" == "open-box" ]]; then
      perl -pi -e 's/^- \[ \] First/- [x] First/' "$RALPH_TICKET"
    else
      perl -pi -e 's/^- \[ \]/- [x]/' "$RALPH_TICKET"
    fi
    ;;
  reviewer:no-review)
    ;;
  reviewer:*)
    commit_work "review: tidied $(basename "$RALPH_TICKET")"
    mkdir -p "$(dirname "$review_path")"
    cat > "$review_path" << REVIEW
# Review: $(basename "$RALPH_TICKET")

- **Range:** \`a..b\`
- **Verify:** \`pnpm verify\`: green

## Protected criteria

- First: must not reach the PR

## Checked

- \`src/file.ts\`: finding 1

## Findings

1. **Warning** \`src/file.ts:3\`: ${REVIEW_NOTE:-a caller gets the wrong row}.

## Fixed

- Finding 1: moved the lookup (\`abc1234\`)

## Deferred

None.

## Behaviour changes

None.
REVIEW
    ;;
esac

if [[ -n "${FINAL_MESSAGE:-}" ]]; then
  printf '%s\n' "{\"type\":\"result\",\"subtype\":\"success\",\"duration_ms\":1000,\"result\":\"$FINAL_MESSAGE\"}"
fi
EOF

cat > "$STUB_BIN/gh" << 'EOF'
#!/usr/bin/env bash
printf 'gh %s cwd=%s\n' "$*" "$(pwd)" >> "$CASE/gh.log"
case "$1 $2" in
  "pr list")
    if [[ -f "$CASE/pr-body.txt" ]]; then
      draft=false
      [[ -f "$CASE/pr-draft" ]] && draft=true
      jq -n --rawfile body "$CASE/pr-body.txt" --arg url "$PR_URL" --argjson draft "$draft" \
        '[{number: 7, url: $url, body: $body, isDraft: $draft}]'
    else
      printf '[]\n'
    fi
    ;;
  "pr edit")
    cat > "$CASE/pr-body.txt"
    ;;
  # Turning ready is what queues the real checks, as on GitHub.
  "pr ready")
    if [[ "$*" == *--undo* ]]; then
      : > "$CASE/pr-draft"
    else
      rm -f "$CASE/pr-draft"
      if [[ -f "$CASE/checks-after-ready.json" ]]; then
        cp "$CASE/checks-after-ready.json" "$CASE/checks.json"
      fi
    fi
    ;;
  "pr checks")
    [[ -f "$CASE/checks.json" ]] || exit 1
    cat "$CASE/checks.json"
    grep -q '"fail"' "$CASE/checks.json" && exit 1
    ;;
esac
EOF
chmod +x "$STUB_BIN/claude" "$STUB_BIN/gh"

# --- fixture ---

# A repo with a bare origin holding main, its default branch, and staging, a
# base a repo can name in its config.
new_repo() {
  local checkout="$1" origin="$2"
  git init -q --bare -b main "$origin"
  mkdir -p "$checkout"
  git -C "$checkout" init -q -b main
  git -C "$checkout" config user.email fixture@example.test
  git -C "$checkout" config user.name Fixture
  printf 'seed\n' > "$checkout/seed.txt"
  git -C "$checkout" add seed.txt
  git -C "$checkout" commit -q -m seed
  git -C "$checkout" remote add origin "$origin"
  git -C "$checkout" push -q origin main main:staging
  git -C "$checkout" fetch -q origin
}

# The lint reads the repo names from workspace.json and the runner the PR base.
# The fixture writes its own, so backend and its empty baseBranch hold whatever
# the workspace itself lists.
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
  ROOT_DIR="$CASE/ws"
  ISSUES="$ROOT_DIR/.scratch/$SLUG/issues"
  REVIEWS="$ROOT_DIR/.scratch/$SLUG/reviews"
  LOGS="$ROOT_DIR/.scratch/$SLUG/logs"
  CHECKOUT="$ROOT_DIR/repos/backend"
  BASE_BRANCH="main"
  mkdir -p "$ROOT_DIR/scripts" "$ISSUES"
  cp "$SOURCE_DIR/ralph-once.sh" "$SOURCE_DIR/ralph-ticket-status.sh" "$SOURCE_DIR/ralph-worktree.sh" \
    "$SOURCE_DIR/ticket-lint.sh" "$SOURCE_DIR/mark-stage.sh" "$SOURCE_DIR/config.sh" "$ROOT_DIR/scripts/"
  write_sample_config "$ROOT_DIR"
  : > "$CASE/sessions.log"
  : > "$CASE/gh.log"
  new_repo "$CHECKOUT" "$CASE/origin.git"
}

write_ticket() {
  local name="$1" repo="${2:-backend}"
  printf '# %s\n\nStatus: ready-for-agent\n\nRepo: %s\n\n**Blocked by:** None\n\n**Verification:** Run tests\n\n- [ ] First\n- [ ] Second\n' \
    "$name" "$repo" > "$ISSUES/$name"
}

run_once() {
  local action="${1:-work}" review_note="${2:-}"
  set +e
  OUTPUT="$(
    env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" CASE="$CASE" PR_URL="$PR_URL" BRANCH="$BRANCH" \
      BASE_BRANCH="$BASE_BRANCH" CHECKOUT_UNDER_TEST="$CHECKOUT" STAGE_ACTION="$action" REVIEW_NOTE="$review_note" \
      RALPH_LIMIT_POLL_SECONDS=0 RALPH_LIMIT_WAIT_SECONDS=3 \
      "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1
  )"
  CODE=$?
  set -e
}

status_line() {
  grep -m1 '^Status:' "$ISSUES/$1"
}

stages_run() {
  sed -E 's/^stage=([a-z]+).*/\1/' "$CASE/sessions.log" | tr '\n' ' '
}

branch_commit() {
  git -C "$CHECKOUT" rev-parse "$1"
}

markers() {
  find "$CHECKOUT/.git/stage-markers/$1" -type f 2> /dev/null | wc -l | tr -d ' '
}

has_marker() {
  [[ -f "$CHECKOUT/.git/stage-markers/$1/$2" ]]
}

# --- the prompts: PRINT_PROMPT shows both stages with one ticket ---

new_case "prompts"
write_ticket "01-first.md"
write_ticket "02-second.md"
set +e
OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_eq "print prompt exit" "0" "$CODE"
implementer_prompt="${OUTPUT%%=== reviewer ===*}"
reviewer_prompt="${OUTPUT##*=== reviewer ===}"
for stage_prompt in "$implementer_prompt" "$reviewer_prompt"; do
  assert_contains "stage prompt has the ticket" "Your ticket is $ISSUES/01-first.md." "$stage_prompt"
  assert_contains "stage prompt names the ticket input" "**Ticket:** $ISSUES/01-first.md" "$stage_prompt"
  assert_contains "stage prompt says not to pick" "do not look for another ticket" "$stage_prompt"
  assert_omits "stage prompt names no other ticket" "02-second.md" "$stage_prompt"
  assert_contains "stage prompt has the quit protocol" "## Quit protocol" "$stage_prompt"
  assert_contains "stage prompt has the hard stop" "## Hard stop rule: infrastructure blockers" "$stage_prompt"
  assert_contains "stage prompt names the checkout" "**Checkout:** $CHECKOUT" "$stage_prompt"
  assert_contains "stage prompt names the PRD" "**PRD:** $ROOT_DIR/prds/$SLUG.md" "$stage_prompt"
  assert_contains "stage prompt keeps the PR defaults" "titled \"Feature: $SLUG\", head $BRANCH," "$stage_prompt"
  assert_contains "an empty baseBranch targets the default branch" "base main." "$stage_prompt"
  assert_contains "stage prompt describes the workspace" "with each project repo cloned under repos/" "$stage_prompt"
done
assert_contains "implementer prompt names its stage" "You are the implementer stage" "$implementer_prompt"
assert_contains "reviewer prompt names its stage" "You are the reviewer stage" "$reviewer_prompt"
assert_omits "implementer has no range yet" "**Range:**" "$implementer_prompt"
assert_contains "reviewer prompt has a range" "**Range:** <base>..<head>" "$reviewer_prompt"

# --- a full iteration: two ready tickets, only the first moves ---

new_case "full-run"
write_ticket "01-first.md"
write_ticket "02-second.md"
second_before="$(cat "$ISSUES/02-second.md")"
run_once
assert_eq "full run exit" "0" "$CODE"
assert_eq "stages run in order" "implementer reviewer " "$(stages_run)"
assert_contains "implementer runs as its agent" "stage=implementer agent=implementer" "$(cat "$CASE/sessions.log")"
assert_contains "reviewer runs as its agent" "stage=reviewer agent=reviewer" "$(cat "$CASE/sessions.log")"
assert_eq "both stages get the ticket in the environment" "2" \
  "$(grep -c "ticket=$ISSUES/01-first.md" "$CASE/sessions.log")"
assert_contains "the status waits for the last stage" "stage=reviewer agent=reviewer ticket=$ISSUES/01-first.md status=Status: ready-for-agent" \
  "$(cat "$CASE/sessions.log")"
assert_eq "first ticket is done" "Status: done" "$(status_line "01-first.md")"
assert_eq "second ticket is untouched" "$second_before" "$(cat "$ISSUES/02-second.md")"
assert_contains "ticket comment has the PR URL" "PR: $PR_URL" "$(cat "$ISSUES/01-first.md")"
assert_contains "ticket comment has the review file" ".scratch/$SLUG/reviews/01-first.md" "$(cat "$ISSUES/01-first.md")"
assert_omits "ticket comment carries no machine path" "$ROOT_DIR" "$(sed -n '/^## Comments/,$p' "$ISSUES/01-first.md")"

# The reviewer's commit only leaves the machine in the final step.
assert_eq "review commit reaches origin" "$(branch_commit "$BRANCH")" "$(branch_commit "origin/$BRANCH")"
assert_eq "origin carries the review commit" "review: tidied 01-first.md" \
  "$(git --git-dir="$CASE/origin.git" log -1 --format=%s "$BRANCH")"

# Range and markers: the implementer's one commit, then that plus the reviewer's.
implement_commit="$(branch_commit "$BRANCH~1")"
review_commit="$(branch_commit "$BRANCH")"
base_commit="$(branch_commit "$BRANCH~2")"
assert_contains "reviewer gets the implementer's range" "**Range:** $base_commit..$implement_commit" "$(cat "$CASE/prompt-reviewer.txt")"
assert_omits "implementer gets no range" "**Range:**" "$(cat "$CASE/prompt-implementer.txt")"
assert_eq "implementer marked one commit" "1" "$(markers implementer)"
assert_eq "reviewer marked both commits" "2" "$(markers reviewer)"
has_marker implementer "$implement_commit" && pass "implementer marker on its commit" || fail "implementer marker missing"
has_marker reviewer "$implement_commit" && pass "reviewer marker on the reviewed commit" || fail "reviewer marker missing on the reviewed commit"
has_marker reviewer "$review_commit" && pass "reviewer marker on its own commit" || fail "reviewer marker missing on its commit"

# One log per ticket and stage, each holding only that stage.
assert_contains "implementer log has its output" "implementer says hello" "$(cat "$LOGS/01-first-implementer.log")"
assert_contains "reviewer log has its output" "reviewer says hello" "$(cat "$LOGS/01-first-reviewer.log")"
assert_omits "implementer log has no reviewer output" "reviewer says hello" "$(cat "$LOGS/01-first-implementer.log")"

# --- the PR body ---

body="$(cat "$CASE/pr-body.txt")"
assert_contains "PR body keeps the implementer's text" "Ticket: prds/fixture.md" "$body"
assert_contains "PR body has the section" "## Automated review" "$body"
assert_contains "PR body names the ticket" "### 01-first.md" "$body"
assert_contains "PR body says what was verified" '**Verify:** `pnpm verify`: green' "$body"
assert_contains "PR body lists what was checked" "#### Checked" "$body"
assert_contains "PR body lists findings" "#### Findings" "$body"
assert_contains "PR body lists what was fixed" "#### Fixed" "$body"
assert_contains "PR body lists what was deferred" "#### Deferred" "$body"
assert_contains "PR body lists behaviour changes" "#### Behaviour changes" "$body"
assert_omits "PR body drops the protected criteria" "must not reach the PR" "$body"
assert_omits "PR body drops the review title" "# Review:" "$body"
assert_contains "the PR is edited from the checkout" "cwd=$CHECKOUT" "$(grep 'pr edit' "$CASE/gh.log")"

# The feature's next ticket lands in the same section, on the same branch.
head_before="$(branch_commit "$BRANCH")"
run_once
assert_eq "second ticket is done" "Status: done" "$(status_line "02-second.md")"
assert_contains "second reviewer range starts after the first ticket" "**Range:** $head_before.." "$(cat "$CASE/prompt-reviewer.txt")"
assert_eq "the second ticket adds only its own implementer marker" "2" "$(markers implementer)"
body="$(cat "$CASE/pr-body.txt")"
assert_eq "one section for the PR" "1" "$(grep -c '^## Automated review$' <<< "$body")"
assert_contains "PR body keeps the first ticket" "### 01-first.md" "$body"
assert_contains "PR body adds the second ticket" "### 02-second.md" "$body"

# A rerun replaces that ticket's subsection, and only that one.
perl -pi -e 's/^Status:.*/Status: ready-for-agent/' "$ISSUES/02-second.md"
perl -pi -e 's/^- \[x\]/- [ ]/' "$ISSUES/02-second.md"
run_once "work" "the rerun found this"
body="$(cat "$CASE/pr-body.txt")"
assert_eq "a rerun keeps one subsection" "1" "$(grep -c '^### 02-second.md$' <<< "$body")"
assert_contains "a rerun writes its finding" "the rerun found this" "$body"
assert_eq "a rerun replaces the old finding once" "1" "$(grep -c 'a caller gets the wrong row' <<< "$body")"
assert_contains "a rerun keeps the other ticket" "### 01-first.md" "$body"
assert_eq "a rerun appends to the stage log" "2" "$(grep -c 'implementer says hello' "$LOGS/02-second-implementer.log")"

# --- a ticket with an open box is not done ---

new_case "open-box"
write_ticket "01-first.md"
run_once "open-box"
assert_eq "open box exit" "0" "$CODE"
assert_eq "open box stays ready" "Status: ready-for-agent" "$(status_line "01-first.md")"
comments="$(sed -n '/^## Comments/,$p' "$ISSUES/01-first.md")"
assert_contains "comment lists what was delivered" "- [x] First" "$comments"
assert_contains "comment lists what remains" "- [ ] Second" "$comments"
assert_contains "the open ticket still gets the PR URL" "PR: $PR_URL" "$comments"

# The note above quotes "- [ ] Second", and that copy must not hold the ticket open.
perl -pi -e 's/^- \[ \] Second/- [x] Second/ if !$seen_comments; $seen_comments = 1 if /^## Comments/' "$ISSUES/01-first.md"
run_once "work"
assert_eq "a quoted open box does not hold the ticket" "Status: done" "$(status_line "01-first.md")"

# --- a blocking stage ends the iteration ---

new_case "implementer-blocks"
write_ticket "01-first.md"
write_ticket "02-second.md"
run_once "block"
assert_eq "implementer block exit" "0" "$CODE"
assert_eq "reviewer never starts" "implementer " "$(stages_run)"
assert_eq "blocked ticket stays blocked" "Status: blocked-by-agent" "$(status_line "01-first.md")"
assert_eq "next ticket is untouched" "Status: ready-for-agent" "$(status_line "02-second.md")"
assert_eq "a block touches no PR" "" "$(cat "$CASE/gh.log")"
assert_omits "the final step adds no PR comment" "PR:" "$(cat "$ISSUES/01-first.md")"

new_case "reviewer-blocks"
write_ticket "01-first.md"
set +e
OUTPUT="$(
  env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" CASE="$CASE" PR_URL="$PR_URL" BRANCH="$BRANCH" \
    BASE_BRANCH="$BASE_BRANCH" CHECKOUT_UNDER_TEST="$CHECKOUT" STAGE_ACTION="work" \
    bash -c '
      real="$(command -v claude)"
      mkdir -p "$CASE/bin"
      printf "%s\n" "#!/usr/bin/env bash" "[[ \"\$RALPH_STAGE\" == reviewer ]] && export STAGE_ACTION=block" "exec \"$real\" \"\$@\"" > "$CASE/bin/claude"
      chmod +x "$CASE/bin/claude"
      PATH="$CASE/bin:$PATH" "$1" "$2"
    ' _ "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1
)"
CODE=$?
set -e
assert_eq "reviewer block exit" "0" "$CODE"
assert_eq "both stages started" "implementer reviewer " "$(stages_run)"
assert_eq "reviewer block keeps the status" "Status: blocked-by-agent" "$(status_line "01-first.md")"
assert_eq "a blocked stage earns no marker" "0" "$(markers reviewer)"
assert_eq "the stage before it keeps its marker" "1" "$(markers implementer)"
assert_omits "a blocked review is not pushed" "review: partial fix" \
  "$(git --git-dir="$CASE/origin.git" log --format=%s "$BRANCH")"
assert_omits "a blocked review leaves the PR alone" "pr edit" "$(cat "$CASE/gh.log")"

# --- a stage that does nothing or fails ---

new_case "no-commits"
write_ticket "01-first.md"
run_once "idle"
assert_eq "no commits exit" "0" "$CODE"
assert_eq "nothing to review starts no reviewer" "implementer " "$(stages_run)"
assert_eq "no commits leaves the status" "Status: ready-for-agent" "$(status_line "01-first.md")"
assert_contains "no commits says why" "left no commits on $BRANCH" "$OUTPUT"

new_case "crash"
write_ticket "01-first.md"
run_once "crash"
assert_eq "a failed session keeps its exit code" "3" "$CODE"
assert_eq "a failed session ends the iteration" "implementer " "$(stages_run)"
assert_eq "a failed session leaves the status" "Status: ready-for-agent" "$(status_line "01-first.md")"

# --- a stage the usage limit cuts off is resumed, not rerun ---

session_of() {
  sed -n "$1p" "$CASE/session-ids.log" | sed -E "s/.* $2=([^ ]*).*/\1/"
}

new_case "usage-limit"
write_ticket "01-first.md"
run_once "limit"
assert_eq "usage limit exit" "0" "$CODE"
assert_eq "the stage is resumed after a probe, then reviewed" "implementer limit implementer reviewer " "$(stages_run)"
assert_eq "the resume names the session that was cut off" "$(session_of 1 session)" "$(session_of 3 resume)"
assert_eq "the first session got a real id" "36" "$(session_of 1 session | tr -d '\n' | wc -c | tr -d ' ')"
assert_contains "the resumed session is told to continue" "Continue the stage from where you stopped" \
  "$(cat "$CASE/prompt-implementer.txt")"
assert_contains "the wait is announced" "usage limit hit in stage implementer, waiting for the reset" "$OUTPUT"
assert_contains "the resume is announced" "usage limit reset, resuming stage implementer" "$OUTPUT"
assert_eq "a resumed stage keeps its uncommitted edits" "half" "$(cat "$CHECKOUT/half-done.txt")"
assert_eq "a resumed stage stashes nothing" "" "$(git -C "$CHECKOUT" stash list)"
assert_eq "a resumed ticket finishes" "Status: done" "$(status_line "01-first.md")"

new_case "usage-limit-lost-session"
write_ticket "01-first.md"
run_once "limit-lost"
assert_eq "lost session exit" "0" "$CODE"
assert_eq "a failed resume starts the stage again" "implementer limit implementer implementer reviewer " "$(stages_run)"
assert_eq "the fresh stage gets a new session" "" "$(session_of 4 resume)"
assert_contains "the fresh stage gets the full prompt" "You are the implementer stage" "$(cat "$CASE/prompt-implementer.txt")"
assert_contains "the restart is announced" "could not be resumed, starting stage implementer again" "$OUTPUT"
assert_eq "the cut-off edits leave the tree" "no" "$([[ -e "$CHECKOUT/half-done.txt" ]] && echo yes || echo no)"
assert_contains "the cut-off edits are kept in a stash" "cut off by the usage limit" "$(git -C "$CHECKOUT" stash list)"
assert_eq "a restarted ticket finishes" "Status: done" "$(status_line "01-first.md")"

new_case "usage-limit-never-resets"
write_ticket "01-first.md"
run_once "limit-forever"
assert_eq "a limit that keeps returning ends the run" "1" "$CODE"
assert_contains "the stop names the cap" "usage limit: no reset within 3s, stopping" "$OUTPUT"
assert_eq "no later stage starts" "0" "$(grep -c '^stage=reviewer' "$CASE/sessions.log" || true)"
assert_eq "the ticket stays ready" "Status: ready-for-agent" "$(status_line "01-first.md")"

# A stage whose final message only writes about limits is not one that hit the limit.
new_case "limit-in-prose"
write_ticket "01-first.md"
export FINAL_MESSAGE="Ticket 01 is built. The sender now treats a reply saying the caller has hit your rate limit, or that the usage limit reached its cap, as a soft failure: the job is retried a minute later with the same id, the record keeps its last good status, and nothing is written to the error log until the third attempt has failed as well, which is when the user sees it on the page."
run_once "work"
unset FINAL_MESSAGE
assert_eq "prose about limits exit" "0" "$CODE"
assert_contains "the final message is shown" "Ticket 01 is built." "$OUTPUT"
assert_omits "prose about limits starts no wait" "waiting for the reset" "$OUTPUT"
assert_eq "prose about limits runs each stage once" "implementer reviewer " "$(stages_run)"

# --- the final step cannot finish: the ticket blocks instead of reading done ---

new_case "no-review-file"
write_ticket "01-first.md"
run_once "no-review"
assert_eq "no review file exit" "0" "$CODE"
assert_eq "no review file blocks" "Status: blocked-by-agent" "$(status_line "01-first.md")"
assert_contains "the block names the review file" "no review file at .scratch/$SLUG/reviews/01-first.md" "$(cat "$ISSUES/01-first.md")"
assert_omits "no review file leaves the PR alone" "pr edit" "$(cat "$CASE/gh.log")"

# Left by an earlier run: it describes other commits, so it does not count.
new_case "stale-review-file"
write_ticket "01-first.md"
mkdir -p "$REVIEWS"
printf '# Review: 01-first.md\n\n## Checked\n\n- stale\n' > "$REVIEWS/01-first.md"
run_once "no-review"
assert_eq "a stale review blocks" "Status: blocked-by-agent" "$(status_line "01-first.md")"

new_case "no-pr"
write_ticket "01-first.md"
run_once "no-pr"
assert_eq "no PR exit" "0" "$CODE"
assert_eq "no PR blocks" "Status: blocked-by-agent" "$(status_line "01-first.md")"
assert_contains "the block names the branch" "no open PR with head $BRANCH" "$(cat "$ISSUES/01-first.md")"

# --- the workspace is a target, with main as the base ---

new_case "workspace-target"
CHECKOUT="$ROOT_DIR"
BASE_BRANCH="main"
new_repo "$ROOT_DIR" "$CASE/origin-workspace.git"
write_ticket "01-first.md" "workspace"
run_once
assert_eq "workspace target exit" "0" "$CODE"
assert_eq "workspace ticket is done" "Status: done" "$(status_line "01-first.md")"
assert_contains "workspace checkout is the root" "**Checkout:** $ROOT_DIR" "$(cat "$CASE/prompt-reviewer.txt")"
assert_eq "workspace markers are in its git directory" "2" "$(markers reviewer)"
assert_contains "a workspace ticket targets the workspace's default branch" "head $BRANCH, base main." \
  "$(cat "$CASE/prompt-implementer.txt")"

# --- the PR base comes from the config, then from origin's default branch ---

# Writes one field of the backend entry into the fixture's config.
set_backend_field() {
  local updated
  updated="$(jq --arg field "$1" --arg value "$2" '(.repos[] | select(.name == "backend"))[$field] = $value' \
    "$ROOT_DIR/workspace.json")"
  printf '%s\n' "$updated" > "$ROOT_DIR/workspace.json"
}

print_prompt() {
  set +e
  OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
  CODE=$?
  set -e
}

# staging moves on after the branch point, so a range read against main would
# also hold the staging commit.
new_case "base-branch-from-config"
set_backend_field baseBranch staging
BASE_BRANCH="staging"
git -C "$CHECKOUT" checkout -q -b staging-work origin/staging
git -C "$CHECKOUT" commit -q --allow-empty -m "staging only"
git -C "$CHECKOUT" push -q origin staging-work:staging
git -C "$CHECKOUT" checkout -q main
git -C "$CHECKOUT" fetch -q origin
write_ticket "01-first.md"
print_prompt
assert_contains "a baseBranch is the PR base" "head $BRANCH, base staging." "$OUTPUT"
run_once
assert_eq "base branch run exit" "0" "$CODE"
assert_contains "the range starts where the branch left its base" \
  "**Range:** $(branch_commit origin/staging)..$(branch_commit "$BRANCH~1")" "$(cat "$CASE/prompt-reviewer.txt")"

# Newer git records origin's HEAD on fetch; a clone without it has to ask origin.
new_case "base-branch-default"
git --git-dir="$CASE/origin.git" symbolic-ref HEAD refs/heads/staging
git -C "$CHECKOUT" remote set-head origin --delete 2> /dev/null || true
write_ticket "01-first.md"
print_prompt
assert_contains "an empty baseBranch asks origin for its default" "head $BRANCH, base staging." "$OUTPUT"

new_case "base-branch-recorded"
git --git-dir="$CASE/origin.git" symbolic-ref HEAD refs/heads/staging
git -C "$CHECKOUT" remote set-head origin main
write_ticket "01-first.md"
print_prompt
assert_contains "the clone's recorded default wins" "head $BRANCH, base main." "$OUTPUT"

# --- a worktree set: the stages work there, everything else stays in the main checkout ---

new_case "worktree"
write_ticket "01-first.md"
main_checkout="$CHECKOUT"
worktree_set="$ROOT_DIR/worktrees/$SLUG"
git -C "$main_checkout" worktree add -q -b "$BRANCH" "$worktree_set/repos/backend" origin/main
CHECKOUT="$worktree_set/repos/backend"
export RALPH_WORKTREE="$worktree_set"
run_once
unset RALPH_WORKTREE
assert_eq "worktree run exit" "0" "$CODE"
assert_eq "the ticket in the main checkout is done" "Status: done" "$(status_line "01-first.md")"
assert_contains "the stages get the worktree" "**Checkout:** $worktree_set/repos/backend" "$(cat "$CASE/prompt-reviewer.txt")"
assert_contains "sessions start at the main checkout" "cwd=$(cd "$ROOT_DIR" && pwd)" "$(cat "$CASE/sessions.log")"
assert_omits "no session starts in the repo folder" "cwd=$CHECKOUT" "$(cat "$CASE/sessions.log")"
assert_eq "the commits are on the worktree's branch" "review: tidied 01-first.md" "$(git -C "$CHECKOUT" log -1 --format=%s)"
assert_eq "the commits reach origin" "$(branch_commit "$BRANCH")" "$(branch_commit "origin/$BRANCH")"
assert_contains "the PR is found from the worktree" "cwd=$CHECKOUT" "$(cat "$CASE/gh.log")"
assert_eq "the main checkout stays on its branch" "main" "$(git -C "$main_checkout" rev-parse --abbrev-ref HEAD)"
assert_eq "the main checkout has no new file" "" "$(git -C "$main_checkout" status --porcelain)"
CHECKOUT="$main_checkout"
assert_eq "the marks are in the shared git directory" "2" "$(markers reviewer)"
if [[ -f "$LOGS/01-first-reviewer.log" ]]; then
  pass "the stage log is in the main checkout"
else
  fail "no stage log in the main checkout"
fi

# --- mark-stage on its own ---

new_case "mark-stage"
MARK="$ROOT_DIR/scripts/mark-stage.sh"
base_commit="$(branch_commit HEAD)"
git -C "$CHECKOUT" commit -q --allow-empty -m one
git -C "$CHECKOUT" commit -q --allow-empty -m two
"$MARK" "$CHECKOUT" reviewer "$base_commit..HEAD"
assert_eq "one marker per commit in the range" "2" "$(markers reviewer)"
has_marker reviewer "$base_commit" && fail "the range base was marked" || pass "the range base stays unmarked"

"$MARK" "$CHECKOUT" reviewer "HEAD..HEAD"
assert_eq "an empty range marks nothing" "2" "$(markers reviewer)"

# A worktree shares its commits, so a mark made there counts in the main checkout.
git -C "$CHECKOUT" worktree add -q -b worktree-branch "$CASE/worktree"
git -C "$CASE/worktree" commit -q --allow-empty -m three
"$MARK" "$CASE/worktree" reviewer "HEAD~1..HEAD"
has_marker reviewer "$(branch_commit worktree-branch)" && pass "a worktree writes to the common git directory" \
  || fail "the worktree marker is not in the common git directory"

for bad_args in "bad/stage HEAD~1..HEAD" "reviewer HEAD" "reviewer ..HEAD"; do
  set +e
  # shellcheck disable=SC2086
  OUTPUT="$("$MARK" "$CHECKOUT" $bad_args 2>&1)"
  CODE=$?
  set -e
  assert_eq "mark-stage refuses [$bad_args]" "1" "$CODE"
done

# --- the guard lets an agent call the helper ---

set +e
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"scripts/mark-stage.sh repos/backend reviewer abc..def"}}' \
  | python3 "$SOURCE_DIR/../.claude/hooks/guard.py" > /dev/null 2>&1
CODE=$?
set -e
assert_eq "guard allows mark-stage" "0" "$CODE"

# --- after the last ticket: the draft turns ready and the checks decide the promise ---

PROMISE='<promise>COMPLETE</promise>'
SKIPPED_CHECKS='[{"name":"Dependency audit","bucket":"skipping","link":"https://example.test/runs/1/job/1"}]'
GREEN_CHECKS='[{"name":"Dependency audit","bucket":"pass","link":"https://example.test/runs/2/job/1"},{"name":"End-to-end tests","bucket":"skipping","link":"https://example.test/runs/3/job/2"}]'
RED_CHECKS='[{"name":"Dependency audit","bucket":"pass","link":"https://example.test/runs/2/job/1"},{"name":"Lint, typecheck, unit tests, suppressions","bucket":"fail","link":"https://example.test/runs/3/job/1"}]'

write_done_ticket() {
  write_ticket "$1" "${2:-backend}"
  perl -pi -e 's/^Status:.*/Status: done/; s/^- \[ \]/- [x]/' "$ISSUES/$1"
}

# A finished slug whose draft pull request carries only the skipped checks a
# draft push leaves behind. The real ones appear when it turns ready.
finished_case() {
  new_case "$1"
  write_done_ticket "01-first.md"
  printf 'Implemented:\n- a thing\n' > "$CASE/pr-body.txt"
  : > "$CASE/pr-draft"
  mkdir -p "$CHECKOUT/.github/workflows"
  printf 'on:\n  pull_request:\n' > "$CHECKOUT/.github/workflows/ci.yml"
  printf '%s\n' "$SKIPPED_CHECKS" > "$CASE/checks.json"
}

run_finished() {
  set +e
  OUTPUT="$(
    env -u PRINT_PROMPT PATH="$STUB_BIN:$PATH" CASE="$CASE" PR_URL="$PR_URL" \
      RALPH_CHECKS_POLL_SECONDS=0 RALPH_CHECKS_START_SECONDS=2 RALPH_CHECKS_TIMEOUT_SECONDS=2 \
      "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1
  )"
  CODE=$?
  set -e
}

finished_case "checks-green"
printf '%s\n' "$GREEN_CHECKS" > "$CASE/checks-after-ready.json"
run_finished
assert_eq "green checks exit" "0" "$CODE"
assert_contains "green checks print the promise" "$PROMISE" "$OUTPUT"
assert_contains "the draft is marked ready" "gh pr ready 7 cwd=$CHECKOUT" "$(cat "$CASE/gh.log")"
assert_omits "a green pull request stays ready" "--undo" "$(cat "$CASE/gh.log")"
assert_eq "green checks write no ticket" "1" "$(find "$ISSUES" -name '*.md' | wc -l | tr -d ' ')"
assert_eq "no session runs for the checks" "" "$(cat "$CASE/sessions.log")"

finished_case "checks-red"
printf '%s\n' "$RED_CHECKS" > "$CASE/checks-after-ready.json"
run_finished
assert_eq "red checks exit" "0" "$CODE"
assert_omits "red checks hold the promise back" "$PROMISE" "$OUTPUT"
assert_eq "red checks write a ready ticket" "Status: ready-for-agent" "$(status_line "02-pr-checks-backend.md")"
assert_contains "the ticket names the failed check" \
  "- Lint, typecheck, unit tests, suppressions: https://example.test/runs/3/job/1" "$(cat "$ISSUES/02-pr-checks-backend.md")"
assert_omits "the ticket leaves the green check out" "Dependency audit" "$(cat "$ISSUES/02-pr-checks-backend.md")"
assert_contains "a red pull request is a draft again" "gh pr ready 7 --undo" "$(cat "$CASE/gh.log")"
set +e
OUTPUT="$(PRINT_PROMPT=1 "$ROOT_DIR/scripts/ralph-once.sh" "$SLUG" 2>&1)"
CODE=$?
set -e
assert_eq "the fix ticket passes the lint" "0" "$CODE"
assert_contains "the fix ticket is picked next" "Your ticket is $ISSUES/02-pr-checks-backend.md." "$OUTPUT"

# Two fix tickets did not turn the checks green, so the third waits on a person.
finished_case "checks-red-cap"
write_done_ticket "02-pr-checks-backend.md"
write_done_ticket "03-pr-checks-backend.md"
printf '%s\n' "$RED_CHECKS" > "$CASE/checks-after-ready.json"
run_finished
assert_omits "the cap holds the promise back" "$PROMISE" "$OUTPUT"
assert_eq "the third fix ticket is blocked" "Status: blocked-by-agent" "$(status_line "04-pr-checks-backend.md")"
assert_contains "the blocked ticket says why" "still red after 2 fix tickets" "$(cat "$ISSUES/04-pr-checks-backend.md")"

# Skipped checks from the draft pushes must not read as green.
finished_case "checks-never-start"
run_finished
assert_eq "unstarted checks exit" "0" "$CODE"
assert_omits "unstarted checks hold the promise back" "$PROMISE" "$OUTPUT"
assert_contains "unstarted checks are named" "did not finish in time" "$OUTPUT"
assert_eq "unstarted checks write no ticket" "1" "$(find "$ISSUES" -name '*.md' | wc -l | tr -d ' ')"

# A repo without pull request workflows has nothing to wait for.
finished_case "checks-no-workflows"
rm -rf "$CHECKOUT/.github"
run_finished
assert_contains "no workflows still marks the draft ready" "gh pr ready 7" "$(cat "$CASE/gh.log")"
assert_omits "no workflows reads no checks" "pr checks" "$(cat "$CASE/gh.log")"
assert_contains "no workflows print the promise" "$PROMISE" "$OUTPUT"

# A ticket waiting on a person: the feature is not whole, so the draft stays.
finished_case "checks-wait-for-tickets"
write_ticket "02-second.md"
perl -pi -e 's/^Status:.*/Status: ready-for-human/' "$ISSUES/02-second.md"
run_finished
assert_contains "an unfinished slug still prints the promise" "$PROMISE" "$OUTPUT"
assert_omits "an unfinished slug keeps its draft" "pr ready" "$(cat "$CASE/gh.log")"

if [[ "$FAILURES" -ne 0 ]]; then
  echo "$FAILURES failed"
  exit 1
fi

echo "all passed"
