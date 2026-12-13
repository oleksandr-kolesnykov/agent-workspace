#!/usr/bin/env bash
# env-teardown.sh: the envTeardown that undoes env-setup.sh. Drops the epic's
# test database and empties its Redis index, so the next epic on this slot
# starts clean.
#
# Batch Ralph runs it at clean, in the repo's worktree, with EPIC_NAME,
# EPIC_SLOT and EPIC_WORKTREE set. Safe to run again: a clean that failed part
# way runs it a second time.
#
# The settings must match env-setup.sh. See README.md.
set -euo pipefail

POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-test-db}"
REDIS_CONTAINER="${REDIS_CONTAINER:-test-redis}"
DATABASE_PREFIX="${DATABASE_PREFIX:-app_test_}"
LAST_REDIS_INDEX=15

slot="${EPIC_SLOT:?EPIC_SLOT is not set; batch Ralph sets it}"
database="${DATABASE_PREFIX}${slot}"

# FORCE, because a test run the agent left behind would otherwise hold the
# database open and fail the drop.
docker exec "$POSTGRES_CONTAINER" sh -c 'psql -U "$POSTGRES_USER" -d postgres -tAc "$1"' sh \
  "DROP DATABASE IF EXISTS \"$database\" WITH (FORCE)" > /dev/null

# A slot past the last index never got one from env-setup.sh.
if [[ "$slot" -le "$LAST_REDIS_INDEX" ]]; then
  docker exec "$REDIS_CONTAINER" redis-cli -n "$slot" FLUSHDB > /dev/null
fi
