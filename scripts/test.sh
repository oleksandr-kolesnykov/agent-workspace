#!/usr/bin/env bash
# Runs every script and hook test file, so a change to Ralph or a hook is checked
# with one command, locally and in CI. Each file runs on its own, one after
# another: a test that fails does not stop the rest, and a new *.test.sh file
# is picked up without editing this script.
set -uo pipefail

SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"

# A Ralph stage runs this command with its own stage and ticket set. The hooks
# under test read them, so clear them to give every test a plain session.
unset RALPH_STAGE RALPH_TICKET
FAILED=()
COUNT=0

shopt -s nullglob
TEST_FILES=("$SCRIPTS_DIR"/*.test.sh)
shopt -u nullglob

if [[ ${#TEST_FILES[@]} -eq 0 ]]; then
  echo "No test files found under $SCRIPTS_DIR" >&2
  exit 1
fi

# Run each file, keeping its output so a failure can be read in place.
for test_file in "${TEST_FILES[@]}"; do
  name="$(basename "$test_file")"
  COUNT=$((COUNT + 1))
  echo "--- $name"
  if bash "$test_file"; then
    echo "pass: $name"
  else
    echo "fail: $name"
    FAILED+=("$name")
  fi
done

# Summary: name every failed file so it can be rerun on its own.
echo
if [[ ${#FAILED[@]} -gt 0 ]]; then
  echo "${#FAILED[@]} of $COUNT test files failed:"
  for name in "${FAILED[@]}"; do
    echo "  $name"
  done
  exit 1
fi

echo "All $COUNT test files passed."
