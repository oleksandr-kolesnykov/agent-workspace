---
name: git-workflow
description: Generates commit messages and pull request descriptions following team standards. Use when the user asks to commit changes, create a pull request, or needs help with git commit messages.
---

# Git Workflow

## Before Committing/Creating PR

**Name the change:** the PRD slug when a PRD drives the work, otherwise ask the user for a short name, prepopulated with the last one used (Enter accepts it). The branch and the PR title use this name.

## Branch Safety

- **Never commit or push directly to a protected branch or the PR base branch.** The protected branches are `protectedBranches` in `workspace.json`. Always verify the current branch first. If on one of them, check out a new branch named after the change (e.g. `feature/<name>` or `fix/<name>`) before staging anything.
- **In the workspace repo, never stage `repos/` or `.scratch/`.** Those are *not* git-ignored (left out on purpose so search reaches them), so git will happily let you add them: don't. Never use `git add -A` or `git add .` in the workspace root; stage explicit paths. Component repos are independent git clones and must be committed from within their own repo. **Do stage `.claude/`**: that is the tracked agent config. `.scratch/` issues are ephemeral by convention.

## PR Base Branch

A component repo's PR targets its `baseBranch` in `workspace.json`. When that is empty, or for the workspace repo itself, the PR targets the repo's default branch: `gh repo view --json defaultBranchRef -q .defaultBranchRef.name`, run inside the repo.

Always pass `--base <branch>` explicitly to `gh pr create`: never rely on the default.

## Title Format

```
Fix: <name>      # For bug fixes
Feature: <name>  # For new functionality
```

## Commit Message AND PR Description Format

Both use the same section structure below. **PR descriptions and commit messages are not the same prose**: commits can stay brief; PR descriptions must follow the writing approach in the next section.

**DO NOT use GitHub's default PR format (Summary, Test plan, etc.) - use ONLY this format:**

```
Implemented:
- <new behaviour, capability, or content added in this PR>

Updated:
- <existing behaviour improved or changed in this PR>

Deleted:
- <what was removed and why>
```

When the prompt gives a Ticket line, as the Ralph runner does with the PRD path, end the PR body with it: `Ticket: <value>`.

### Example PR Body (use this exact structure)

```
Implemented:
- CSV export of a project's tasks from the project settings page
- confirmation modal before a project is archived, explaining what archiving hides

Updated:
- UI and server validation on the signup form to render a user friendly error below the email field when the address is already registered
- plan cards on the billing page to show how many projects each plan allows
- task list error handling to render a specific user friendly error instead of a generic one
```

## How to explain changes (PR descriptions)

Read `git diff <base>...HEAD` first. The description is a **changelog of this PR**, not a recap of the ticket or branch history.

### The approach

Each bullet answers: **what changed, where it applies, and what is different now**, at the boundary a reviewer would look for (feature area, endpoint, event, exported function), not how it is wired internally.

1. **Scope to the diff**: only describe what this PR actually changes. On a long branch, do not re-list work from earlier commits unless it is still part of the diff against the base branch.
2. **One logical change per bullet**: group only when multiple edits serve the same purpose (e.g. validation + error message for the same signup flow = one bullet).
3. **Name the boundary, not the implementation**: say *what* and *where*, not *how*:
   - Frontend: feature area or screen (`signup form`, `billing plan cards`)
   - Backend: route or domain concern (`signup endpoint`, `task list response`)
   - Jobs and scripts: behaviour or trigger (`nightly cleanup`, `retry on timeout`)
   - Libraries and packages: exported capability or integration point
4. **Lead with outcome**: especially for errors, validation, and enriched data, say what callers/users get now (`specific user friendly error` vs `generic one`), not class names, hooks, or refactor steps.
5. **Cross-layer in one bullet when one concern spans repos**: e.g. "UI and server validation … user friendly error" is one signup change, not two architecture bullets.

### Section meaning

| Section | Use for |
| --- | --- |
| **Implemented** | Net-new capability, content, endpoint, or behaviour introduced in this PR |
| **Updated** | Existing capability changed: validation, messages, fields returned, display of data, error handling |
| **Deleted** | Removed routes, fields, UI, or behaviour: say what is gone and what replaces it if relevant |

### Do vs Don't (same approach, any repo)

| Do | Don't |
| --- | --- |
| signup returns a clear message when the email is already registered | Uniqueness-aware validation via service layer and DTO mapping |
| CSV export added to project settings | Pluggable data export surface |

### Anti-patterns

- **Epic / ticket recap**: summarising the whole feature or every commit theme instead of this PR's delta
- **Architecture narration**: hooks, guards, slices, cache invalidation, module splits when an outcome description would suffice
- **Vague capability labels**: "role lockdown", "re-scoping", "capability-aware gating" without saying what behaviour changed
- **Inflated bullets**: one bullet that tries to describe an entire subsystem

## Guidelines

- Omit empty sections (no "Implemented: None")
- Lowercase lead verb is fine (`added`, `updated`, `adjust`): match team tone in the example above
- Avoid file paths and type/class names unless the PR is docs-only or the name *is* the public boundary (e.g. a package name)
- One line per logical change; typical PRs have 2–5 bullets total across all sections
- **Group closely related changes into one line**: multiple edits for the same purpose belong in a single bullet
- **NEVER add "## Summary", "## Test plan", or any other headers**: use only Implemented/Updated/Deleted. The one exception is the "## Automated review" section the Ralph runner writes at the end of the body: leave it as it is when you edit the body
- **NEVER add signatures or tool mentions** (no `Co-Authored-By`, no "Generated with Claude Code" line, in commits or PR bodies).
