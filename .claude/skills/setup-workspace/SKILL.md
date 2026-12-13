---
name: setup-workspace
description: Set up the workspace - list your repos in workspace.json, clone them, and fill in ARCHITECTURE.md. Runs only when typed.
disable-model-invocation: true
---

You take a fresh copy of this template to a working workspace: the user's repos listed in `workspace.json`, cloned under `repos/`, and mapped in `ARCHITECTURE.md`. Ask one question per turn, each with your recommended answer.

A **rerun** is a run where `workspace.json` already lists the user's own repos, not the `your-org` placeholders the template ships with. On a rerun the user is adding repos: keep every existing entry and field as it is.

## Steps

### 1. List the repos

Ask the user for the git URL of each repo the workspace should hold. Give each one a `name`: the last segment of its URL without `.git`, unless the user picks another. The name becomes the folder under `repos/` and the value a ticket's `Repo:` line uses.

Write one entry per repo into `workspace.json` with `name` and `url`, replacing the `your-org` placeholders. Add `baseBranch` only for a repo whose pull requests go somewhere other than its default branch.

Then ask, for each repo, whether it has database migrations and in which folder. For a repo that has them, add `migrationsDir` with that path, relative to the repo: without it nothing stops an agent from writing or running a migration, and `/to-tickets` does not hand the migration ticket to the user. Recommend the folder you find in the repo once it is cloned (ask again after step 2 if the repo is not there yet).

Every other field is set later, by `/setup-guardrails` or by the user from `docs/config-reference.md`.

Done when `./scripts/config.sh check` exits 0, the user has confirmed the list of names, and every repo with migrations has its `migrationsDir`.

### 2. Clone

Run `./scripts/setup.sh`. It checks the tools and clones every listed repo that is not there yet.

- When it names missing tools, relay the list and wait for the user to install them, then run it again.
- When a clone fails, the cause is the URL or the user's git access to it: show the error, fix the entry or wait for the user, then run it again.

Done when `./scripts/setup.sh` exits 0.

### 3. Map the system

Follow the prompt in the comment at the top of `ARCHITECTURE.md`. On a rerun that comment is gone: add a Components row for each new repo and update the other three sections where the new repo changes them.

Done when Components has one row per repo in `workspace.json` and the template comment is deleted.

### 4. Offer the skills refresh

15 of the skills here are pinned copies from `mattpocock/skills`, tested with this template. Ask once whether to refresh them from upstream, and recommend keeping the pinned copies: the template was tested with them, and newer ones can change under the flow.

On a yes, follow "Refresh the unforked skills" in `docs/agents/config.md`. On a no, change nothing.

Done when the user has answered and, on a yes, the refresh section's own check passes.

## Finish

Leave every change uncommitted. Report the repos cloned, then tell the user to:

1. Review and commit `workspace.json` and `ARCHITECTURE.md`, plus `.claude/skills/` and `skills-lock.json` after a refresh.
2. Run `/setup-guardrails` to install the standard checks in each repo.
3. Run `/grill-with-docs` on the first feature.
