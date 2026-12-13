#!/usr/bin/env bash
# afk-ralph.sh <feature-slug> [max-iterations]
#
# Capped loop over ralph-once.sh. The ticket lint runs first and a failure stops
# the slug before any iteration. Before each call, read ticket Status lines
# in .scratch/<slug>/issues. A blocked-by-agent ticket stops the slug: an agent
# or the runner gave up on it, and a person decides what comes next. That stop
# does not print the complete promise and does not call the agent. Tickets the
# agent cannot take (blocked, ready-for-human, needs-info, needs-triage) do not
# stop the loop: ralph-once skips them and picks the lowest ready-for-agent
# ticket whose blockers are done or wontfix.
#
# ralph-once still prints <promise>COMPLETE</promise> when it believes no
# ready-for-agent ticket remains. That promise is success only when every
# ticket is done or wontfix. Otherwise the loop exits non-zero.
#
# An iteration that leaves the same ticket next also stops the loop, naming the
# ticket: a rerun would hit the same wall.
#
# Env vars (exported to ralph-once.sh, same semantics as a direct run):
#   MODEL=<model-id>      model override (default: unset -> Claude Code default)
#
# WARNING: Do NOT run this AFK until ralph-once.sh has run one ticket through
# to a reviewed pull request on your repos. Watch that run before you leave one alone.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

# Print a stop sentence and return 1 when this iteration must not call the
# agent. Only blocked-by-agent stops: a failed ticket can leave half-done work
# on the feature branch, so the loop waits for a person to look at it. A plain
# blocked ticket waits on a person or a dependency and holds back only the
# tickets that name it in Blocked by.
stop_sentence() {
  local sort_key ticket_status ticket_name
  local blocked_list=""
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    if [[ "$ticket_status" == "blocked-by-agent" ]]; then
      if [[ -z "$blocked_list" ]]; then
        blocked_list="$ticket_name"
      else
        blocked_list="$blocked_list, $ticket_name"
      fi
    fi
  done < <(sorted_ticket_rows "$1")
  if [[ -n "$blocked_list" ]]; then
    printf 'afk-ralph: stopping; blocked-by-agent: %s\n' "$blocked_list"
    return 1
  fi
  return 0
}

# Lowest unfinished ticket as "name is still status". Empty (return 1) only
# when every ticket is done or wontfix, the only time the promise is real.
lowest_unfinished() {
  local sort_key ticket_status ticket_name
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    if [[ "$ticket_status" != "done" && "$ticket_status" != "wontfix" ]]; then
      printf '%s is still %s' "$ticket_name" "$ticket_status"
      return 0
    fi
  done < <(sorted_ticket_rows "$1")
  return 1
}

# Stream the child when a terminal accepts a write. The device node can exist
# and still fail the open (ENXIO); a failed tee would abort the iteration
# before the promise is checked. Stderr is redirected first so that rejection
# does not print on every iteration. Without a terminal, stderr still shows
# the transcript and stdout still fills the capture. Stderr is read first: a
# batch started from a terminal keeps that terminal, and batch-ralph status reads
# the stage lines from the log stderr points at.
run_ralph_once() {
  if [[ -t 2 ]] && : 2>/dev/null >/dev/tty; then
    "$DIR/ralph-once.sh" "$SLUG" 2>&1 | tee /dev/tty
    return
  fi
  "$DIR/ralph-once.sh" "$SLUG" 2>&1 | tee /dev/stderr
}

main() {
  SLUG="${1:?usage: afk-ralph.sh <feature-slug> [max-iterations]}"
  MAX="${2:-20}"
  DIR="$(cd "$(dirname "$0")" && pwd)"
  ROOT="$(cd "$DIR/.." && pwd)"
  ISSUES_DIR="$ROOT/.scratch/$SLUG/issues"
  # Same Status read batch-ralph uses, so a status line matches this stop.
  source "$DIR/ralph-ticket-status.sh"

  # Here as well as in ralph-once, so a broken slug stops before the loop starts.
  "$DIR/ticket-lint.sh" "$ISSUES_DIR"

  # Same knob ralph-once.sh reads, so model selection matches a single iteration.
  export MODEL="${MODEL:-}"

  echo "Starting AFK Ralph: slug=$SLUG, max=$MAX, model=${MODEL:-<claude default>}"

  local i sentence ticket_before ticket_after unfinished
  for i in $(seq 1 "$MAX"); do
    # Re-read every iteration: the previous call may have set its ticket to
    # blocked-by-agent.
    if ! sentence="$(stop_sentence "$ISSUES_DIR")"; then
      printf '%s\n' "$sentence"
      exit 1
    fi
    ticket_before="$(next_ticket "$ISSUES_DIR")"
    echo "=== Ralph iteration $i/$MAX (slug=$SLUG) ==="
    OUT="$(run_ralph_once)"
    if grep -q "<promise>COMPLETE</promise>" <<<"$OUT"; then
      if unfinished="$(lowest_unfinished "$ISSUES_DIR")"; then
        printf 'afk-ralph: not exiting successfully; %s\n' "$unfinished"
        exit 1
      fi
      echo "All ready tickets done after $i iteration(s)."
      exit 0
    fi
    ticket_after="$(next_ticket "$ISSUES_DIR")"
    if [[ -n "$ticket_after" && "$ticket_after" == "$ticket_before" ]]; then
      printf 'afk-ralph: stopping; %s is still next after iteration %s\n' "$(basename "$ticket_after")" "$i"
      exit 1
    fi
  done

  echo "Hit iteration cap ($MAX) without COMPLETE; inspect remaining tickets."
  exit 1
}

main "$@"; exit $?
