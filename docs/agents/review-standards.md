# Review standards

Reviewer-tier standards, read by the code-reviewer skill and the reviewer stage. `verify` already checks everything mechanical, so this document holds the judgment it cannot make. How a review is reported or fixed lives in the caller, not here.

## Context

Read what this diff needs:

- `ARCHITECTURE.md` for cross-repo impact.
- The `.claude/rules` files for each repo the diff touches, and the repo's own agent instructions or contributing guide.
- The linked PRD, issues, and ADRs.

## Cross-repo contract

For a diff that changes a contract between repos, such as a payload, an endpoint or an exported name:

- Is it backward-compatible? If not, the migration and rollout are documented.
- Which consumers are affected: each repo that reads it?
- Does it change what personal data is stored, sent or deleted?
- Is there a verification plan for each affected repo?

## Spec audit

Run this before the file-by-file pass, so clean code cannot hide the wrong feature. Compare the diff with what asked for it: the PRD and ticket, or the stated purpose of the work when there are none. Each of these is a finding of at least Warning, and it quotes the line it rests on:

- **Missing:** a requirement the diff leaves out or only half does.
- **Wrong:** a requirement that looks implemented, but the code does something else.
- **Unrequested:** behaviour a caller, user or payload could observe that nothing asked for. Code a requirement needs, and a deviation the ticket's Comments explain, are not unrequested.

Done when every requirement is matched to the code that delivers it or has a finding.

## Every touched file

List every file this change edits, creates, or deletes.

For each file:

1. Open the whole file. For a deletion, open the parent revision.
2. Read what calls it, what it calls, and the types or payloads it shares. A correct local edit still fails when a caller, a contract, or another repo breaks.
3. Write a pass or a finding for that file. Stop only when every touched file has one.

## Structure pass

Apply this to every file opened above.

1. A file that grew into several units (components, classes, unrelated groups of functions) is split.
2. Every new or moved file sits where the repo's rules and its nearest siblings put it. A shared folder holds only files that two or more sibling folders use.
3. Annotations pass "Annotation quality" below.

A failed check here is a Warning. Do not fold it into a style bundle.

Done when every touched file has an explicit pass or a finding, including the callers and contracts checked around it.

## Annotation quality

A class or method comment says why it exists and keeps `@param` and `@returns`. A why sentence that only repeats the code fails this check. The tags do not. Avoid the word "why" itself, and keep only essential reasoning that will not go stale. The best comment names the decision or the incident behind the code, for example the job that hung, or the alternative that was rejected.

## Design judgment

- **SOLID, KISS, DRY, YAGNI.** Flag a responsibility split across layers, an abstraction with one caller, repeated logic, and code for a need nobody has.
- **Orchestration and method size.** A complex flow is one orchestrator calling small, focused methods with clear params; logic lives in the small methods. A method that mixes phases needs splitting even when it is under the lint limit.
- **Ownership.** Ask what the code owns, not what the file is called. Code that reads, sends or decides belongs in the layer that owns that concern; a helper only transforms its inputs.
- **Return early.** Functions returning data use guard clauses and keep logic at base indentation.
- **Lint gaps.** Where a written rule of the repo has no lint check, check it by hand.
- **Other checks.** Errors bubble with their cause kept. No secrets. Fail-closed auth. Validate inputs. Backward-compatible contracts. Tests when behaviour changes, where the repo has a test runner.

## Smells

From Fowler's _Refactoring_. A smell is a labelled judgment ("possible Feature Envy"), never a hard violation, and a documented rule in this repo overrides it. Report each as its own Suggestion and name it.

Local smells, fixed in place:

- **Mysterious Name.** A name that does not say what the thing does or holds. A reader must get it without opening the code, and a function name starts with a verb. `processData` fails (process how, which data?), and so do `Helper` and `tmpState`. If no honest name comes, the design is murky: say so.
- **Middle Man.** A function or class that mostly delegates onward. Call the real target.
- **Message Chains.** A long `a.b().c().d()` walk the caller should not depend on. Hide it behind one method.

Structural smells, which need a human's decision:

- **Feature Envy.** A method that reaches into another object's data more than its own.
- **Data Clumps.** The same few fields or params keep travelling together.
- **Primitive Obsession.** A string or number stands in for a domain concept.
- **Repeated Switches.** The same `switch` or `if` cascade on one type recurs across the change.
- **Shotgun Surgery.** One logical change forces scattered edits across many files.
- **Divergent Change.** One file is edited for several unrelated reasons.
- **Refused Bequest.** A subclass or implementer ignores most of what it inherits.

## Severity

- **Critical:** wrong behavior, a security hole, or a contract break on a path this diff ships.
- **Warning:** a failed structure check, or another defect that is not a naming or formatting nit or a smell.
- **Suggestion:** naming and formatting nits, grouped into one style-bundle finding, and smells, each its own finding. File placement and file size are Warnings, not Suggestions.
