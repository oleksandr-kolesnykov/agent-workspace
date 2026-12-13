# Ralph

Ralph builds a feature's tickets one at a time, each in a fresh session. Run it in a terminal, from the workspace folder. A feature's slug names its spec, `prds/<slug>.md`, and its ticket folder, `.scratch/<slug>/issues/`.

```bash
# Check a slug's tickets without starting anything. Every runner does this first.
./scripts/ticket-lint.sh .scratch/<slug>/issues

# One iteration: the next ticket, built and reviewed. Watch it.
./scripts/ralph-once.sh <slug>

# The loop, capped at 20 iterations (the default). Use it after one good ralph-once run.
./scripts/afk-ralph.sh <slug> 20
```

## One iteration

`ralph-once.sh` picks the lowest-numbered `ready-for-agent` ticket whose blockers are `done` or `wontfix`, then runs two fresh sessions in the ticket's repo. The `implementer` agent builds it to green with the repo's `verify` and `test` commands from `workspace.json`, pushes to `feat/<slug>`, and opens or updates the draft pull request `Feature: <slug>`. The `reviewer` agent reads the commits, fixes what it finds in `review:` commits, and writes `.scratch/<slug>/reviews/<ticket>.md`. The runner then pushes, adds that review to the pull request's "Automated review" section, and sets the ticket to `done` once every acceptance box is ticked. Each stage's log is at `.scratch/<slug>/logs/<ticket>-<stage>.log`.

When no ticket is left, the runner marks each of the feature's pull requests ready for review and waits for its checks. Red checks turn the pull request back into a draft and become a new ticket for the next iteration.

A stage that hits the usage limit is not lost: the runner waits for the reset and resumes the same session.

## The loop

`afk-ralph.sh` calls `ralph-once.sh` until every ticket is `done` or `wontfix`, or the cap is reached. It stops early on a `blocked-by-agent` ticket, which an agent or the runner gave up on, and when an iteration leaves the same ticket next. Read the ticket's Comments, fix the cause and set it back to `ready-for-agent` to go on.

## Human tickets

A ticket with `Status: ready-for-human`, `blocked`, `needs-info` or `needs-triage` waits for you. Ralph skips it and runs every other ticket, holding back only those that name it under Blocked by. When a repo sets `migrationsDir`, `/to-tickets` splits a schema change into three tickets and the migration ticket is yours. Status values are in `docs/agents/triage-labels.md`, the ticket format in `docs/agents/issue-tracker.md`.

## The model

Set `MODEL` to any Claude model ID. Nothing is pinned, so without it Claude Code's default runs. `ralph-once.sh`, `afk-ralph.sh` and `batch-ralph.sh` all read it.

```bash
MODEL=<model-id> ./scripts/afk-ralph.sh <slug> 20
```

## Batch Ralph

`batch-ralph.sh` runs several slugs side by side, one `afk-ralph` process each. Every slug gets its own worktree per repo at `worktrees/<slug>/repos/<name>` on `feat/<slug>`, with the repo's `copyFiles` copied in and its `install` run.

```bash
./scripts/batch-ralph.sh start <slug> [<slug>]...
./scripts/batch-ralph.sh status
./scripts/batch-ralph.sh rerun <slug>
./scripts/batch-ralph.sh stop <slug>
./scripts/batch-ralph.sh clean <slug>
```

- `start` lints each slug's tickets, builds its worktrees and launches its loop. A slug that fails the lint is not launched; the others still start.
- `status` prints one line per slug: `done`, `in progress`, `stopped`, `waiting on you` or `blocked`, with the current ticket and stage.
- `rerun` starts one slug again and finishes a worktree set that a failed start left part way.
- `stop` ends one slug's agent and everything it started, and keeps its worktrees.
- `clean` removes one slug's worktrees. It refuses a running agent and uncommitted work, and keeps the `feat/<slug>` branches.

A slug's output goes to `worktrees/<slug>/.batch-ralph/afk-ralph.log`. A ticket with `Repo: workspace` does not run in a batch: run that slug with `ralph-once.sh` or `afk-ralph.sh`.

With `envSetup` and `envTeardown` empty, every slug shares each repo's own test setup, so two slugs whose tests use the same database, cache or port can overwrite each other's data or fail to start. Set the two commands to give each slug its own: they run in the repo's worktree when a slug starts and when it is cleaned, with `EPIC_NAME`, `EPIC_SLOT` (a number from 1) and `EPIC_WORKTREE` set. `examples/batch-env-postgres-redis/` does this for Postgres and Redis.

`./scripts/manual-worktree.sh <slug>` builds the same worktree set and launches nothing, for working a slug by hand. `batch-ralph.sh clean` removes it.
