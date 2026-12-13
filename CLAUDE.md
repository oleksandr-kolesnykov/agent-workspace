# CLAUDE.md

This workspace holds the rules, skills and agents for every repo under
`repos/`, so work starts here with all of the code in view. `.claude/` is
tracked and canonical: edit it directly. For the layout and how to add a rule,
skill or agent, see `docs/agents/config.md`.

## System context

Read `ARCHITECTURE.md` for the system map: components, data flow, key entities
and decisions. The repos themselves are listed in `workspace.json`.

## Skills

Skills live in `.claude/skills/<name>/`, 19 in total.

| Skill                           | When to use                                                                                                    |
| ------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `grill-with-docs`               | Start of the feature flow: interview that sharpens a plan and writes glossary terms and ADRs as it goes        |
| `grilling`                      | Stress-test a plan, decision or idea, one question per turn, without writing docs                              |
| `domain-modeling`               | Discuss terminology, edit `GLOSSARY.md`, record or edit an ADR                                                 |
| `to-spec`                       | Turn the conversation into a spec at `prds/<slug>.md`                                                          |
| `to-tickets`                    | Break a spec or plan into tickets under `.scratch/<slug>/issues/`                                              |
| `wayfinder`                     | Map of decision tickets for work too big for one session, then hand off to `/to-spec`                          |
| `research`                      | Investigate a question against primary sources and save the findings as Markdown                               |
| `prototype`                     | Throwaway prototype to answer a design question                                                                |
| `diagnosing-bugs`               | Diagnosis loop for hard bugs and performance regressions                                                       |
| `improve-codebase-architecture` | Scan for deepening opportunities, as an HTML report                                                            |
| `codebase-design`               | Shared vocabulary for designing deep modules and seams                                                         |
| `writing-for-agents`            | Create or edit a skill, or edit this file                                                                      |
| `wait-what`                     | Re-pitch a message that did not land. Runs only when typed                                                     |
| `retro`                         | Retrospective on a session: improve navigation, checks, standards and steering files. Runs only when typed     |
| `setup-matt-pocock-skills`      | Reconfigure the tracker, labels and domain doc layout. Not an installer                                        |
| `setup-workspace`               | List your repos in `workspace.json`, clone them and fill in `ARCHITECTURE.md`. Runs only when typed            |
| `setup-guardrails`              | Install the standard checks in every repo in `workspace.json`, one pull request per repo. Runs only when typed |
| `code-reviewer`                 | Pull request review by URL: findings, breakage across repos, verdict; walks findings one at a time             |
| `git-workflow`                  | Commit messages and pull request descriptions                                                                  |

`to-spec`, `to-tickets`, `wayfinder` and `grilling` are local forks of upstream: upgrades three-way merge them, see `docs/agents/config.md`.

## The flow

`/grill-with-docs`, then `/to-spec`, `/to-tickets`, Ralph, `/code-reviewer` and `/retro`. Use `/wayfinder` first only when the work spans several sessions and the way is still unclear, then continue at `/to-spec`. Ralph runs from a terminal, see `docs/ralph.md`.

## Two reviews

The `reviewer` agent runs on its own, after each Ralph ticket and through the stop gate after committed chat work, and fixes what it finds. `/code-reviewer` is the pull request review you run with a URL before merging: it reports and walks the findings with you. For code review, use `code-reviewer`, not the built-in `/code-review`.

The reviewer's standards are in `docs/agents/review-standards.md`. Where a skill names `CODING_STANDARDS.md`, it means that file.

## Tracker, labels and domain docs

- **Tracker:** specs at `prds/<slug>.md`, tickets at `.scratch/<slug>/issues/`. See `docs/agents/issue-tracker.md`.
- **Labels:** triage roles recorded as `Status:` lines. See `docs/agents/triage-labels.md`.
- **Domain docs:** `GLOSSARY.md` and `docs/adr/` at the root, created on first use. See `docs/agents/domain.md`.
