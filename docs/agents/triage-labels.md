# Triage Labels

The skills speak in terms of five canonical triage roles. This file maps those roles to the actual status strings used in this repo's issue tracker.

Since issues live as local markdown (see `issue-tracker.md`), the "label" is a `Status:` line near the top of each issue file.

| Label in mattpocock/skills | Status in our tracker | Meaning                                  |
| -------------------------- | --------------------- | ---------------------------------------- |
| `needs-triage`             | `needs-triage`        | Maintainer needs to evaluate this issue  |
| `needs-info`               | `needs-info`          | Waiting on reporter for more information |
| `ready-for-agent`          | `ready-for-agent`     | Fully specified, ready for an AFK agent  |
| `ready-for-human`          | `ready-for-human`     | Requires human implementation            |
| `wontfix`                  | `wontfix`             | Will not be actioned                     |
| (none)                     | `blocked`             | Waiting on a person or a dependency; set by a person. Ralph skips it and runs other tickets |
| (none)                     | `blocked-by-agent`    | An agent or the Ralph runner gave up on it; set only by them. `afk-ralph` and `batch-ralph` stop the slug until a person sets another status |

When a skill mentions a role (e.g. "apply the AFK-ready triage label"), write the corresponding status string on the issue file's `Status:` line.

Edit the right-hand column to match whatever vocabulary you actually use.

## Schema-change issues (3-phase split)

When `/to-tickets` splits a schema change in a repo that sets `migrationsDir` (see `to-tickets` skill), use these defaults:

| Phase | File suffix | Default `Status:` | Who acts |
| ----- | ----------- | ------------------- | -------- |
| A: entities & app code | `-a-entities` | `ready-for-agent` | AFK agent (Ralph or interactive) |
| B: migration | `-b-migration` | `ready-for-human` | Maintainer: create, review, run |
| C: tests & finalize | `-c-tests` | `ready-for-agent` (blocked until B done) | AFK agent after maintainer flips B → done |

Ralph picks only `ready-for-agent` tickets, so phase B is never autonomously executed. After phase B, the maintainer marks `-b` done and ensures `-c` is unblocked.
