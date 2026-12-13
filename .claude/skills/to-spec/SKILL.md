---
name: to-spec
description: "Turn the current conversation into a spec and publish it to the project issue tracker: no interview, just synthesis of what you've already discussed."
disable-model-invocation: true
---

This skill takes the current conversation context and codebase understanding and produces a spec. Do NOT interview the user; just synthesize what you already know.

The issue tracker and triage label vocabulary should have been provided to you. If not, tell the user to run `/setup-matt-pocock-skills`.

Publishing a spec means writing `prds/<slug>.md` using `prds/TEMPLATE.md`
(see `docs/agents/issue-tracker.md`).

## Process

1. Explore the repo to understand the current state of the codebase, if you haven't already. Use the project's domain glossary vocabulary throughout the spec, and respect any ADRs in the area you're touching.

2. Sketch out the seams at which you're going to test the feature. Existing seams should be preferred to new ones. Use the highest seam possible. If new seams are needed, propose them at the highest point you can. The fewer seams across the codebase, the better - the ideal number is one.

Check with the user that these seams match their expectations.

3. List the **assumptions**: every decision in the spec that the user did not state or approve in the conversation. Keep an assumption only when a different answer would change what gets built: a release order that adds a switch counts, a folder name does not. Write each as one plain-English sentence starting "I assumed", saying what a thing is for before any code name: "I assumed the four platforms are built some weeks before they are released, so I added a switch that hides them until then."

4. Check the **claims**: every statement in the spec about what exists today, such as data the system already has, behaviour it already shows, or something to copy. Find each one in the code. A claim the code contradicts joins the list in the same plain form: "The export needs each customer's full phone number, but the API only stores the last four digits."

5. Show the user the list and wait for a yes or no on each line. Every no changes the spec before it is saved. Done when every assumption and every failed claim has an answer. With nothing to list, say so in one line.

6. Write the spec using the template below, save it to `prds/<slug>.md`, and set `Status: draft` in the file header per `prds/TEMPLATE.md`. (When publishing to a non-local tracker instead, apply the tracker's `ready-for-agent` triage label as configured.)

<spec-template>

## Problem Statement

The problem that the user is facing, from the user's perspective.

## Solution

The solution to the problem, from the user's perspective.

## User Stories

A LONG, numbered list of user stories. Each user story should be in the format of:

1. As an <actor>, I want a <feature>, so that <benefit>

<user-story-example>
1. As a mobile bank customer, I want to see balance on my accounts, so that I can make better informed decisions about my spending
</user-story-example>

This list of user stories should be extremely extensive and cover all aspects of the feature.

## Implementation Decisions

A list of implementation decisions that were made. This can include:

- The modules that will be built/modified
- The interfaces of those modules that will be modified
- Technical clarifications from the developer
- Architectural decisions
- Schema changes
- API contracts
- Specific interactions

Do NOT include specific file paths or code snippets. They may end up being outdated very quickly.

Exception: if a prototype produced a snippet that encodes a decision more precisely than prose can (state machine, reducer, schema, type shape), inline it within the relevant decision and note briefly that it came from a prototype. Trim to the decision-rich parts, not a working demo, just the important bits.

## Testing Decisions

A list of testing decisions that were made. Include:

- A description of what makes a good test (only test external behavior, not implementation details)
- Which modules will be tested
- Prior art for the tests (i.e. similar types of tests in the codebase)

## Out of Scope

A description of the things that are out of scope for this spec.

## Further Notes

Any further notes about the feature.

</spec-template>
