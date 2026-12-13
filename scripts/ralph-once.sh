#!/usr/bin/env bash
# ralph-once.sh <feature-slug>
#
# Single Ralph iteration: pick the lowest-numbered ready-for-agent ticket in
# .scratch/<slug>/issues/ whose blockers are done or wontfix, then run it through
# the stages below in the target repo (a component repo or the workspace itself).
# Each stage is a fresh headless session running as the agent of that name, with
# its log at .scratch/<slug>/logs/<ticket>-<stage>.log. After each stage its
# commits get a marker. After the last stage this script pushes, adds the
# Automated review section to the PR and flips the ticket Status, so a ticket is
# only done once reviewed. A stage that blocks the ticket ends the iteration.
# The shell lints the slug's tickets first, picks the ticket and prints the
# complete promise when none is runnable.
#
# Pull requests stay drafts while tickets land, so their checks do not run on
# every push. Once every ticket is done or wontfix, the run that finds nothing
# left marks each of the feature's pull requests ready for review and waits for
# its checks. Green prints the promise. Red turns the pull request back into a
# draft and writes a <NN>-pr-checks-<repo>.md ticket for the next iteration,
# and the promise waits.
#
# Env vars:
#   MODEL=<model-id>            model override (default: unset -> Claude Code default)
#   RALPH_WORKTREE=<path>       The slug's worktree set: component tickets run in its
#                               checkouts, workspace tickets refuse to run. Tickets, PRD,
#                               rules and logs stay in this checkout either way.
#   RALPH_CHECKS_TIMEOUT_SECONDS=<n>  longest wait for the checks to finish (default 3600)
#   RALPH_CHECKS_START_SECONDS=<n>    longest wait for the checks to be queued (default 180)
#   RALPH_CHECKS_POLL_SECONDS=<n>     pause between two reads of the checks (default 15)
#   RALPH_LIMIT_WAIT_SECONDS=<n>      longest wait for a usage limit to reset, per stage (default 21600)
#   RALPH_LIMIT_POLL_SECONDS=<n>      pause between two checks of the usage limit (default 900)
#
# A stage that ends on the usage limit is not lost: the runner waits for the
# reset and resumes that same session, so the agent carries on where it stopped.
#
# Each session gets RALPH_STAGE=<stage> and RALPH_TICKET=<ticket path>.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

# A new stage is one agent file in .claude/agents/ plus one entry here.
STAGES="implementer reviewer"

# Active PRDs live at prds/<slug>.md; shipped features may only exist under prds/shipped/
prd_file() {
  if [ -f "$ROOT/prds/shipped/$SLUG.md" ] && [ ! -f "$ROOT/prds/$SLUG.md" ]; then
    printf '%s' "$ROOT/prds/shipped/$SLUG.md"
    return 0
  fi
  printf '%s' "$ROOT/prds/$SLUG.md"
}

# The session starts at the main checkout, which holds the same repos, so an
# agent told nothing would edit there and the worktree would stay empty.
worktree_note() {
  if [[ -z "${RALPH_WORKTREE:-}" ]]; then
    return 0
  fi
  printf 'This slug works in a worktree: every code path you read or edit, and every git, verify and test command, sits under the Checkout, not under %s/repos. The ticket, PRD, rules and scripts stay in %s.\n' "$ROOT" "$ROOT"
}

# The commits of this iteration so far. Later stages read them as their range.
range_line() {
  if [ -n "$1" ]; then
    printf -- '- **Range:** %s\n' "$1"
  fi
}

