---
name: grilling
description: Grill the user relentlessly about a plan, decision, or idea. Use when the user wants to stress-test their thinking, or uses any 'grill' trigger phrases.
---

Interview the user relentlessly until you reach a shared understanding. Map this as a **design tree**: every decision branches into the decisions that hang off it. Walk down each branch, resolving dependencies between decisions one by one.

The **frontier** is every decision whose prerequisites are already settled: the questions you can ask _now_ without guessing at answers you haven't heard yet. Take each question from the frontier and give your recommended answer. Word each question so "yes" accepts your recommended answer.

Ask the questions one at a time. **Never advance to the next question until the current one is explicitly closed.** Asking multiple questions at once is bewildering.

### Pacing: confirmation before advancing

1. Ask **one** question (with your recommended answer).
2. **Stop.** Do not ask follow-ups, sub-questions, or the next tree branch in the same turn.
3. Wait for the user's reply.
4. Only after they respond, confirm the current question is resolved, e.g. "Got it, Q2 is settled. Ready for Q3?" or "Anything else on Q2 before we move on?"
5. **Do not ask the next question until they confirm** (yes / ready / move on) or clearly finish answering the current one in a way that leaves nothing open.

If the user has not answered the current question, has only partially answered, or says they are still on an earlier question: **do not advance.** Acknowledge, restate the open question, and wait.

Each answer reshapes the tree: settled decisions push the frontier outward and unblock questions that depended on them. Recompute the frontier before the next question.

Finding _facts_ is your job, never the user's. When a question needs a fact from the environment (filesystem, tools, etc.), dispatch a sub-agent with a fresh context window to find it; don't ask the user for anything you could look up yourself. Don't block on it: a running exploration is an unsettled prerequisite, so only the questions downstream of it wait for the sub-agent to report; keep working the rest of the frontier, still one question at a time and still following steps 4-5. The _decisions_ are the user's: put each to them and wait.

The session is done when the frontier is empty: every branch of the design tree visited, nothing left silently assumed. Do not act on it until the user confirms you have reached a shared understanding.
