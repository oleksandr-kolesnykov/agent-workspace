# Agent configuration

Claude Code is the only agent. This workspace owns the rules, skills, agents
and shared context for every repo in `workspace.json`, so a git clone gets the
full setup. All config sits at the workspace root; the agent always works from
the workspace with every repo in view.

## Layout

Everything below is tracked and canonical. Edit it directly: there is no
generated mirror and no sync step.

| Path | Purpose |
| --- | --- |
| `CLAUDE.md` | Root instructions: workspace context and the skill table |
| `workspace.json` | The repos, their commands and the protected branches. Every field is in `docs/config-reference.md` |
| `.claude/rules/*.md` | Rules. No frontmatter: loaded every session. `paths:` frontmatter: loaded when a matching file is read |
| `docs/agents/review-standards.md` | Reviewer tier: the judgment text only a review needs. Read by `code-reviewer` and the `reviewer` agent, not loaded as a rule |
| `.claude/skills/<name>/SKILL.md` | The 19 skills: 15 from the matt-pocock bundle, plus `setup-workspace`, `setup-guardrails`, `code-reviewer` and `git-workflow` |
| `.claude/agents/*.md` | Subagents, one file each. `implementer` builds one ticket to green and opens or updates the PR. `reviewer` reviews a commit range, fixes what it finds and writes a review file |
| `.claude/settings.json` | Shared permissions and hooks |
| `.claude/hooks/guard.py` | Blocks staging everything at the root (`git add -A`, `git add .`, `git add *`; the same command run inside a component repo passes), skipped hooks, force pushes (any force push to a branch in `protectedBranches`), deleting a branch in `protectedBranches` on the remote, hard resets, husky bypass and changed git hook paths, and shell writes to source files. Long flags count in any abbreviation git accepts, such as `--no-verif`. In a repo that sets `migrationsDir`, it also blocks creating, changing or removing a file under that folder, with Edit, Write or the shell (`cp`, `mv`, `rm`, `touch`, `tee`, a redirection), and the commands that generate or run migrations, listed in `MIGRATION_COMMANDS` at the top of the file. Also notes each commit-making git command for the Stop gate. Tested by `scripts/guard.test.sh` |
| `.claude/hooks/session_commits.py` | Shared by the two hooks around it: records which unpushed commits a session's own commands made, so the Stop gate reviews only those |
| `.claude/hooks/post-edit.py` | After an edit to a file under `repos/<name>/` or its worktree that matches the repo's `lintGlob` in `workspace.json`, runs the repo's `formatFile` then `lintFile` on it from the repo root, and returns any errors as additional context. Does nothing for a repo with neither command. Tested by `scripts/post-edit.test.sh` |
| `.claude/hooks/stop-gate.py` | Blocks an interactive session from stopping while a component checkout or worktree holds unpushed source commits of that session with no `reviewer` marker, naming the range and files. Commits from another chat, a terminal or a Ralph run do not count. Off inside Ralph stages, never reads workspace commits, and gives up after two blocks per session. Tested by `scripts/stop-gate.test.sh` |
| `skills-lock.json` | Upstream hashes for the matt-pocock bundle |
| `ARCHITECTURE.md` | System map: components, data flow, key entities, decisions |

`.claude/settings.local.json` is the only gitignored file under `.claude/`. Keep
personal settings there.

Do not keep copies of these skills in `~/.claude/skills/`: a personal skill wins
over a project skill of the same name, so the tracked version would silently stop
loading.

## Add a rule

1. Create `.claude/rules/<name>.md`. The name starts with the repo it covers (`backend-`, `frontend-`) unless it applies everywhere.
2. For a rule scoped to part of the tree, start the file with path frontmatter. Leave the frontmatter out only if every session needs the rule.

   ```markdown
   ---
   paths:
     - "**/repos/backend/**"
   ---
   ```

   The leading `**/` matches the main checkout and the worktrees under `worktrees/<slug>/`. A deny rule in `settings.json` needs `/**/` instead: without the leading slash it resolves from the shell's current directory, so a `cd` in the session switches it off.

3. Commit. The next session picks it up.

Rules are the implementer tier: keep them short, because every line loads into the sessions they match. A standard a tool can check goes in lint with one sentence pointing at `verify`; judgment only a review needs goes in `docs/agents/review-standards.md`.

## Add a skill

1. Create `.claude/skills/<name>/SKILL.md` with `name` and `description` frontmatter. `name` matches the folder. Claude Code only finds skills one level down, so do not nest them.
2. Add `disable-model-invocation: true` if it must run only when typed. A manual-only skill stays in the slash menu but leaves the model's own skill list, so count the folder rather than that list.
3. Add a row to the skill table in `CLAUDE.md`. `/writing-for-agents` covers how to write it.