# What every stage shares. The steps themselves live in the stage's agent file.
prompt_text() {
  local stage="$1" range="$2"
  cat <<EOF
You are the $stage stage of ONE Ralph iteration for feature "$SLUG" in this workspace: one repo that holds the agent setup, with each project repo cloned under repos/.

Before each numbered step of your agent definition, print a one-line progress marker to stdout in exactly this format:
  [ralph] step N: <short description of what you are about to do>

Edit files with the editor tool (Edit and Write), ticket files included. The guard hook refuses shell writes to source files (redirection, sed -i, python heredocs).
It also refuses --no-verify, force pushes, git reset --hard and husky bypass. When a git hook fails, fix what it reports.
Separate the output of chained commands with "echo ---". When the shell is zsh, the macOS default, it rejects a word that starts with "=", so after "echo =====" the rest of the command never runs.

## Quit protocol
On the ticket this iteration is implementing:
  a. Append a "## Comments" note listing what was already done, and which acceptance criteria that work fulfills.
  b. Set the "Status:" line to "blocked-by-agent".
  c. In that same Comments note, write the block reason.
  d. Exit immediately. Do NOT attempt to kill ports, modify Docker configs, or work around the problem in any way.

## Hard stop rule: infrastructure blockers
If at any point you encounter an infrastructure problem (port already in use, Docker container
failing to start, database connection refused, etc.), follow the quit protocol.
The block reason is the error message and the command that failed.

## This iteration
Your ticket is $TICKET. Read it. The runner chose it: do not look for another ticket.
The target repo is $TARGET_REPO, from the ticket's Repo line. Do not work it out from the ticket's text.
Component repo: start each git command with an absolute cd, for example "cd ${RALPH_WORKTREE:-$ROOT}/repos/<name> && git status".
The working directory can drift between commands, and a git command in the wrong repo opens the wrong PR.
Workspace ("Repo: workspace"): stay in $ROOT and do not cd into a component repo.
$(worktree_note)

- **Checkout:** $CHECKOUT
$(range_line "$range")
- **Ticket:** $TICKET
- **PRD:** $PRD
- **Branch:** $BRANCH
- **PR:** titled "Feature: $SLUG", head $BRANCH, base $PR_BASE. The Ticket line is $PRD_PATH.
EOF
}

# Fixture tests read the prompts without starting claude. No stage has run, so
# the range a later stage would get is only a placeholder.
print_prompts() {
  local stage range=""
  for stage in $STAGES; do
    printf '=== %s ===\n' "$stage"
    prompt_text "$stage" "$range"
    range='<base>..<head>'
  done
}

