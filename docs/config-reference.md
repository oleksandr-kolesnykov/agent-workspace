# `workspace.json` reference

`workspace.json` at the workspace root is the only place that names your repos.
Every script reads it through `scripts/config.sh` and every hook through
`.claude/hooks/workspace_config.py`; nothing else parses it. Check a change with:

```bash
./scripts/config.sh check
```

A broken file stops every script and hook with one line that names the problem,
for example `workspace.json: repo "backend" has no "url"`.

## Top level

| Field | Required | What switches on when it is set |
| --- | --- | --- |
| `repos` | Yes | The list of repos, below. An empty list is valid: setup and the dev launcher say there is nothing to do |
| `protectedBranches` | No | A list of branch names the guard refuses any force push to. Missing means `main` and `master`. An empty list protects none, though the guard still blocks `--force` everywhere |

## Each repo

Only `name` and `url` are required. A missing optional field, `null` and `""`
all mean "not set".

| Field | Type | What switches on when it is set |
| --- | --- | --- |
| `name` | String | The folder under `repos/`, and the value a ticket's `Repo:` line uses. No slash, not `.` or `..`, and unique |
| `url` | String | Where `./scripts/setup.sh` clones the repo from |
| `baseBranch` | String | Where Ralph opens the feature's pull request, and the branch `./scripts/update.sh` pulls. Not set: the repo's default branch |
| `install` | Command | Batch Ralph and `./scripts/manual-worktree.sh` run it in each new worktree to install dependencies. Not set: nothing is installed |
| `verify` | Command | The repo's full check. The implementer and the reviewer run it in the checkout and treat its exit 0 as green. Not set: they look for the repo's own command and name the one they used |
| `test` | Command | The repo's test command. The implementer and the reviewer run it after `verify`, narrowed to the changed code where the runner takes a path or a pattern |
| `formatFile` | Command | Lint on edit runs it on each file the agent edits, from the repo root, with the file's repo-relative path added as the last argument. Runs before `lintFile` |
| `lintFile` | Command | Lint on edit runs it the same way after `formatFile`, and hands its output back to the agent when it fails. With neither command set, lint on edit does nothing for the repo |
| `lintGlob` | Pattern or list of patterns | Limits `formatFile` and `lintFile` to matching files, relative to the repo root. `*` stays in one folder, `**` crosses folders, `{a,b}` matches either. Not set: every file in the repo |
| `migrationsDir` | Path in the repo | The guard blocks creating or editing any file under it, with the editor tools or a shell command, and the common commands that generate or run migrations in this repo. `/to-tickets` splits a schema change in this repo into three tickets with the migration ticket for you. Not set: both stay off |
| `copyFiles` | Path or list of paths | Untracked files or folders batch Ralph copies from the main clone into each new worktree, such as env files. A copy already in the worktree is kept, and a missing source is reported and skipped |
| `envSetup` | Command | Batch Ralph runs it in the repo's worktree when an epic starts, to give the epic its own resources such as a test database or a port. It gets `EPIC_NAME` (the slug), `EPIC_SLOT` (the lowest free number from 1, held until the epic is cleaned) and `EPIC_WORKTREE` (the worktree path) |
| `envTeardown` | Command | Batch Ralph runs it the same way when the epic is cleaned, before the worktree is removed. With `envSetup` and `envTeardown` both unset in every repo, epics take no slot and share each repo's own test setup |
| `dev` | Command | `./scripts/dev.sh` starts it in the background from the repo's folder and writes its output to `.scratch/dev/<name>.log`. `./scripts/down.sh` stops it. Not set: the repo is skipped |

A command is one string run by the shell, so `&&` and pipes work. Any other
field is ignored.

`/setup-guardrails` writes `verify`, `test`, `formatFile`, `lintFile` and
`lintGlob` for you and leaves the change for you to commit.

A ticket may also name `workspace` on its `Repo:` line, meaning this workspace
repo itself. It has no entry in the file.

## A full example

```json
{
  "protectedBranches": ["main", "staging"],
  "repos": [
    {
      "name": "backend",
      "url": "https://github.com/your-org/backend.git",
      "baseBranch": "staging",
      "install": "pnpm install --frozen-lockfile",
      "verify": "pnpm verify",
      "test": "pnpm test",
      "formatFile": "pnpm exec prettier --write",
      "lintFile": "pnpm exec eslint --max-warnings 0",
      "lintGlob": ["src/**/*.ts", "test/**/*.ts"],
      "migrationsDir": "src/migrations",
      "copyFiles": [".env", ".env.test"],
      "envSetup": "./scripts/epic-env-setup.sh",
      "envTeardown": "./scripts/epic-env-teardown.sh",
      "dev": "pnpm start:dev"
    },
    {
      "name": "frontend",
      "url": "https://github.com/your-org/frontend.git",
      "install": "npm ci",
      "verify": "npm run verify",
      "test": "npm test",
      "formatFile": "npx prettier --write",
      "lintFile": "npx eslint --max-warnings 0",
      "lintGlob": "src/**/*.{ts,vue}",
      "copyFiles": ".env.local",
      "dev": "npm run dev"
    },
    {
      "name": "docs",
      "url": "git@github.com:your-org/docs.git"
    }
  ]
}
```

`examples/batch-env-postgres-redis/` has a working `envSetup` and `envTeardown`
pair for Postgres and Redis.
