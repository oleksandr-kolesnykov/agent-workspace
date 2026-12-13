#!/usr/bin/env bash
#
# setup.sh - check the tools and clone every repo in workspace.json under repos/.
#
# A repo already cloned is skipped, so run it again after adding a repo to the
# config. Run ./scripts/update.sh to pull the clones later.
#
# Usage:
#   ./scripts/setup.sh
#
set -uo pipefail  # NOT -e: one failed clone must not stop the others

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPTS_DIR")"
CONFIG_READER="$SCRIPTS_DIR/config.sh"

# Names every missing tool at once, so a user fixes them in one pass instead of
# finding out halfway through a Ralph run.
check_tools() {
  local missing=() tool
  for tool in git jq python3; do
    command -v "$tool" > /dev/null 2>&1 || missing+=("$tool")
  done
  command -v claude > /dev/null 2>&1 || missing+=("claude (Claude Code)")
  if ! command -v gh > /dev/null 2>&1; then
    missing+=("gh (GitHub CLI)")
  elif ! gh auth status > /dev/null 2>&1; then
    missing+=("a signed-in gh: run gh auth login")
  fi
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "Setup needs these before it can run:" >&2
    printf '  missing: %s\n' "${missing[@]}" >&2
    exit 1
  fi
}

check_tools

# Read the whole list first: a broken config stops setup before any clone.
names="$("$CONFIG_READER" repos)" || exit 1
if [[ -z "$names" ]]; then
  echo "workspace.json lists no repos. Add each repo's name and url, then run this again."
  exit 0
fi

FAILED=()
while IFS= read -r name; do
  path="repos/$name"
  if [[ -d "$ROOT/$path/.git" ]]; then
    echo "skip  $path (already cloned)"
    continue
  fi
  url="$("$CONFIG_READER" field "$name" url)" || exit 1
  echo "clone $path <- $url"
  mkdir -p "$ROOT/repos"
  if ! git clone --quiet "$url" "$ROOT/$path"; then
    echo "FAIL  $path: git clone failed" >&2
    FAILED+=("$path")
  fi
done <<< "$names"

echo
if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "${#FAILED[@]} repo(s) failed to clone: ${FAILED[*]}" >&2
  exit 1
fi
echo "Done. Run ./scripts/update.sh to pull the clones later."
