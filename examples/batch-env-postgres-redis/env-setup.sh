#!/usr/bin/env bash
# env-setup.sh: an envSetup for a repo whose tests use Postgres and Redis in
# Docker containers. Gives one batch Ralph epic its own test database and its
# own Redis index, and writes both into the worktree's env file, so two epics
# run their tests at the same time without touching each other's data.
#
# Batch Ralph runs it in the repo's worktree with EPIC_NAME, EPIC_SLOT and
# EPIC_WORKTREE set. The slot becomes the database name and the Redis index.
# Safe to run again: an existing database and a value already right are kept.
#
# Adjust the settings below to your stack. See README.md.
set -euo pipefail

# The containers your tests already use.
POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-test-db}"
REDIS_CONTAINER="${REDIS_CONTAINER:-test-redis}"
# Each epic's database is this prefix and its slot. Keep "test" in it if your
# test setup refuses other names.
DATABASE_PREFIX="${DATABASE_PREFIX:-app_test_}"
# The env file your tests read, relative to the worktree, and its two keys.
ENV_FILE="${ENV_FILE:-.env}"
DATABASE_KEY="${DATABASE_KEY:-TEST_DB_NAME}"
REDIS_KEY="${REDIS_KEY:-TEST_REDIS_DB}"
# Redis starts with 16 databases, 0 to 15. Index 0 is the main clone's.
LAST_REDIS_INDEX=15

slot="${EPIC_SLOT:?EPIC_SLOT is not set; batch Ralph sets it}"
worktree="${EPIC_WORKTREE:?EPIC_WORKTREE is not set; batch Ralph sets it}"

# Past index 15 two epics would share data, so the start stops with the fix.
if [[ "$slot" -gt "$LAST_REDIS_INDEX" ]]; then
  printf 'env-setup: slot %s has no Redis index (last is %s), clean a finished epic first\n' \
    "$slot" "$LAST_REDIS_INDEX" >&2
  exit 1
fi

database="${DATABASE_PREFIX}${slot}"
env_file="$worktree/$ENV_FILE"

# The container's own superuser, so no credential is read from an env file.
run_sql() {
  docker exec "$POSTGRES_CONTAINER" sh -c 'psql -U "$POSTGRES_USER" -d postgres -tAc "$1"' sh "$1"
}

# Writes one key once. A value already right is not rewritten, because a live
# agent may be reading the file during a second start.
set_env_value() {
  local key="$1" value="$2" rest
  touch "$env_file"
  if [[ "$(grep "^$key=" "$env_file" || true)" == "$key=$value" ]]; then
    return 0
  fi
  rest="$(grep -v "^$key=" "$env_file" || true)"
  printf '%s\n%s=%s\n' "$rest" "$key" "$value" > "$env_file"
}

# Postgres has no CREATE DATABASE IF NOT EXISTS.
if [[ -z "$(run_sql "SELECT 1 FROM pg_database WHERE datname = '$database'")" ]]; then
  run_sql "CREATE DATABASE \"$database\"" > /dev/null
fi
# The index may hold keys a crashed epic left behind.
docker exec "$REDIS_CONTAINER" redis-cli -n "$slot" FLUSHDB > /dev/null

set_env_value "$DATABASE_KEY" "$database"
set_env_value "$REDIS_KEY" "$slot"