Do not name a skill after a built-in command: it would shadow the built-in.

## Add an agent

1. Create `.claude/agents/<name>.md` with `name` and `description` frontmatter, plus `tools` if it should be constrained. The body is the agent's system prompt.
2. Commit. The next session can launch it.

Rule of thumb: always know it, rule; follow a process when asked, skill; separate specialist with its own context, agent.

## Chat defaults

Interactive replies follow `examples/rules/chat-response-style.md` once you copy it into `.claude/rules/` (it is off by default): simple Q gets 1–3 sentences; otherwise 1–2 short paragraphs or ≤5 bullets for lists; depth only when asked. Long artifacts stay in files (PRDs, plans, issues), not chat walls. A manual task runs as guided steps, one per turn, and every question carries a recommended answer. `.claude/rules/change-scope.md` lists the files and waits before a wide edit.

The interactive review is the exception to short replies: after its report, `/code-reviewer` always walks findings one at a time, whatever their count, and fixes nothing until you approve the confirmed list.

## Matt-pocock bundle upgrades

15 of the skills in `.claude/skills/` come from `mattpocock/skills`. Upstream's `code-review` stays out on purpose: its spec audit and smells live in `docs/agents/review-standards.md`, so leave it out of every upgrade.

**Installed:** release v1.3.2, commit `d1478fcb140db0b93c0c8df17bcfd311844749d0`. This commit is the merge base for the next upgrade.

**Local forks (never overwrite these, and never run `npx skills update` on them):**

- `to-spec`: publishes to `prds/<slug>.md` per `prds/TEMPLATE.md` with `Status: draft`, and the assumptions steps (process steps 3 to 5): it lists every decision the user did not state and every claim the code contradicts, and waits for a yes or no on each before it saves.
- `to-tickets`: HITL and AFK slice types, the 3-phase schema split for a repo that sets `migrationsDir` in `workspace.json`, Verification field, Status-by-slice-type publish rule, the schema phase templates, a Repo line naming a repo from `workspace.json` or `workspace`, and templates that carry what `scripts/ticket-lint.sh` reads (plain `Status:`, `Repo:`, an inline Blocked by line).
- `wayfinder`: the Research rule (run the research ticket instead of asking the user) and the Grilling rule (preference and intent only).
- `grilling`: one question per turn with confirmation before advancing, in `SKILL.md` and `agents/openai.yaml`. Upstream's numbered rounds stay out.

The other 11 skills match upstream. `skills-lock.json` records upstream's names and hashes, so the four forks do not hash to their lock entries.

### Refresh the unforked skills

One command, run from the workspace root, replaces the 11 unforked skills with upstream's current copies and updates their entries in `skills-lock.json`. It needs Node for `npx`. `/setup-workspace` offers it as an optional step.

```bash
npx --yes skills add mattpocock/skills --agent claude-code --copy -y --skill codebase-design diagnosing-bugs domain-modeling grill-with-docs improve-codebase-architecture prototype research retro setup-matt-pocock-skills wait-what writing-for-agents
```

Name exactly these 11. The four forks stay out: the installer would overwrite them, and `scripts/ticket-lint.sh` reads the ticket format the `to-tickets` fork writes.

It fetches upstream's default branch, not a tag, so the result is newer than anything this template was tested with. Check it with `git status --short .claude/skills skills-lock.json`: every changed path sits in one of the 11 folders or is the lock file. A skill upstream has renamed or removed keeps its pinned copy. Read `git diff .claude/skills` before you commit: a skill is instructions your agents will follow, so a change upstream is a change to what they do. To go back, `git restore .claude/skills skills-lock.json`.

### Upgrade the forks

1. Refresh the unforked skills, above.
2. Get upstream's copies of the four forks by running the installer in an empty scratch project, never in this repo, where it would overwrite them:

   ```bash
   git init && npx --yes skills add mattpocock/skills --agent claude-code --copy -y --skill to-spec to-tickets wayfinder grilling
   ```

3. Three-way merge each fork: `git merge-file <ours> <base> <theirs>`, where base is the commit recorded above and theirs is the installer's copy. Take upstream's wording outside our customizations, and replace any em dash in the blocks we re-apply.
4. Record the new release and commit under **Installed** above.

Do not use the Claude plugin (it updates itself and cannot hold local edits) or `/setup-matt-pocock-skills` (it only configures the tracker, labels and domain docs).
