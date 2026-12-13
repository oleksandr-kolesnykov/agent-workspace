#!/usr/bin/env bash
#
# config.sh - the one reader of workspace.json for the shell scripts.
#
# workspace.json is the only place that names repos. Every script asks this
# reader instead of parsing the file, so a broken config fails the same way,
# with one line, wherever it is read.
#
# Usage:
#   ./scripts/config.sh repos                    # repo names, one per line
#   ./scripts/config.sh field <repo> <field>     # one field of one repo
#   ./scripts/config.sh protected-branches       # protected branches, main and master if unset
#   ./scripts/config.sh check                    # validate only
#
# A missing optional field prints nothing. A list prints one item per line.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="$ROOT/workspace.json"

# The first problem in the config as one sentence, or nothing when it is valid.
# Kept in step with the checks in .claude/hooks/workspace_config.py.
VALIDATE='
if type != "object" then "the top level is not an object"
elif (.repos | type) != "array" then "\"repos\" is missing or not a list"
elif ((.protectedBranches // []) | type) != "array" then "\"protectedBranches\" is not a list"
else
  [ .repos | to_entries[]
    | (.key + 1) as $number
    | .value
    | if type != "object" then "repo \($number) is not an object"
      elif (.name | type) != "string" or .name == "" then "repo \($number) has no \"name\""
      elif (.url | type) != "string" or .url == "" then "repo \"\(.name)\" has no \"url\""
      elif (.name | contains("/")) then "repo name \"\(.name)\" contains a slash"
      elif .name == "." or .name == ".." then "repo name \"\(.name)\" is not a folder name"
      else empty
      end
  ]
  + ( [ .repos[] | objects | .name ] | group_by(.) | map(select(length > 1) | "repo name \"\(.[0])\" appears more than once") )
  | first // empty
end
'

# Prints one line on stderr and stops.
#
# @param $1 what is wrong with the config
die() {
  echo "workspace.json: $1" >&2
  exit 1
}

# Stops on the first problem, so no caller acts on a half-valid config.
validate() {
  [[ -f "$CONFIG" ]] || die "not found at $CONFIG"
  jq empty "$CONFIG" 2>/dev/null || die "not valid JSON"
  local problem
  problem="$(jq -r "$VALIDATE" "$CONFIG")"
  [[ -z "$problem" ]] || die "$problem"
}

# Prints a value as text: strings as they are, lists one item per line, nothing for null.
PRINT_VALUE='if . == null then empty elif type == "array" then .[] | tostring elif type == "string" then . else tojson end'

# Prints the Usage lines of the header, so the help cannot drift from the comment.
usage() {
  sed -n '9,13p' "$0" | sed 's/^# //' >&2
  exit 2
}

command="${1:-}"
case "$command" in
  repos)
    validate
    jq -r '.repos[].name' "$CONFIG"
    ;;
  field)
    [[ $# -eq 3 ]] || usage
    validate
    repo="$2"
    field="$3"
    jq -e --arg repo "$repo" 'any(.repos[]; .name == $repo)' "$CONFIG" > /dev/null \
      || die "no repo named \"$repo\""
    jq -r --arg repo "$repo" --arg field "$field" \
      ".repos[] | select(.name == \$repo) | .[\$field] | $PRINT_VALUE" "$CONFIG"
    ;;
  protected-branches)
    validate
    # Missing means main and master, kept in step with .claude/hooks/workspace_config.py.
    jq -r "(.protectedBranches // [\"main\", \"master\"]) | $PRINT_VALUE" "$CONFIG"
    ;;
  check)
    validate
    ;;
  *)
    usage
    ;;
esac
