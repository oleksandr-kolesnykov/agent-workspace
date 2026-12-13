---
name: setup-guardrails
description: Install the standard set of checks in every repo in workspace.json, one pull request per repo. Runs only when typed.
disable-model-invocation: true
---

Run once after `./scripts/setup.sh`. For every repo in `workspace.json`, you propose the **standard set** adapted to the repo's stack, wait for the user's approval, install what was approved on a branch, open one pull request, and record the repo's check commands in the config. The goal: rules that a tool can check stop living in prompts and start failing builds.

The reference build is the lint kit in `examples/lint-kit-typescript-eslint/`. Read its `README.md` and files before the first proposal: it is what each item looks like for TypeScript with ESLint. For any other stack, build the same thing with that stack's tools.

## The standard set

The set is fixed: every repo gets these eight items, adapted to its language. You choose how to build each item, never which items exist.

1. **Formatter and linter**, with warnings treated as errors.
2. **A 50-line method limit**, tests left out.
3. **A type check**, where the language has one. Otherwise mark the item "not applicable" and say why.
4. **A frozen list** of existing violations that may only shrink, so a new rule is an error from day one without a cleanup pull request. Where the linter has no frozen-list feature, use per-line ignore comments on today's violations plus a check, run by `verify` and CI, that fails when their count grows over the base branch.
5. **One `verify` command** that runs items 1 to 4.
6. **Git hooks**: lint the staged files on commit; `verify` and the unit tests on push.
7. **A CI job on the pull request** that repeats the checks and skips draft pull requests.
8. **Dependabot**: weekly, one grouped pull request per ecosystem, a 7-day cooldown, major versions left to the human, and the same for GitHub Actions.

An item the repo already has is **kept** and reported, never replaced, even when it differs from the kit. A partial item (a linter without warnings-as-errors, CI that runs on drafts) is kept and the missing part is proposed as a change to it.

Wire in the repo's existing test command. Write no tests.

## Sources

Read exactly two kinds of source, both from files:

- **Written rules**: the repo's agent instruction files (`CLAUDE.md`, `AGENTS.md`), editor rules, `CONTRIBUTING`, and the workspace's own `CLAUDE.md` and `.claude/rules/`.
- **Existing configs**: linter, formatter, type checker, package scripts, git hooks, CI workflows and Dependabot files.

Chat history is out of scope as a source.

## Shipped skills

The skills that ship with the template are the folders under `.claude/skills/` in the workspace repo's first commit (`git ls-tree --name-only $(git rev-list --max-parents=0 HEAD) .claude/skills/`). Leave them exactly as they are, including this one, and keep every skill whether it was used or not. Your edits go only to the user's own rule files and skills.

## Steps

Work through the repos one at a time, in config order. Finish a repo, through step 6, before starting the next.

### 1. Survey

In `repos/<name>/`, read every source above and note per item of the standard set whether the repo has it, has part of it, or lacks it. Note the language, package manager and test command.

From the written rules, list each rule a tool can check (a naming pattern, an import ban, a size limit, a forbidden call), with its file and line.

Done when every one of the eight items has a status and every written rule is marked checkable or not.

### 2. Ask about layers

Ask the user which layers the repo has (for example: controllers, services, repositories, utils) and which may not import which. Offer the lint kit's two layering rules as the example: no database query outside a repository, no util that imports a service. If the user names no layers, propose no layering rules. Layering rules come only from the user's answer.

Done when the user has answered.

### 3. Propose and wait

Show one proposal for this repo, then wait. Write nothing before the user answers. It lists:

- **The eight items**, each as *kept* (what the repo already has), *change* (the missing part of a kept item) or *add* (the tool and files you will add), or *not applicable* with the reason.
- **Rule conversions**, one per checkable written rule and one per approved layering rule. Each conversion is a single proposal with two parts in this order: first the lint rule that enforces it, written and passing; then the deletion of the written line, replaced by one short line naming what lint now enforces (for example: "Lint enforces the import bans; run `verify`.").
- **Empty files**: any of the user's rule files or skills that the conversions would leave empty, proposed for deletion.
- **Config values**: the `verify`, `test`, `formatFile`, `lintFile` and `lintGlob` values you will write (see step 6).

The user answers yes or no for the repo and may strike any line. A struck item is left out and reported.

Done when the user has approved or declined this repo. A decline moves on to the next repo.

### 4. Install

Create a branch named `guardrails` in the repo, from its `baseBranch` or its default branch. Install the approved items. Then the frozen list: freeze what fails today, so `verify` passes with the new rules on.

For each approved rule conversion, in this order:

1. Add the lint rule, freeze its existing violations into the frozen list, and run `verify`. It passes.
2. Delete the written line and put the one-line replacement in its place. A line in the workspace's own `CLAUDE.md` or `.claude/rules/` covers every repo it names, or every repo when it names none: delete it only after the last of those repos has the check, and in each earlier repo stop at step 1.
3. Delete a file the deletion left empty, if the user approved that.

Done when `verify` exits 0 and every approved conversion has its check in place before its written line is gone.

### 5. Open the pull request

Commit on the branch, push, and open one pull request for the repo against its base branch, following `/git-workflow` for the message and body. The body lists what was added, what was kept, what was struck and each rule converted.

Rule-file edits in the workspace repo itself (its `CLAUDE.md` and `.claude/rules/`) stay in the workspace working tree, not in this pull request.

Done when the repo has one open pull request holding every change made inside it.

### 6. Record the commands

Write the repo's entry in `workspace.json`:

| Field | Value |
| --- | --- |
| `verify` | The repo's full check from item 5 |
| `test` | The repo's existing test command |
| `formatFile` | Formats one file; the hook adds the file's repo-relative path as the last argument and runs it from the repo root |
| `lintFile` | Lints one file the same way, warnings as errors |
| `lintGlob` | The pattern, or list of patterns, of files the two commands above apply to |

Leave `workspace.json` uncommitted. Done when the five fields are set and the file is valid JSON (`jq . workspace.json`).

## Finish

Report per repo: the pull request URL, the items added, the items kept, the items struck, and each rule converted. Then tell the user to review `workspace.json` and the workspace rule edits and commit them themselves.
