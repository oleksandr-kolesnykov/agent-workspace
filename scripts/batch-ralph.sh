#!/usr/bin/env bash
# batch-ralph.sh start <slug> [<slug>]...
# batch-ralph.sh status
# batch-ralph.sh rerun <slug>
# batch-ralph.sh stop <slug>
# batch-ralph.sh clean <slug>
#
# One worktree per repo in workspace.json for each slug, at
# worktrees/<slug>/repos/<name> on feat/<slug>, with the repo's copyFiles copied
# in and its install run. No workspace worktree: the loop launches from this
# checkout with RALPH_WORKTREE set, so tickets, PRD, rules, hooks and scripts are
# read here and a comment or status change is seen on the next iteration. Each
# slug is its own afk-ralph process: a blocked or waiting slug exits that
# process and does not signal the others.
#
# A repo's envSetup runs when its slug starts and its envTeardown at clean, with
# the slug, a slot number and the worktree path, so each slug can get its own
# test resources. With both empty, slugs share the repo's own test setup.
#
# stop ends one slug's agent and everything it started. clean runs the
# teardowns, removes one slug's worktrees and frees its slot. It refuses a
# running agent and uncommitted work, and keeps the feat/<slug> branches. A
# clean that fails part way can run again.
#
# start and rerun run the ticket lint per slug. A slug that fails is not
# launched and gets no worktree; the other slugs in the batch still start. Both
# also finish a worktree set that a failed start left part way.
#
# status prints one line per slug: blocked, waiting on you, in progress, stopped
# or done, then the current ticket and stage from the log. stopped is a slug whose
# next ticket is ready for the agent while no agent runs, with the reason the log
# gives: an unticked acceptance box, the usage limit, a stage that left no
# commits, or "agent not running" when the log does not say.
#
# MODEL is passed through to afk-ralph.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
# Same Status read afk-ralph uses, so the status word matches the loop's stop.
source "$DIR/ralph-ticket-status.sh"
source "$DIR/ralph-worktree.sh"

# An empty invocation must not fall through into start.
usage() {
  printf 'usage: batch-ralph.sh start <slug> [<slug>]...\n' >&2
  printf '       batch-ralph.sh status\n' >&2
  printf '       batch-ralph.sh rerun <slug>\n' >&2
  printf '       batch-ralph.sh stop <slug>\n' >&2
  printf '       batch-ralph.sh clean <slug>\n' >&2
  exit 2
}

# A missing issues directory is waiting on you: the tickets have to be put
# back before the loop can run. A blocked-by-agent ticket is blocked, matching
# the stop in afk-ralph. Otherwise a ticket the loop can pick (the same pick
# as ralph-once) is in progress, every ticket done or wontfix is done, and
# anything else is waiting on a person.
classify_issues() {
  local issues_dir="$1"
  if [[ ! -d "$issues_dir" ]]; then
    printf 'waiting on you'
    return 0
  fi
  local sort_key ticket_status ticket_name
  local blocked=0 open=0
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    if [[ "$ticket_status" == "blocked-by-agent" ]]; then
      blocked=1
    fi
    if [[ "$ticket_status" != "done" && "$ticket_status" != "wontfix" ]]; then
      open=1
    fi
  done < <(sorted_ticket_rows "$issues_dir")
  if [[ "$blocked" -eq 1 ]]; then
    printf 'blocked'
    return 0
  fi
  if [[ "$open" -eq 0 ]]; then
    printf 'done'
    return 0
  fi
  if [[ -n "$(next_ticket "$issues_dir")" ]]; then
    printf 'in progress'
    return 0
  fi
  printf 'waiting on you'
}

# A recycled pid must not count as this slug's agent, because stop signals what
# this accepts. Another slug's runner, or a tail of the log, also has afk-ralph in
# its command, so the match ends on the one argument launch_agent passes.
agent_running() {
  local pidfile="$1" slug="$2"
  [[ -f "$pidfile" ]] || return 1
  local pid
  pid="$(tr -d '[:space:]' < "$pidfile")"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  local command
  command="$(ps -p "$pid" -ww -o command= 2>/dev/null || true)"
  [[ "$command" == *"afk-ralph.sh $slug" ]]
}

# The last "[ralph] stage <stage>: <ticket>" line run_stage printed, as
# "<ticket>, <stage>". Its other stage lines have no colon after the name and
# report an end, not a start. Empty before the first stage, and once that ticket
# is finished: a slug waiting on ticket 02 must not send you to the 01 it just
# closed.
current_stage() {
  local logfile="$1" issues_dir="$2" line ticket ticket_status
  [[ -f "$logfile" ]] || return 0
  line="$(grep -E '^\[ralph\] stage [a-z-]+: ' "$logfile" | tail -n 1 || true)"
  [[ -n "$line" ]] || return 0
  line="${line#\[ralph\] stage }"
  ticket="${line#*: }"
  ticket_status="$(status_of "$issues_dir/$ticket")"
  if [[ "$ticket_status" == "done" || "$ticket_status" == "wontfix" ]]; then
    return 0
  fi
  printf '%s, %s' "$ticket" "${line%%: *}"
}

