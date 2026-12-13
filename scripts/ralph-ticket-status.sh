# Shared Status read and ticket pick for ralph-once, afk-ralph, batch-ralph and
# ticket-lint. Sourced, not executed. The loop and the batch status line have
# to see the same ticket order and the same tokens, or a slug can look in
# progress while the loop has already stopped.

# A missing Status must not look done, or a broken ticket is skipped and the
# slug can be declared finished.
status_of() {
  local line
  line="$(grep -m1 -E '^Status:[[:space:]]*' "$1" 2>/dev/null || true)"
  line="${line#Status:}"
  line="${line//$'\r'/}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  line="${line%%[[:space:]]*}"
  if [[ -z "$line" ]]; then
    printf 'missing'
    return 0
  fi
  printf '%s' "$line"
}

# The whole value, not the first word as in status_of: "backend frontend" has
# to fail the lint, not run as backend. Empty when the line is missing.
repo_of() {
  local line
  line="$(grep -m1 -E '^Repo:' "$1" 2>/dev/null || true)"
  line="${line#Repo:}"
  line="${line//$'\r'/}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  printf '%s' "$line"
}

# Zero-padded so ticket 10 sorts after 9. A plain name sort puts "10" first,
# and a leading zero would be octal in arithmetic.
ticket_sort_key() {
  local ticket_name
  ticket_name="$(basename "$1")"
  if [[ "$ticket_name" =~ ^([0-9]+) ]]; then
    printf '%06d' "$((10#${BASH_REMATCH[1]}))"
    return 0
  fi
  printf '999999'
}

# A missing directory is not an error. find would fail the caller under
# set -e, and ralph-once reports the missing issues directory itself.
sorted_ticket_rows() {
  local issues_dir="$1"
  [[ -d "$issues_dir" ]] || return 0
  local ticket_path ticket_status ticket_name sort_key rows
  rows=""
  while IFS= read -r ticket_path; do
    [[ -n "$ticket_path" ]] || continue
    ticket_status="$(status_of "$ticket_path")"
    ticket_name="$(basename "$ticket_path")"
    sort_key="$(ticket_sort_key "$ticket_path")"
    rows="${rows}$(printf '%s\t%s\t%s' "$sort_key" "$ticket_status" "$ticket_name")"$'\n'
  done < <(find "$issues_dir" -maxdepth 1 -name '*.md' -print)
  printf '%s' "$rows" | LC_ALL=C sort -t $'\t' -k1,1 -k3,3
}

# The text after the label, bold or plain, so the pick and the lint read the
# same line. Empty when the line is missing.
blocked_by_value() {
  local value
  value="$(grep -m1 -E '^(\*\*)?Blocked by:' "$1" 2>/dev/null || true)"
  value="${value#\*\*}"
  value="${value#Blocked by:}"
  value="${value#\*\*}"
  printf '%s' "$value"
}

# One plain integer per line. A blocker is a number followed by " - " at the
# start of the value or after a comma, because titles contain commas: in
# "06 - ESLint, Prettier, day-1 check, 08 - Baseline" only 6 and 8 count.
blockers_of() {
  local value part
  local pattern='^[[:space:]]*([0-9]+) - '
  value="$(blocked_by_value "$1")"
  while IFS= read -r -d ',' part || [[ -n "$part" ]]; do
    if [[ "$part" =~ $pattern ]]; then
      printf '%d\n' "$((10#${BASH_REMATCH[1]}))"
    fi
  done <<<"$value"
}

# A number with no ticket is not finished: a typo in Blocked by holds the
# ticket back instead of releasing it.
blocker_is_finished() {
  local rows="$1" number="$2" sort_key ticket_status ticket_name
  local found=1
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    [[ "$((10#$sort_key))" == "$number" ]] || continue
    if [[ "$ticket_status" != "done" && "$ticket_status" != "wontfix" ]]; then
      return 1
    fi
    found=0
  done <<<"$rows"
  return "$found"
}

# Compared as numbers, so "03" in a Blocked by line finds 3-title.md.
ticket_number_exists() {
  local rows="$1" number="$2" sort_key ticket_status ticket_name
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ -n "${ticket_name:-}" ]] || continue
    if [[ "$((10#$sort_key))" == "$number" ]]; then
      return 0
    fi
  done <<<"$rows"
  return 1
}

# Picked here, once, so every stage of an iteration and the no-progress stop
# in afk-ralph see the same ticket. Prints the path of the lowest ready-for-agent
# ticket whose blockers are all done or wontfix, and nothing when none is.
next_ticket() {
  local issues_dir="$1" rows sort_key ticket_status ticket_name number runnable
  rows="$(sorted_ticket_rows "$issues_dir")"
  while IFS=$'\t' read -r sort_key ticket_status ticket_name; do
    [[ "${ticket_status:-}" == "ready-for-agent" ]] || continue
    runnable=1
    while IFS= read -r number; do
      [[ -n "$number" ]] || continue
      blocker_is_finished "$rows" "$number" || runnable=0
    done < <(blockers_of "$issues_dir/$ticket_name")
    if [[ "$runnable" -eq 1 ]]; then
      printf '%s' "$issues_dir/$ticket_name"
      return 0
    fi
  done <<<"$rows"
  return 0
}
