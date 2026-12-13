# Issue tracker: Local Markdown

PRDs and issues for this repo live as markdown files, split by durability:

- **PRDs are durable and git-tracked**: `prds/<slug>.md` (active) or `prds/shipped/<slug>.md` (status `shipped`)
- **Issues are ephemeral**: `.scratch/<slug>/issues/`

## Conventions

- The PRD for a feature is `prds/<slug>.md` while active (durable, committed to git). See `prds/TEMPLATE.md` for the format.
- When status is **`shipped`**, move the file to `prds/shipped/<slug>.md` and update cross-links.
- Implementation issues for that feature are `.scratch/<slug>/issues/<NN>-<slug>.md`, numbered from `01`. The `<slug>` matches the PRD's slug.
- **Schema changes** in a repo that sets `migrationsDir` in `workspace.json` use a 3-issue group: `<NN>-<slug>-a-entities.md`, `<NN>-<slug>-b-migration.md`, `<NN>-<slug>-c-tests.md`. A repo without `migrationsDir` keeps them as one ticket. See `to-tickets` skill and `triage-labels.md`.
- **Cross-repo sequencing is provider-first within each slice, not across slices**: tickets stay vertical slices, and the PR of the repo that provides a contract (for example `backend`) merges before the PR of the repo that consumes it (for example `frontend`) for that same slice.
- Triage state is recorded as a `Status:` line near the top of each issue file (see `triage-labels.md` for the role strings)
- Comments and conversation history append to the bottom of each issue file under a `## Comments` heading
- The `reviewer` agent writes one review file per ticket at `.scratch/<slug>/reviews/<NN>-<slug>.md`, named after the ticket file. It sits outside `issues/` because the runners read every `.md` there as a ticket. `.claude/agents/reviewer.md` defines the format.

## Ticket format

Every implementation ticket under `.scratch/<slug>/issues/` carries these. `/to-tickets` emits them.

| Field | Format | Read by |
| ----- | ------ | ------- |
| Status | `Status: ready-for-agent` as a plain line, not bold (see `triage-labels.md`) | Ticket pick, the loop's stops, batch status |
| Repo | `Repo: backend`, under the Status line: exactly one repo `name` from `workspace.json`, or `workspace` | Ralph, which does not infer the repo from the ticket's text |
| Blocked by | `**Blocked by:** 03 - Title, 12 - Title`, or `**Blocked by:** None (can start immediately)` | Ticket pick. A blocker is a number followed by ` - `, so a bare `03` is not one |
| Verification | The inline `**Verification:** Run tests` or a `## Verification` heading | Ralph's verify step |
| Acceptance | At least one `- [ ]` checkbox | Ralph's status flip |

A slice that spans two repos is one ticket per repo, the providing repo's ticket first.

`scripts/ticket-lint.sh <issues-dir>` checks all five on every ticket in a slug, and that each blocker number has a ticket. `ralph-once`, `afk-ralph` and `batch-ralph` run it first and stop on a failure, naming the ticket. It is strict: wayfinder decision tickets carry a `Type:` line instead of these fields and fail it, which is fine because Ralph never runs them.

## When a skill says "publish to the issue tracker"

- For a PRD: create `prds/<slug>.md`.
- For an issue: create a file under `.scratch/<slug>/issues/` (creating the directory if needed).

## When a skill says "fetch the relevant ticket"

Read the file at the referenced path. The user will normally pass the path or the issue number directly.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a file with one **child** file per ticket.

- **Map**: `.scratch/<effort>/map.md` (the Notes / Decisions-so-far / Fog body).
- **Child ticket**: `.scratch/<effort>/issues/NN-<slug>.md`, numbered from `01`, with the question in the body. A `Type:` line records the ticket type (`research`/`prototype`/`grilling`/`task`); a `Status:` line records `claimed`/`resolved`.
- **Blocking**: a `Blocked by: NN, NN` line near the top. A ticket is unblocked when every file it lists is `resolved`.
- **Frontier**: scan `.scratch/<effort>/issues/` for files that are open, unblocked, and unclaimed; first by number wins.
- **Claim**: set `Status: claimed` and save before any work.
- **Resolve**: append the answer under an `## Answer` heading, set `Status: resolved`, then append a context pointer (gist + link) to the map's Decisions-so-far in `map.md`.