# What the runner printed after its last stage line, as one word: criteria,
# limit, idle or waiting. A new stage line clears it, so a clue from an earlier
# ticket is never read as the reason for this one.
log_clue() {
  local logfile="$1"
  [[ -f "$logfile" ]] || return 0
  awk '
    /^\[ralph\] stage [a-z-]+: / { clue = ""; next }
    /stays ready-for-agent: open criteria remain/ { clue = "criteria" }
    /^\[ralph\] stage [a-z-]+ left no commits/ { clue = "idle" }
    /^\[ralph\] usage limit hit/ { clue = "waiting" }
    /^\[ralph\] usage limit reset/ { clue = "" }
    /^\[ralph\] usage limit: no reset/ { clue = "limit" }
    END { print clue }
  ' "$logfile"
}

# "in progress" told the reader to wait when the slug was waiting for them, so a
# slug with no agent says why it stopped. The stage is kept only when the log
# gives no reason, because then it is the one clue left.
stopped_details() {
  local clue="$1" details="$2" issues_dir="$3" ticket open reason=""
  ticket="${details%%, *}"
  case "$clue" in
    limit) reason="usage limit" ;;
    idle) reason="the last stage left no commits" ;;
    criteria)
      open="$(awk '/^## Comments/ { exit } /^[[:space:]]*- \[ \]/ { count++ } END { print count + 0 }' \
        "$issues_dir/$ticket" 2> /dev/null || true)"
      if [[ "${open:-0}" -eq 1 ]]; then
        reason="1 acceptance box unticked"
      elif [[ "${open:-0}" -gt 1 ]]; then
        reason="$open acceptance boxes unticked"
      fi
      ;;
  esac
  if [[ -n "$reason" && -n "$ticket" ]]; then
    printf '%s, %s' "$ticket" "$reason"
    return 0
  fi
  printf '%s' "${details:+$details, }agent not running"
}

# nohup so the subshell can exit after setting this checkout as cwd: settings,
# rules and hooks load from it. The subshell only exists for that cwd; the agent
# ignores SIGHUP.
launch_agent() {
  local dest="$1" slug="$2"
  local pidfile="$dest/.batch-ralph/pid"
  local logfile="$dest/.batch-ralph/afk-ralph.log"
  if agent_running "$pidfile" "$slug"; then
    printf 'batch-ralph: %s already running\n' "$slug"
    return 0
  fi
  if [[ ! -x "$DIR/afk-ralph.sh" ]]; then
    printf 'batch-ralph: %s/afk-ralph.sh is not executable\n' "$DIR" >&2
    return 1
  fi
  mkdir -p "$dest/.batch-ralph" || return 1
  (
    cd "$ROOT" || exit 1
    RALPH_WORKTREE="$dest" nohup "$DIR/afk-ralph.sh" "$slug" >>"$logfile" 2>&1 &
    printf '%s\n' "$!" > "$pidfile"
  )
  if [[ $? -ne 0 ]]; then
    return 1
  fi
  printf 'batch-ralph: started %s\n' "$slug"
}

# Tickets are checked before the worktrees, so a slug that cannot run leaves
# nothing behind.
start_one() {
  local slug="$1"
  if ! valid_slug "$slug"; then
    printf 'batch-ralph: invalid slug %s\n' "$slug" >&2
    return 1
  fi
  local issues="$ROOT/.scratch/$slug/issues"
  if [[ ! -d "$issues" ]]; then
    printf 'batch-ralph: no issues for %s\n' "$slug" >&2
    return 1
  fi
  "$DIR/ticket-lint.sh" "$issues" || return 1
  prepare_worktree_set "$slug" || return 1
  local dest
  dest="$(worktree_path "$slug")"
  launch_agent "$dest" "$slug"
}

# One slug failing does not cancel the rest of the batch.
cmd_start() {
  local slug failed=0
  # || keeps a failed slug from aborting the loop under set -e. A blocked
  # slug pauses only itself; a start failure does the same.
  for slug in "$@"; do
    start_one "$slug" || failed=1
  done
  return "$failed"
}

