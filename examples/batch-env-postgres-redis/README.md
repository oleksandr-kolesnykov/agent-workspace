# Postgres and Redis per epic: an envSetup and envTeardown example

An example for one stack: a repo whose tests run against Postgres and Redis in
local Docker containers. It gives each batch Ralph epic its own test database
and its own Redis index, so two epics run their tests side by side without
reading or deleting each other's data.

| File | What it does |
| --- | --- |
| `env-setup.sh` | Creates the database `app_test_<slot>`, empties Redis index `<slot>`, and writes both into the worktree's `.env` |
| `env-teardown.sh` | Drops that database and empties that index |

## How batch Ralph calls them

`envSetup` runs when an epic starts and `envTeardown` when it is cleaned up.
Each runs in the repo's worktree with three variables set:

| Variable | Value |
| --- | --- |
| `EPIC_NAME` | The epic's slug, for example `sort-by-date` |
| `EPIC_SLOT` | A number from 1, the lowest free one, kept until clean |
| `EPIC_WORKTREE` | The repo's worktree, `worktrees/<slug>/repos/<name>` |

Both scripts use only the slot, so names stay short and predictable.

## Plugging them in

1. Copy both scripts into the repo that owns the containers, for example under
   `scripts/`, and commit them. The worktree is a checkout of that repo, so the
   commands find them there.
2. Point the two fields of that repo in `workspace.json` at them:

   ```json
   {
     "name": "backend",
     "url": "https://github.com/your-org/backend.git",
     "copyFiles": [".env"],
     "envSetup": "./scripts/env-setup.sh",
     "envTeardown": "./scripts/env-teardown.sh"
   }
   ```

   `copyFiles` brings the main clone's `.env` into the worktree first, and the
   setup then writes the epic's own values into that copy.
3. Set the container names, the database prefix and the env keys at the top of
   both scripts, or pass them as variables in the command, for example
   `"envSetup": "POSTGRES_CONTAINER=db ./scripts/env-setup.sh"`.
4. Make your tests read the two keys: the database name from `TEST_DB_NAME` and
   the Redis index from `TEST_REDIS_DB`. Also make sure a test run does not stop
   or remove the shared containers, or one epic's run ends every other's.

## The limit of 15

Redis starts with 16 databases, 0 to 15, and index 0 stays with the main clone.
So at most 15 epics hold a slot at once. The 16th start stops with a message;
clean a finished epic to free its slot. To go further, raise `databases` in the
Redis config and `LAST_REDIS_INDEX` in both scripts.
