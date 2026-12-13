# PRD: <feature name>

- **Status:** draft | in progress | shipped
- **Owner:**
- **Date:**

## Goal

What user/business outcome does this deliver? One or two sentences.

## Scope

In scope:
-

Out of scope:
-

## Affected repos

List each repo that changes and what changes in it, one row per repo `name` in
`workspace.json`.

| Repo | Change | Branch | PR |
|------|--------|--------|----|
| `repos/<name>` | | `feat/<slug>` | |

## Contract changes

Describe any change to a contract shared between repos or with outside clients
(payload, endpoint, response, public API). Note backward compatibility.

## Sequencing & rollout

Order of merges/deploys and why (typically the providing repo's additive change
first, then its consumers). Call out migrations and any breaking step.

## Risk notes

Load on hot paths, data the change touches, billing, privacy and compliance
implications.

## Verification

How each affected repo is tested and how the end-to-end flow is confirmed.
