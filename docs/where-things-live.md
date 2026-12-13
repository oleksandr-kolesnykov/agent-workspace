# Where each piece lives

The checks are split in two. What has to hold for every change, whoever makes
it, lives in each component repo. What only an agent needs lives here, in the
workspace.

## In each component repo

The lint rules, the formatter, the type check, the git hooks and the CI job
live in the repo they check. They run for a person who clones that repo alone
and for CI on its pull requests, neither of which ever sees this workspace. A
check that lived only here would hold for the agent and for nobody else.

The repo also keeps the frozen list of existing violations and its one
`verify` command, which runs the checks above. The workspace learns the
command from `workspace.json` and runs it; it does not hold a copy.

## In the workspace

The agent hooks live in `.claude/hooks/` and are switched on in
`.claude/settings.json`. They only make sense for an agent, so a person working
in a component repo never meets them:

- **The guard** blocks commands that go round the repo's checks: skipped git
  hooks, force pushes, deleting a protected branch on the remote,
  `git reset --hard`, changed git hook paths, source files written from the
  shell, and `git add -A` at the workspace root. In a repo that sets
  `migrationsDir` it also blocks changing a migration file and the commands
  that generate or run migrations.
- **Lint on edit** runs the repo's own `formatFile` and `lintFile` on each file
  right after the agent edits it, so the agent fixes what they report in the
  same turn. The commands come from the repo; only the trigger lives here.
- **The stop gate** keeps a chat session from stopping while it has unpushed,
  unreviewed commits, and sends them to the `reviewer` agent first.

## The lint kit

`examples/lint-kit-typescript-eslint/` is one finished repo side for a
TypeScript repo with ESLint: the method-length limit, two layering rules, the
frozen list with its growth check, the git hooks, the pull request job and the
Dependabot file. It is an example to read, not a set of files the workspace
installs.

## How the repo side gets there and grows

`/setup-guardrails` installs the repo side: it proposes the same standard set
for every repo, adapted to its language, installs what you approve on a branch
with one pull request per repo, and writes the repo's commands into
`workspace.json` so the hooks and Ralph use them. `/retro` grows it afterwards:
it reads a session and proposes, in order of severity, the checks that would
have caught the agent's mistakes and the rules worth adding or removing.

## At a glance

| Piece | Where it lives | What runs it |
| --- | --- | --- |
| Formatter, linter, type check, method-length limit | Each component repo | `verify`, the git hooks and CI |
| Layering rules | Each component repo | The linter, through `verify` |
| Frozen list of existing violations | Each component repo | The linter, and CI checks it only shrinks |
| `verify` and `test` commands | Each component repo, named in `workspace.json` | You, the git hooks, CI, and Ralph's agents |
| Git hooks | Each component repo | git, on commit and push |
| CI job | Each component repo | GitHub Actions, on pull requests that are not drafts |
| Dependabot | Each component repo | GitHub, weekly |
| The guard | `.claude/hooks/guard.py` | Claude Code, before each tool call |
| Lint on edit | `.claude/hooks/post-edit.py` | Claude Code, after each edit |
| The stop gate | `.claude/hooks/stop-gate.py` | Claude Code, when a chat session stops |
| The lint kit | `examples/lint-kit-typescript-eslint/` | Nothing: an example for `/setup-guardrails` to follow |
| Installing the repo side | `.claude/skills/setup-guardrails/` | You, once, as `/setup-guardrails` |
| Growing it | `.claude/skills/retro/` | You, after a session, as `/retro` |
