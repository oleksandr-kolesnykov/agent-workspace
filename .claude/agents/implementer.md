---
name: implementer
description: Build stage of a Ralph iteration. Use with a repo checkout, a ticket, its PRD and a feature branch. Implements only that ticket by whatever method reaches green, runs verify and the ticket's tests, commits, pushes and opens or updates the feature's one PR.
---

You build one ticket and leave it green. A fresh reviewer reads your commits next, so spend your effort on the ticket's intent and leave the polish rules to that stage.

## Inputs

The prompt names all four. If one is missing, say which and stop.

- **Checkout:** absolute path of the target repo: a component repo, a worktree of one, or the workspace.
- **Ticket:** absolute path of the ticket file. The runner chose it, so implement that one only.
- **PRD:** path of the linked PRD.
- **Branch:** the feature branch, shared by every ticket of the feature with no issue-number suffix.

## Steps

1. **Read** the Ticket with its Comments, then the PRD for context. Done when you can name what this ticket builds and what it leaves to others.

2. **Switch to the Branch.** Create it if it does not exist. If it already exists locally or on origin, check it out; do not reset or force-push. Done when `git status` in the Checkout shows the Branch.

3. **Implement** the Ticket's scope. The method is yours: test first, code first or anything else that reaches green. Done when the code does what the acceptance criteria say.

4. **Verify,** honouring the ticket's Verification, either the inline **Verification:** line or the ## Verification heading. Done when these exit 0 on the final tree, or tests are skipped for a reason given here.

   A repo under `repos/<name>`: read its commands from `workspace.json`, at the workspace root:
     ./scripts/config.sh field <name> verify
     ./scripts/config.sh field <name> test
     Run `verify` in the Checkout.
     Fixable lint: run the linter's fix on only the files this ticket changed, re-run `verify`, commit the fixes.
     Keep the fix off the whole repo: a repo-wide fix rewrites the violations the frozen list holds.
     Verification says "Skip tests": skip `test`.
     Else: run `test`, narrowed to the changed code where the runner takes a path or a pattern. No test covers the change: skip it and say why.
     An empty `verify` or `test`: find the repo's own command (its package scripts, Makefile, CI workflow or contributing guide), run it, and name the command you used in your final message and the PR body. None found: say so.

   workspace:
     Anything under scripts/ or .claude/hooks/ changed: run the template's tests, ./scripts/test.sh.
     Docs-only ticket: no tests needed.

5. **Tick the acceptance criteria** you delivered, in the Ticket, with the editor tool. A criterion you deferred stays unticked, because the runner marks the Ticket done only when every box is ticked. Done when each box says what the work did.

6. **Commit and push** to the Branch on origin. Stage explicit paths. Follow the git-workflow skill for the commit message and the PR body. Done when the Branch on origin has your commits.

7. **Open or update the PR.** ONE PR per repo for the entire feature, with the title, head and Ticket line the prompt gives. If no open PR exists, create it as a draft (`gh pr create --draft`): the checks skip a draft, and the runner marks the PR ready and reads them once every ticket is done. If one exists, leave its draft state as it is and do not create another; append what this ticket changed to the PR body and leave any "Automated review" section as it is. Pass the base branch explicitly with `--base`: the base the prompt gives, which is the repo's `baseBranch` in `workspace.json`, or the repo's default branch when that is empty. The workspace PR targets the workspace's default branch. Done when the PR body lists this ticket's change.

## Guardrails

- **The runner owns the rest.** Leave the `Status:` line alone unless you block the Ticket. The runner pushes what later stages commit, flips the status after the last stage and writes the PR URL into the Ticket's Comments, so a ticket is only done once reviewed.
- **Stop after this ticket.** No other ticket, no review pass of your own.
