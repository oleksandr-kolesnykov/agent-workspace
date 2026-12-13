---
name: to-tickets
description: Break a plan, spec, or the current conversation into a set of tracer-bullet tickets, each declaring its blocking edges, published to the configured tracker (edges as text in one file per ticket locally, or native blocking links on a real tracker).
disable-model-invocation: true
---

# To Tickets

Break a plan, spec, or conversation into a set of **tickets**: tracer-bullet vertical slices, each declaring the tickets that **block** it.

The issue tracker and triage label vocabulary should have been provided to you. If not, tell the user to run `/setup-matt-pocock-skills`.

## Process

### 1. Gather context

Work from whatever is already in the conversation context. If the user passes a reference (a spec path, an issue number or URL) as an argument, fetch it and read its full body and comments.

### 2. Explore the codebase (optional)

If you have not already explored the codebase, do so to understand the current state of the code. Ticket titles and descriptions should use the project's domain glossary vocabulary, and respect ADRs in the area you're touching.

Look for opportunities to prefactor the code to make the implementation easier. "Make the change easy, then make the easy change."

### 3. Draft vertical slices

Break the work into **tracer bullet** tickets.

Slices may be 'HITL' or 'AFK'. HITL slices require human interaction, such as an architectural decision or a design review. AFK slices can be implemented and merged without human interaction. Prefer AFK over HITL where possible.

<vertical-slice-rules>

- Each slice cuts a narrow but COMPLETE path through every layer (schema, API, UI, tests): vertical, NOT a horizontal slice of one layer
- A completed slice is demoable or verifiable on its own
- Each slice is sized to fit in a single fresh context window
- Any prefactoring should be done first

</vertical-slice-rules>

Give each ticket its **blocking edges**: the other tickets that must complete before it can start. A ticket with no blockers can start immediately.

**Wide refactors are the exception to vertical slicing.** A **wide refactor** is one mechanical change (rename a column, retype a shared symbol) whose **blast radius** fans across the whole codebase, so a single edit breaks thousands of call sites at once and no vertical slice can land green. Don't force it into a tracer bullet; sequence it as **expand–contract**. First expand: add the new form beside the old so nothing breaks. Then migrate the call sites over in batches sized by blast radius (per package, per directory), each batch its own ticket blocked by the expand, keeping CI green batch to batch because the old form still exists. Finally contract: delete the old form once no caller remains, in a ticket blocked by every migrate batch. When even the batches can't stay green alone, keep the sequence but let them share an integration branch that all block a final integrate-and-verify ticket; green is promised only there.

<schema-change-split>
The split is on for a ticket whose repo sets `migrationsDir` in `workspace.json`, and off for every other repo. A repo without `migrationsDir` has no migrations the agent must leave alone, so its schema changes stay ordinary vertical slices with no `-a`/`-b`/`-c` trio.

When a slice requires a **schema change** (new or changed entities, dropped columns, index changes) in a repo with `migrationsDir`, do **not** bundle migration creation, migration execution, and tests into one issue. Split into three linked issues instead:

| Phase | Suffix | Type | Status | Scope |
| ----- | ------ | ---- | ------ | ----- |
| **A: Entities & app code** | `-a` | AFK | `ready-for-agent` | Entity definitions and the application code that uses them. **No migration files. No tests.** |
| **B: Migration** | `-b` | HITL | `ready-for-human` | Maintainer creates the migration, reviews it, and runs it. |
| **C: Tests & finalize** | `-c` | AFK | `ready-for-agent` | Run the repo's tests and build, fix fallout, complete acceptance criteria. Blocked until phase B is done. |

Naming: `<NN>-<slug>-a-entities.md`, `<NN>-<slug>-b-migration.md`, `<NN>-<slug>-c-tests.md` (same `<NN>` groups the trio).

Phase A is intentionally **not** demoable until the migration runs; that is expected, not a slice defect.

After the maintainer completes phase B, they flip phase C to `ready-for-agent` (it may have been published blocked from the start).

Slices with **no** schema change, and schema changes in a repo without `migrationsDir`, stay single-issue vertical slices as usual.
</schema-change-split>

### 4. Quiz the user

Present the proposed breakdown as a numbered list. For each ticket, show:

- **Title**: short descriptive name
- **Type**: HITL / AFK (when relevant)
- **Repo**: one repo `name` from `workspace.json`, or `workspace` for this workspace repo itself. One per ticket: a slice that spans two repos is one ticket per repo, the repo that provides the contract first
- **Blocked by**: which other tickets (if any) must complete first
- **What it delivers**: the end-to-end behaviour this ticket makes work

