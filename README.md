# agent-workspace

A setup that lets Claude Code build whole features across several repos, while you plan and review.

When a product is split across repos (say an API, a web app and a mobile app), an agent opened in one of them cannot see the others. It guesses what the other side expects, and you write the same instructions for it in every repo. This template is one more repo that wraps yours and holds everything the agent needs. You point it at your repos and get four things:

1. **The agent sees all of your code at once.** Your repos are cloned into a `repos/` folder inside this one. A Claude Code session started here can read and change all of them, and the agent's instructions are written once.
2. **A fixed path from an idea to a pull request.** Commands in Claude Code interview you about a feature, write a spec and split it into small tickets. A script called Ralph then builds the tickets one by one, each in a new session, and opens one pull request per repo. The commands are [Matt Pocock's skills](https://github.com/mattpocock/skills) with a few changes.
3. **Coding standards that are enforced, not suggested.** A standard that a tool can check becomes a lint rule or a git hook, so breaking it fails the commit. Standards that need judgment go to a second agent, which reviews and fixes each ticket after the first agent has built it.
4. **Several features built at the same time.** Batch Ralph runs one Ralph per feature, each in its own copy of the code (a git worktree). Related features finish together, and you test them as one release.

Why each piece exists, and what it changed on a production SaaS, is in [the article](https://medium.com/@oleks.kolesnykov/one-year-of-agentic-coding-a-production-saas-four-changes-that-mattered-034df529b64a).

## Setup

You need `git`, `jq`, `python3`, [Claude Code](https://docs.claude.com/en/docs/claude-code) and a signed-in GitHub CLI (`gh auth login`), on macOS or Linux.

1. Create your own repo from this template. On this repo's GitHub page, click the green "Use this template" button at the top right, then "Create a new repository". Type a name, pick Private or Public, leave "Include all branches" unticked and click "Create repository". Then clone your new repo.
2. Start Claude Code in the workspace folder and run `/setup-workspace`. It asks for your repos, writes them into `workspace.json`, clones them under `repos/` and fills in `ARCHITECTURE.md`.
3. Run `/setup-guardrails`. It installs a standard set of checks in each repo, one pull request per repo.

## Build a feature

1. `/grill-with-docs` interviews you about the feature and writes down the terms and decisions.
2. `/to-spec` turns the conversation into a spec at `prds/<slug>.md`. Run it in the same session as step 1: it reads that conversation. Every later step starts fresh and reads files.
3. `/to-tickets` breaks the spec into tickets under `.scratch/<slug>/issues/`, each for an agent or for you.
4. Ralph builds the agent tickets one at a time in fresh sessions, each reviewed, into one pull request per repo. Pick a model first: `/model` in a Claude Code session lists the ones your plan includes. Then run Ralph in a terminal, from the workspace folder:
   ```bash
   MODEL="claude-opus-5-5 --effort medium" ./scripts/ralph-once.sh <slug>   # single ticket
   MODEL="claude-opus-5-5 --effort medium" ./scripts/afk-ralph.sh <slug>    # the rest
   ```
   - `<slug>` is the feature's name, the one `/to-spec` gave the spec file. With the spec at `prds/export-csv.md` and the tickets in `.scratch/export-csv/issues/`, the slug is `export-csv`.
   - `MODEL` takes an alias (`opus`, `sonnet`) or a full model ID, and passes on any Claude Code flag you put after it, such as `--effort medium`. Without it, Claude Code's default model runs.
5. `/code-reviewer <pull request URL>` walks you through its findings before you merge.
6. `/retro` proposes improvements to the rules and checks.

The flow creates its own files as it goes. `GLOSSARY.md` (the project's terms, one meaning each, so you and the agent use the same words) and `docs/adr/` (the decisions and why) appear the first time `/grill-with-docs` settles a term or a decision.

`repos/` and `.scratch/` (tickets, logs) show as untracked in `git status` and are left out of `.gitignore` on purpose, so that search reaches them. Never stage them: commit with explicit paths, not `git add .` or `git add -A`.

## What Ralph may do

Ralph runs Claude Code without you watching, so know what you hand over before the first run.

- **Permissions.** Each session runs in Claude Code's auto mode (`--permission-mode auto`): it edits files and runs commands without asking you.
- **Your GitHub login.** It commits, pushes to `feat/<slug>` and opens pull requests with your `gh` login. Nothing in the flow merges one.
- **Your local files.** In a batch, the files a repo lists under `copyFiles` in `workspace.json`, such as `.env`, are copied into each worktree, where the agent can read them.
- **The guard.** A hook (`.claude/hooks/guard.py`) blocks the commands an agent must not run: force pushes, deleting a protected branch, `git reset --hard`, skipped git hooks, `git add -A` at the workspace root, and writing or running a migration in a repo that sets `migrationsDir`. It stops habit and obedience, not an agent determined to get round it, so keep branch protection on in GitHub as well.
- **Cost.** Every ticket takes two sessions, one to build and one to review, and `afk-ralph.sh` runs up to 20 tickets by default. That uses a large share of a plan's allowance. When a session hits the usage limit, Ralph waits for the reset and resumes.

## Build several features in parallel

Batch Ralph runs one Ralph loop per feature, each on its own branch and in its own git worktrees under `worktrees/<slug>/`. Take every feature through steps 1 to 3 first, so each has its own spec and tickets. If the features would edit the same files, put that work into a feature of its own and build it first.

```bash
./scripts/afk-ralph.sh export-shared                              # the shared work first, the usual way
MODEL=opus ./scripts/batch-ralph.sh start export-csv export-pdf   # then the others side by side
./scripts/batch-ralph.sh status                                   # one line per feature
./scripts/batch-ralph.sh clean export-csv                         # after its pull requests are merged
```

`status` prints where each feature is and whether it needs you:

```
export-csv: in progress (03-download-button.md, reviewer)
export-pdf: waiting on you
```

A new branch starts from the commit its repo under `repos/` has checked out, so the shared work has to be there when you start the batch. If the features' tests share a database, a cache or a port, give each feature its own with `envSetup` and `envTeardown`: see [`docs/ralph.md`](docs/ralph.md).

## More

- [`docs/ralph.md`](docs/ralph.md): Ralph in detail, human tickets and every batch Ralph command.
- [`docs/where-things-live.md`](docs/where-things-live.md): the three hooks and which checks live where. To switch off the review of chat commits, delete the `"Stop"` entry under `"hooks"` in `.claude/settings.json`.
- [`docs/config-reference.md`](docs/config-reference.md): every `workspace.json` field.
- [`CLAUDE.md`](CLAUDE.md): all 19 skills, each with when to use it.
- [`examples/`](examples/): things to copy and adapt, off by default. House-style rules, a lint kit for TypeScript and ESLint, and a test database per feature for batch Ralph.
- `./scripts/update.sh` pulls every repo.
- `./scripts/dev.sh` starts each repo's dev server with a log at `.scratch/dev/<name>.log`, so the agent can read why a request failed, and `./scripts/down.sh` stops them. Set the repo's `dev` command in `workspace.json` first; a repo without one is skipped.
- `./scripts/test.sh` runs the template's own tests.

## Credits and license

The skills include [Matt Pocock's skills](https://github.com/mattpocock/skills), v1.3.2, some of them modified, with his copyright notice next to them. The loop is [Geoffrey Huntley's Ralph](https://ghuntley.com/ralph/), and the two-script shape (`ralph-once.sh`, `afk-ralph.sh`) follows [Matt Pocock's Ralph tutorial](https://www.aihero.dev/getting-started-with-ralph).

MIT. See [`LICENSE`](LICENSE).
