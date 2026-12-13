# System Architecture

<!--
This file is a template. Paste the prompt below into Claude Code, started in
the workspace folder, after ./scripts/setup.sh has cloned your repos:

  Read every repo under repos/ and fill in ARCHITECTURE.md. Keep its four
  headings. Under Components, add one row per repo in workspace.json. Under
  Data Flow, trace one request or event from where it enters the system to
  where it is stored or sent on, naming the repo at each step. Under Key
  Entities, name the main domain objects and the repo that owns each. Under
  Architectural Decisions, list the choices a newcomer would otherwise get
  wrong, each with its reason. Write only what the code shows, mark anything
  you inferred, and delete this comment when you are done.
-->

The shared map of the system across the repos under `repos/`. It lives in the
workspace, so every session and every repo works from the same picture.

## Components

| Component | Workspace path | Tech | Purpose |
| --------- | -------------- | ---- | ------- |
|           | `repos/<name>` |      |         |

## Data Flow

## Key Entities

## Architectural Decisions
