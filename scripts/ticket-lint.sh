#!/usr/bin/env bash
# ticket-lint.sh <issues-dir>
#
# Checks every ticket in a slug before a runner spends a session on it: Status,
# Repo, Blocked by, Verification, at least one acceptance checkbox, and blockers
# that exist. Prints one line per problem, naming the ticket, and exits 1.
# ralph-once, afk-ralph and batch-ralph all run it first.
#
# Repo must be one repo name from workspace.json, read through config.sh next
# to this script, or workspace for the workspace repo itself.
#
# Implementation slugs only. Wayfinder decision tickets carry no Repo line and
# fail here, which is fine: Ralph never runs them.
#
# The whole body is a function, and the last line calls it and exits. Tickets
# edit this file from inside a run, and bash reads a script as it goes, so
# anything left to read after the call would come from the rewritten file.
set -euo pipefail

# Repo names a ticket may target: every repo in workspace.json, then workspace
# for the workspace repo itself. Filled once by main, before any ticket is read.
ACCEPTED_REPOS=()

# A whole-value match, so "backend frontend" is not read as backend.
#
# @param $1 the Repo line's value
# @returns 0 when the value is an accepted name
accepted_repo() {
  local name
  for name in "${ACCEPTED_REPOS[@]}"; do
    [[ "$1" == "$name" ]] && return 0
  done
  return 1
}

# The accepted names as one comma-separated list, for the failure message.
accepted_list() {
  local joined
  joined="$(printf '%s, ' "${ACCEPTED_REPOS[@]}")"
  printf '%s' "${joined%, }"
}

# One line per gap, so a ticket with three gaps is fixed in one pass.
ticket_problems() {
  local ticket_path="$1" rows="$2" repo number
  if [[ "$(status_of "$ticket_path")" == "missing" ]]; then
    printf 'no Status line\n'
  fi
  repo="$(repo_of "$ticket_path")"
  if [[ -z "$repo" ]]; then
    printf 'no Repo line\n'
  elif ! accepted_repo "$repo"; then
    printf 'Repo is "%s", not one of %s\n' "$repo" "$(accepted_list)"
  fi
  if [[ ! "$(blocked_by_value "$ticket_path")" =~ [^[:space:]] ]]; then
    printf 'no Blocked by line\n'
  fi
  if ! grep -qE '^\*\*Verification:\*\*[[:space:]]*[^[:space:]]|^## Verification[[:space:]]*$' "$ticket_path"; then
    printf 'no Verification line or heading\n'
  fi
  if ! grep -qE '^[[:space:]]*- \[[ xX]\]' "$ticket_path"; then
    printf 'no acceptance checkbox\n'
  fi
  while IFS= read -r number; do
    [[ -n "$number" ]] || continue
    if ! ticket_number_exists "$rows" "$number"; then
      printf 'Blocked by names %s, which has no ticket\n' "$number"
    fi
  done < <(blockers_of "$ticket_path")
}

main() {
  local issues_dir="${1:?usage: ticket-lint.sh <issues-dir>}"
  local script_dir rows sort_key ticket_status ticket_name problem names name
  local failed=0
  script_dir="$(cd "$(dirname "$0")" && pwd)"
  source "$script_dir/ralph-ticket-status.sh"

  if [[ ! -d "$issues_dir" ]]; then
    printf 'ticket-lint: no issues dir: %s\n' "$issues_dir" >&2
    return 1
  fi

  # A broken config fails the whole slug with the reader's one line, before
  # any ticket is judged against a list that could not be read.
  if ! names="$("$script_dir/config.sh" repos)"; then
    return 1
  fi
  while IFS= read -r name; do
    [[ -n "$name" ]] && ACCEPTED_REPOS+=("$name")
  done <<<"$names"
  ACCEPTED_REPOS+=(workspace)

  rows="$(sorted_ticket_rows "$issues_dir")"
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    while IFS= read -r problem; do
      printf 'ticket-lint: %s: %s\n' "$ticket_name" "$problem" >&2
      failed=1
    done < <(ticket_problems "$issues_dir/$ticket_name" "$rows")
  done <<<"$rows"
  return "$failed"
}

main "$@"; exit $?