Ask the user:

- Does the granularity feel right? (too coarse / too fine)
- Are the blocking edges correct: does each ticket only depend on tickets that genuinely gate it?
- Should any tickets be merged or split further?
- Are the correct slices marked as HITL and AFK?
- Does any slice change the schema of a repo with `migrationsDir`? If yes, is the 3-phase split (entities → migration → tests) applied?

Iterate until the user approves the breakdown.

### 5. Publish the tickets to the configured tracker

Publish the approved tickets. **How** depends on the tracker `/setup-matt-pocock-skills` configured; the tickets are the same either way, only the shape of the blocking edges changes:

- **Local files** → write one file per ticket under `.scratch/<feature-slug>/issues/<NN>-<slug>.md`, numbered from `01` in dependency order (blockers first). Each file's "Blocked by" lists what it depends on as `NN - Title`, comma-separated. Use the per-ticket file template below: one ticket per file, never a single combined file. The ticket lint (`scripts/ticket-lint.sh`) runs before Ralph and rejects a ticket without a plain `Status:` line, a `Repo:` line, a "Blocked by" line, Verification or an acceptance checkbox, so every template below carries all five.
- **A real issue tracker (GitHub, Linear, …)** → publish one issue per ticket in dependency order (blockers first) so each ticket's blocking edges can reference real identifiers. Use the platform's native blocking relationship where it has one; otherwise set each ticket's "Blocked by" to the blocking issues. If the source was an existing issue, make each ticket its sub-issue (tracker doc's operation).

Publish with the triage `Status:` matching slice type: AFK slices → `ready-for-agent`, HITL slices → `ready-for-human`. Schema phase C may be published as `ready-for-agent` with a blocker note, or left `needs-triage` until phase B completes; prefer publishing blocked with `Blocked by` set so dependencies are visible.

Work the **frontier**: any ticket whose blockers are all done. For a purely linear chain that means top to bottom.

Do NOT close or modify any parent issue.

<local-ticket-template>

# <NN>: <Ticket title>

Status: ready-for-agent

Repo: <a repo name from workspace.json> | workspace (exactly one)

**What to build:** the end-to-end behaviour this ticket makes work, from the user's perspective, not a layer-by-layer implementation list.

**Blocked by:** the tickets that gate this one as `NN - Title`, comma-separated, or "None (can start immediately)".

**Verification:** Run tests | Skip tests | None (see skill Verification guidance).

- [ ] Acceptance criterion 1
- [ ] Acceptance criterion 2

</local-ticket-template>

<issue-template>
Status: ready-for-agent

Repo: <a repo name from workspace.json> | workspace (exactly one)

## Parent

A reference to the parent issue on the tracker (if the source was an existing issue, otherwise omit this section).

## What to build

The end-to-end behaviour this ticket makes work, from the user's perspective, not layer-by-layer implementation.

## Verification

How the implementer should verify this slice. Pick one:

- **Run tests**: list the targeted test files, groups or build commands (default for normal AFK slices).
- **Skip tests**: phase A of a schema split; note which `-c` issue owns verification.
- **None**: phase B migration; maintainer confirms migration applied successfully.

## Acceptance criteria

- [ ] Criterion 1
- [ ] Criterion 2

**Blocked by:** each blocking ticket as `NN - Title`, comma-separated, or "None (can start immediately)". Omit this line when blockers were set as native edges.

</issue-template>

In either form, avoid specific file paths or code snippets: they go stale fast. Exception: if a prototype produced a snippet that encodes a decision more precisely than prose can (state machine, reducer, schema, type shape), inline it and note briefly that it came from a prototype. Trim to the decision-rich parts, not a working demo, just the important bits.

<schema-phase-templates>
Phase A (`-a`, `ready-for-agent`), include in acceptance criteria:

- [ ] Entity and application code changes complete
- [ ] No migration files created or edited
- [ ] Tests not run (deferred to `<NN>-<slug>-c-tests`)

**Verification:** Skip tests

Phase B (`-b`, `ready-for-human`), include in acceptance criteria:

- [ ] Migration created by the maintainer from the entity changes
- [ ] Migration reviewed by the maintainer
- [ ] Migration run by the maintainer against the target environment
- [ ] Phase C issue flipped to `ready-for-agent`

**Verification:** None

Phase C (`-c`, `ready-for-agent`, blocked by `-b`), include in acceptance criteria:

- [ ] The repo's targeted tests and build pass
- [ ] Any post-migration fallout fixed
- [ ] All functional acceptance criteria from the original slice met

**Verification:** Run tests (name the test files or groups)
</schema-phase-templates>