# One line per tool call and per message, so a run is not silent until it ends.
# afk-ralph greps this output for the complete promise, so only the final message
# may carry it: a tool call that merely mentions the promise must not end the loop.
# A line that is not JSON passes through, because a display filter must not kill a run.
# shellcheck disable=SC2016
STREAM_FILTER='
def one_line: tostring | sub("^\\s+"; "") | (split("\n")[0] // "") | .[0:140] | gsub("<promise>"; "[promise]");
. as $line
| (try fromjson catch null) as $event
| if ($event | type) != "object" then $line
  elif $event.type == "assistant" then
    $event.message.content[]?
    | if .type == "text" then (.text | one_line | select(length > 0))
      elif .type == "tool_use" then
        "[\(.name)] \((.input.command // .input.file_path // .input.pattern // .input.skill // .input.description // "") | one_line)"
      else empty end
  elif $event.type == "result" then
    "\n\($event.result // "")\n\n[ralph] \($event.subtype) in \(($event.duration_ms // 0) / 1000 | floor)s, permission denials: \($event.permission_denials // [] | length)",
    (($event.result // "") | select(length < 300 and test($limit_pattern; "i")) | "[ralph] usage limit: this session ended on it")
  else empty end
'

# How Claude Code words a session it refuses, as its whole final message:
# "You've hit your 5-hour limit · resets 7:30pm (Europe/Kiev)". Only a short
# final message counts, so a stage that writes about limits is not mistaken for one.
USAGE_LIMIT_PATTERN='hit your .*limit|reached your .*limit|usage limit reached'
RESUME_PROMPT='The usage limit cut this session off and has now reset. Continue the stage from where you stopped.'

# A known id, so a session the usage limit cut off can be resumed with its memory.
new_session_id() {
  if command -v uuidgen > /dev/null; then
    uuidgen | tr '[:upper:]' '[:lower:]'
    return 0
  fi
  python3 -c 'import uuid; print(uuid.uuid4())'
}

# The log is appended to across reruns, so only the lines one session added say how it ended.
log_length() {
  if [ -f "$1" ]; then
    wc -l < "$1" | tr -d ' '
    return 0
  fi
  printf '0'
}

ended_on_usage_limit() {
  tail -n "+$(($2 + 1))" "$1" 2> /dev/null | grep -q '^\[ralph\] usage limit:'
}

# A throwaway session asks whether the limit is gone, so the stage's own session
# gains no turns while it waits. A probe that fails for any reason reads as
# "not yet": the wait is capped, so a wrong "not yet" only costs time.
usage_limit_lifted() {
  local answer
  # shellcheck disable=SC2086
  answer="$(RALPH_STAGE=limit-probe claude -p $MODEL_FLAG 'Reply with the single word ready.' 2>&1)" || return 1
  ! grep -qiE "$USAGE_LIMIT_PATTERN" <<< "$answer"
}

# The cap is per stage, not per wait: a limit that returns right after each
# resume, such as a weekly one, must end the run and not poll for days.
wait_for_usage_reset() {
  while [ "$LIMIT_WAITED" -lt "$LIMIT_WAIT_SECONDS" ]; do
    sleep "$LIMIT_POLL_SECONDS"
    LIMIT_WAITED=$((LIMIT_WAITED + (LIMIT_POLL_SECONDS > 0 ? LIMIT_POLL_SECONDS : 1)))
    if usage_limit_lifted; then
      return 0
    fi
  done
  return 1
}

# Only a failed resume leaves edits no session remembers. A stash keeps them for
# a person to read. The workspace checkout is skipped: its uncommitted files may
# be the user's own.
set_aside_edits() {
  [[ "$TARGET_REPO" != "workspace" ]] || return 0
  git -C "$CHECKOUT" stash push --include-untracked \
    -m "ralph: $1 on $(basename "$TICKET") was cut off by the usage limit" > /dev/null 2>&1 || true
}

# One headless session, new or resumed, streamed to the terminal and the log.
# Auto mode, because an allowlist cannot cover open-ended work and allow rules
# cannot approve writes to .husky/ or .claude/. An allow rule still resolves
# without the classifier, so the deny rules and the guard hook are the floor.
stage_session() {
  local stage="$1" log="$2"
  shift 2
  # shellcheck disable=SC2086
  RALPH_STAGE="$stage" RALPH_TICKET="$TICKET" \
    claude -p --agent "$stage" --permission-mode auto --output-format stream-json --verbose $MODEL_FLAG "$@" \
    | jq -Rr --unbuffered --arg limit_pattern "$USAGE_LIMIT_PATTERN" "$STREAM_FILTER" \
    | tee -a "$log"
}

# .claude/settings.json is read from the working directory, so the run starts at
# the root of this checkout. The log is appended, because a rerun of a ticket
# must not erase the run a retro needs to read. A session that ends on the usage
# limit is resumed after the reset. If the resume itself fails, its edits are
# set aside and the stage starts again, once.
run_stage() {
  local stage="$1" range="$2" log session lines_before status resumed=0
  local -a session_arguments
  log="$LOG_DIR/$(basename "$TICKET" .md)-$stage.log"
  cd "$ROOT"
  mkdir -p "$LOG_DIR"
  echo "[ralph] stage $stage: $(basename "$TICKET")"
  LIMIT_WAITED=0
  session="$(new_session_id)"
  session_arguments=(--session-id "$session" "$(prompt_text "$stage" "$range")")
  while :; do
    lines_before="$(log_length "$log")"
    status=0
    stage_session "$stage" "$log" "${session_arguments[@]}" || status=$?
    if ended_on_usage_limit "$log" "$lines_before"; then
      echo "[ralph] usage limit hit in stage $stage, waiting for the reset"
      if ! wait_for_usage_reset; then
        echo "[ralph] usage limit: no reset within ${LIMIT_WAIT_SECONDS}s, stopping"
        return 1
      fi
      echo "[ralph] usage limit reset, resuming stage $stage"
      session_arguments=(--resume "$session" "$RESUME_PROMPT")
      resumed=1
      continue
    fi
    if [ "$resumed" -eq 1 ] && [ "$status" -ne 0 ]; then
      echo "[ralph] the session could not be resumed, starting stage $stage again"
      set_aside_edits "$stage"
      session="$(new_session_id)"
      session_arguments=(--session-id "$session" "$(prompt_text "$stage" "$range")")
      resumed=0
      continue
    fi
    return "$status"
  done
}

# The branch origin's HEAD points at, read locally first and asked of origin when
# the clone never recorded it. "main" when neither answers, such as a checkout
# that does not exist yet in a dry run.
default_branch() {
  local branch
  branch="$(git -C "$CHECKOUT" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2> /dev/null || true)"
  branch="${branch#origin/}"
  if [ -z "$branch" ]; then
    branch="$(git -C "$CHECKOUT" ls-remote --symref origin HEAD 2> /dev/null \
      | awk '$1 == "ref:" { sub("^refs/heads/", "", $2); print $2; exit }' || true)"
  fi
  printf '%s' "${branch:-main}"
}

# Where the feature's pull request goes: the repo's baseBranch in workspace.json,
# or its default branch when that is empty. The workspace has no entry, so its
# tickets always take its default branch. The stages are told it, and a new
# branch's range starts where it left this base.
pr_base() {
  local base=""
  if [[ "$TARGET_REPO" != "workspace" ]]; then
    base="$("$ROOT/scripts/config.sh" field "${TARGET_REPO#repos/}" baseBranch)" || return 1
  fi
  printf '%s' "${base:-$(default_branch)}"
}

# Read from the branch, not HEAD: the implementer checks the branch out, so HEAD
# before the first stage can be anywhere. Empty until the branch exists.
branch_head() {
  git -C "$CHECKOUT" rev-parse --verify --quiet "refs/heads/$BRANCH^{commit}" 2> /dev/null \
    || git -C "$CHECKOUT" rev-parse --verify --quiet "refs/remotes/origin/$BRANCH^{commit}" 2> /dev/null \
    || true
}

# This iteration's commits as <base>..<head>, empty when there are none. The
# base is the branch before the first stage, so earlier tickets on a shared
# branch stay out and each stage's range covers the stages before it.
commit_range() {
  local base="$1" head
  head="$(branch_head)"
  [ -n "$head" ] || return 0
  if [ -z "$base" ]; then
    base="$(git -C "$CHECKOUT" merge-base "$head" "origin/$PR_BASE" 2> /dev/null || true)"
  fi
  if [ -n "$base" ] && [ "$base" != "$head" ]; then
    printf '%s..%s' "$base" "$head"
  fi
}

# First match only: a Comments note can quote a Status line.
set_ticket_status() {
  local updated
  updated="$(awk -v status="$1" '!found && /^Status:/ { print "Status: " status; found = 1; next } { print }' "$TICKET")"
  printf '%s\n' "$updated" > "$TICKET"
}

append_comment() {
  grep -q '^## Comments' "$TICKET" || printf '\n## Comments\n' >> "$TICKET"
  printf '\n%s\n' "$1" >> "$TICKET"
}

# Stops at Comments: an earlier note lists open criteria as checkboxes too, and
# those copies must not hold the ticket open.
ticket_criteria() {
  awk '/^## Comments/ { exit } /^[[:space:]]*- \[[ xX]\]/ { print }' "$TICKET"
}

criteria_note() {
  local delivered open
  delivered="$(ticket_criteria | grep -E -- '- \[[xX]\]' || true)"
  open="$(ticket_criteria | grep -F -- '- [ ]' || true)"
  printf 'Delivered:\n%s\n\nOpen:\n%s\n' "${delivered:-None.}" "${open:-None.}"
}

# The quit protocol, for a failure only this script can see.
block_ticket() {
  append_comment "$(printf 'All stages ran, but the runner could not finish: %s\n\n%s' "$1" "$(criteria_note)")"
  set_ticket_status "blocked-by-agent"
  echo "[ralph] blocked-by-agent $(basename "$TICKET"): $1"
}

# The review file without its title and Protected criteria, which only restate
# the ticket. Its headings drop two levels to sit under the ticket's heading.
review_section() {
  printf '### %s\n' "$(basename "$TICKET")"
  awk '
    /^# Review:/ { next }
    /^## / { skip = ($0 == "## Protected criteria"); if (!skip) print "##" $0; next }
    !skip { print }
  ' "$1"
}

# One section per PR with one subsection per ticket, because a feature's tickets
# share the PR. A rerun replaces its own subsection and keeps the others. GitHub
# stores an edit made in the browser with carriage returns.
body_with_review() {
  local body="$1" review="$2" kept
  kept="$(printf '%s\n' "$body" | tr -d '\r' | awk -v heading="### $(basename "$TICKET")" '
    $0 == heading { skip = 1; next }
    /^##+ / && !/^####/ { skip = 0 }
    !skip { print }
  ')"
  if ! grep -qx '## Automated review' <<< "$kept"; then
    kept="$(printf '%s\n\n## Automated review' "$kept")"
  fi
  printf '%s\n\n%s\n' "$kept" "$(review_section "$review")"
}

# The step after the last stage, so a ticket is only done once reviewed. Reviewer
# commits are still local here: only this push takes them to the PR.
finish_ticket() {
  local review="$1" pull_requests number url body
  if [ ! -f "$review" ]; then
    block_ticket "no review file at ${review#"$ROOT"/}"
    return 0
  fi
  if ! git -C "$CHECKOUT" push origin "$BRANCH"; then
    block_ticket "git push origin $BRANCH failed in $TARGET_REPO"
    return 0
  fi
  cd "$CHECKOUT"
  pull_requests="$(gh pr list --head "$BRANCH" --state open --json number,url,body || true)"
  number="$(jq -r '.[0].number // empty' <<< "${pull_requests:-[]}")"
  if [ -z "$number" ]; then
    block_ticket "no open PR with head $BRANCH in $TARGET_REPO"
    return 0
  fi
  url="$(jq -r '.[0].url' <<< "$pull_requests")"
  body="$(jq -r '.[0].body' <<< "$pull_requests")"
  if ! body_with_review "$body" "$review" | gh pr edit "$number" --body-file -; then
    block_ticket "gh pr edit $number failed in $TARGET_REPO"
    return 0
  fi

  append_comment "$(printf 'All stages ran: %s. PR: %s\nReview file: %s\n\n%s' \
    "$STAGES" "$url" "${review#"$ROOT"/}" "$(criteria_note)")"
  if ticket_criteria | grep -qF -- '- [ ]'; then
    set_ticket_status "ready-for-agent"
    echo "[ralph] $(basename "$TICKET") stays ready-for-agent: open criteria remain"
    return 0
  fi
  set_ticket_status "done"
  echo "[ralph] $(basename "$TICKET") done: $url"
}

# A blocked stage earns no marker: the Stop gate reads a reviewer marker as
# "reviewed", and a blocked review is not. No commits means nothing to review,
# so the ticket stays as it is and afk-ralph's no-progress stop names it.
run_stages() {
  local stage base range="" review
  review="$(dirname "$ISSUES_DIR")/reviews/$(basename "$TICKET")"
  # A rerun must not pass the last run's review off as this one.
  rm -f "$review"
  base="$(branch_head)"
  for stage in $STAGES; do
    run_stage "$stage" "$range"
    if [[ "$(status_of "$TICKET")" == "blocked-by-agent" ]]; then
      echo "[ralph] stage $stage blocked $(basename "$TICKET"), ending the iteration"
      return 0
    fi
    range="$(commit_range "$base")"
    if [ -z "$range" ]; then
      echo "[ralph] stage $stage left no commits on $BRANCH, ending the iteration"
      return 0
    fi
    "$ROOT/scripts/mark-stage.sh" "$CHECKOUT" "$stage" "$range"
  done
  finish_ticket "$review"
}

# The checks run once per feature, so the promise has to wait for the last
# ticket: a slug still waiting on a person keeps its draft pull requests.
all_tickets_finished() {
  local sort_key ticket_status ticket_name
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    [[ "$ticket_status" == "done" || "$ticket_status" == "wontfix" ]] || return 1
  done < <(sorted_ticket_rows "$ISSUES_DIR")
  return 0
}

# A feature has one pull request per repo, so the Repo lines name them all.
feature_repos() {
  local ticket_path
  while IFS= read -r ticket_path; do
    repo_of "$ticket_path"
    printf '\n'
  done < <(find "$ISSUES_DIR" -maxdepth 1 -name '*.md' -print) | grep -v '^$' | LC_ALL=C sort -u
}

# Prints "checkout, number, url, draft" tab-separated, and nothing for a repo
# with no checkout or no open pull request: a docs-only slug has none to check.
feature_pull_request() {
  local target="$1" checkout pull_requests
  [[ "$target" == "workspace" ]] || target="repos/$target"
  checkout="$(target_checkout "$target" 2> /dev/null)" || return 0
  [ -d "$checkout" ] || return 0
  pull_requests="$(cd "$checkout" && gh pr list --head "$BRANCH" --state open --json number,url,isDraft 2> /dev/null || true)"
  jq -r --arg checkout "$checkout" '.[0] // empty | [$checkout, .number, .url, .isDraft] | @tsv' \
    <<< "${pull_requests:-[]}" 2> /dev/null || true
}

# A repo without pull request workflows would be waited on until the timeout.
has_pull_request_checks() {
  grep -qsE '^[[:space:]]*pull_request:' "$1"/.github/workflows/*.yml "$1"/.github/workflows/*.yaml
}

# gh exits non-zero while a check is pending or red and prints nothing when
# none is reported yet, and neither is an error here.
pull_request_checks() {
  local checks
  checks="$(cd "$1" && gh pr checks "$2" --json name,bucket,link 2> /dev/null || true)"
  printf '%s' "${checks:-[]}"
}

# Prints the finished checks. A draft push leaves skipped checks on the head
# commit, so skipped ones do not count as started: reading them as green would
# pass a pull request whose real checks have not been queued yet.
wait_for_checks() {
  local checkout="$1" number="$2" waited=0 checks live pending limit
  while :; do
    checks="$(pull_request_checks "$checkout" "$number")"
    live="$(jq '[.[] | select(.bucket != "skipping" and .bucket != "cancel")] | length' <<< "$checks")"
    pending="$(jq '[.[] | select(.bucket == "pending")] | length' <<< "$checks")"
    if [ "$live" -gt 0 ] && [ "$pending" -eq 0 ]; then
      printf '%s' "$checks"
      return 0
    fi
    limit="$CHECKS_TIMEOUT_SECONDS"
    [ "$live" -gt 0 ] || limit="$CHECKS_START_SECONDS"
    [ "$waited" -lt "$limit" ] || return 1
    sleep "$CHECKS_POLL_SECONDS"
    waited=$((waited + (CHECKS_POLL_SECONDS > 0 ? CHECKS_POLL_SECONDS : 1)))
  done
}

# One past the highest ticket, so the fix ticket runs after everything it fixes.
next_ticket_number() {
  local highest
  highest="$(sorted_ticket_rows "$ISSUES_DIR" | awk -F '\t' '$1 != "999999" { key = $1 } END { print key + 0 }')"
  printf '%02d' "$((highest + 1))"
}

# Red checks become a ticket, so the fix goes through the same stages and the
# same stops as any other work. After CHECK_FIX_ROUNDS tickets for one repo the
# next one is written blocked-by-agent: a third automatic try would hit the same
# wall, and blocked-by-agent is what afk-ralph and batch-ralph stop on.
write_checks_ticket() {
  local repo="$1" url="$2" failed="$3" ticket_path rounds status="ready-for-agent"
  rounds="$(find "$ISSUES_DIR" -maxdepth 1 -name "*-pr-checks-$repo.md" | wc -l | tr -d ' ')"
  [ "$rounds" -lt "$CHECK_FIX_ROUNDS" ] || status="blocked-by-agent"
  ticket_path="$ISSUES_DIR/$(next_ticket_number)-pr-checks-$repo.md"
  cat > "$ticket_path" <<EOF
# Fix the red pull request checks in $repo

Status: $status

Repo: $repo

**Blocked by:** None

**Verification:** Run the command behind each failing check locally.

Every ticket was done, so the runner marked $url ready for review, and these checks failed:

$(jq -r '.[] | "- \(.name): \(.link)"' <<< "$failed")

Read each failure with \`gh run view <run id> --log-failed\`; the run id is the number after \`/runs/\` in the link. Fix the cause in this repo, not the check. The pull request is a draft again, and the runner runs the checks once more when this ticket is done.

## Acceptance criteria

- [ ] The command behind each check listed above exits 0 locally
EOF
  if [ "$status" == "blocked-by-agent" ]; then
    printf '\n## Comments\n\nBlocked by the runner: the checks are still red after %s fix tickets, so a person has to read them.\n' \
      "$rounds" >> "$ticket_path"
  fi
  echo "[ralph] checks are red on $url, wrote $(basename "$ticket_path") as $status"
}

# The step after the last ticket. Pull requests stay drafts while tickets land,
# so their checks run here once instead of on every push. Returns 1 when a
# pull request is not green, which holds the complete promise back.
check_pull_requests() {
  local repo checkout number url draft checks failed red=0
  while IFS= read -r repo; do
    IFS=$'\t' read -r checkout number url draft < <(feature_pull_request "$repo") || continue
    [ "$draft" == "true" ] || continue
    echo "[ralph] every ticket is done, marking $url ready for review"
    if ! (cd "$checkout" && gh pr ready "$number"); then
      echo "[ralph] gh pr ready failed for $url"
      return 1
    fi
  done < <(feature_repos)

  # A second pass, so the checks of every repo are already running during the first wait.
  while IFS= read -r repo; do
    IFS=$'\t' read -r checkout number url draft < <(feature_pull_request "$repo") || continue
    has_pull_request_checks "$checkout" || continue
    echo "[ralph] waiting for the checks on $url"
    if ! checks="$(wait_for_checks "$checkout" "$number")"; then
      echo "[ralph] the checks on $url did not finish in time, run again once they have"
      red=1
      continue
    fi
    failed="$(jq -c '[.[] | select(.bucket == "fail")]' <<< "$checks")"
    if [ "$failed" == "[]" ]; then
      echo "[ralph] checks are green on $url"
      continue
    fi
    red=1
    # Back to draft, so the fix ticket's pushes start no checks either.
    (cd "$checkout" && gh pr ready "$number" --undo) || true
    write_checks_ticket "$repo" "$url" "$failed"
  done < <(feature_repos)
  return "$red"
}

main() {
  SLUG="${1:?usage: ralph-once.sh <feature-slug>}"
  MODEL="${MODEL:-}"
  # Seconds. The start limit covers GitHub queueing the checks after the pull
  # request turns ready; the timeout covers the slowest check.
  CHECKS_POLL_SECONDS="${RALPH_CHECKS_POLL_SECONDS:-15}"
  CHECKS_START_SECONDS="${RALPH_CHECKS_START_SECONDS:-180}"
  CHECKS_TIMEOUT_SECONDS="${RALPH_CHECKS_TIMEOUT_SECONDS:-3600}"
  CHECK_FIX_ROUNDS=2
  # Seconds. Six hours covers a 5-hour limit and gives up on a weekly one.
  LIMIT_WAIT_SECONDS="${RALPH_LIMIT_WAIT_SECONDS:-21600}"
  LIMIT_POLL_SECONDS="${RALPH_LIMIT_POLL_SECONDS:-900}"
  MODEL_FLAG=""
  if [ -n "$MODEL" ]; then
    MODEL_FLAG="--model $MODEL"
  fi
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  ISSUES_DIR="$ROOT/.scratch/$SLUG/issues"
  PRD="$(prd_file)"
  # Commits and PR bodies are public, so they carry the repo path, not this machine's.
  PRD_PATH="${PRD#"$ROOT"/}"
  # Same picker afk-ralph's no-progress stop reads.
  source "$ROOT/scripts/ralph-ticket-status.sh"
  source "$ROOT/scripts/ralph-worktree.sh"

  [ -d "$ISSUES_DIR" ] || { echo "no issues dir: $ISSUES_DIR"; exit 1; }

  # Before the pick, so a broken ticket stops the run even when it is not next.
  "$ROOT/scripts/ticket-lint.sh" "$ISSUES_DIR"

  BRANCH="feat/$SLUG"

  # Nothing runnable is not always success: afk-ralph checks the ticket statuses.
  # A dry run must not turn a pull request ready, so it skips the checks.
  TICKET="$(next_ticket "$ISSUES_DIR")"
  if [ -z "$TICKET" ]; then
    if [[ "${PRINT_PROMPT:-}" != "1" ]] && all_tickets_finished; then
      command -v jq > /dev/null || { echo "ralph-once needs jq to read the checks"; exit 1; }
      check_pull_requests || return 0
    fi
    printf '<promise>COMPLETE</promise>\n'
    return 0
  fi

  # No fallback to the ticket's text: the lint has rejected a ticket without one.
  TARGET_REPO="$(repo_of "$TICKET")"
  [[ "$TARGET_REPO" == "workspace" ]] || TARGET_REPO="repos/$TARGET_REPO"
  CHECKOUT="$(target_checkout "$TARGET_REPO")" || exit 1
  PR_BASE="$(pr_base)" || exit 1
  LOG_DIR="$ROOT/.scratch/$SLUG/logs"

  if [[ "${PRINT_PROMPT:-}" == "1" ]]; then
    print_prompts
    return 0
  fi

  command -v jq > /dev/null || { echo "ralph-once needs jq to show progress"; exit 1; }
  run_stages
}

main "$@"; exit $?