# Read every slug without starting or stopping an agent. A slug whose agent has
# gone reads stopped until the tickets themselves change. Tickets come from this
# checkout, the one the loop reads. done has no current ticket to show.
cmd_status() {
  local root
  root="$(worktrees_root)"
  [[ -d "$root" ]] || return 0
  local dest slug word details clue line lines issues_dir logfile
  lines=""
  for dest in "$root"/*; do
    [[ -d "$dest" ]] || continue
    slug="$(basename "$dest")"
    valid_slug "$slug" || continue
    issues_dir="$ROOT/.scratch/$slug/issues"
    logfile="$dest/.batch-ralph/afk-ralph.log"
    word="$(classify_issues "$issues_dir")"
    details=""
    if [[ "$word" != "done" ]]; then
      details="$(current_stage "$logfile" "$issues_dir")"
    fi
    if [[ "$word" == "in progress" ]]; then
      clue="$(log_clue "$logfile")"
      if ! agent_running "$dest/.batch-ralph/pid" "$slug"; then
        word="stopped"
        details="$(stopped_details "$clue" "$details" "$issues_dir")"
      elif [[ "$clue" == "waiting" ]]; then
        details="${details:+$details, }waiting for the usage limit to reset"
      fi
    fi
    line="$slug: $word${details:+ ($details)}"
    lines="${lines}${line}"$'\n'
  done
  printf '%s' "$lines" | LC_ALL=C sort
}

# Rerun, stop and clean act on a slug start made, so a typo is an error and not a
# quiet success. Prints the slug's folder.
existing_worktree() {
  local slug="$1"
  if ! valid_slug "$slug"; then
    printf 'batch-ralph: invalid slug %s\n' "$slug" >&2
    return 1
  fi
  local dest
  dest="$(worktree_path "$slug")"
  if [[ ! -d "$dest" ]]; then
    printf 'batch-ralph: no worktree for %s\n' "$slug" >&2
    return 1
  fi
  printf '%s' "$dest"
}

# Rerun launches one slug. Other worktrees are not visited, so a running
# neighbour is left on its own pid.
cmd_rerun() {
  local slug="$1" dest
  dest="$(existing_worktree "$slug")" || exit 1
  "$DIR/ticket-lint.sh" "$ROOT/.scratch/$slug/issues" || exit 1
  # A start that failed part way leaves a slug status shows as agent not running,
  # so rerun is the next command typed and has to finish the set first.
  prepare_worktree_set "$slug" || exit 1
  launch_agent "$dest" "$slug"
}

# Parents before children, so stop_agent reaches a runner before the session it
# would otherwise replace with the next stage.
descendants() {
  local child
  for child in $(pgrep -P "$1" || true); do
    printf '%s\n' "$child"
    descendants "$child"
  done
}

# afk-ralph alone is not the agent: ralph-once, the Claude session and any test
# run sit under it and would carry on as orphans. The tree is read before the
# first signal, because a dead parent's children can no longer be found from it.
stop_agent() {
  local pidfile="$1" pid pids target attempt alive
  pid="$(tr -d '[:space:]' < "$pidfile")"
  pids="$pid $(descendants "$pid")"
  kill $pids 2>/dev/null || true
  for attempt in $(seq 1 15); do
    alive=""
    for target in $pids; do
      if kill -0 "$target" 2>/dev/null; then
        alive="$alive $target"
      fi
    done
    [[ -n "$alive" ]] || break
    sleep 0.2
  done
  if [[ -n "$alive" ]]; then
    kill -KILL $alive 2>/dev/null || true
  fi
  rm -f "$pidfile"
}

# Ends one slug's agent. Worktrees, slot and what envSetup made stay, so rerun
# can pick the slug up again.
cmd_stop() {
  local slug="$1" dest
  dest="$(existing_worktree "$slug")" || exit 1
  if ! agent_running "$dest/.batch-ralph/pid" "$slug"; then
    printf 'batch-ralph: %s is not running\n' "$slug"
    return 0
  fi
  stop_agent "$dest/.batch-ralph/pid"
  printf 'batch-ralph: stopped %s\n' "$slug"
}

# The slug's folder goes last: it is how a second clean finds a slug the first
# one could not finish.
cmd_clean() {
  local slug="$1" dest
  dest="$(existing_worktree "$slug")" || exit 1
  if agent_running "$dest/.batch-ralph/pid" "$slug"; then
    printf 'batch-ralph: %s is running, stop it first\n' "$slug" >&2
    exit 1
  fi
  clean_worktree_set "$slug" || exit 1
  rm -rf "$dest"
  printf 'batch-ralph: cleaned %s\n' "$slug"
}

# The first word is the command so a slug cannot be read as status.
main() {
  local cmd="${1:-}"
  if [[ -z "$cmd" ]]; then
    usage
  fi
  shift
  case "$cmd" in
    start)
      [[ $# -ge 1 ]] || usage
      cmd_start "$@"
      ;;
    status)
      [[ $# -eq 0 ]] || usage
      cmd_status
      ;;
    rerun)
      [[ $# -eq 1 ]] || usage
      cmd_rerun "$1"
      ;;
    stop)
      [[ $# -eq 1 ]] || usage
      cmd_stop "$1"
      ;;
    clean)
      [[ $# -eq 1 ]] || usage
      cmd_clean "$1"
      ;;
    *)
      usage
      ;;
  esac
}

main "$@"; exit $?
