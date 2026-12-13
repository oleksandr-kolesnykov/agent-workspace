#!/usr/bin/env python3
"""Stop hook: asks an interactive session for a review of the component commits it made.

Ralph reviews every ticket in a fresh stage, so chat work is the one path that
could reach a PR unreviewed. This gate brings it the same review: an unpushed
source commit of this session with no reviewer marker blocks the stop, with the
range and the touched files in the message.

Only the session's own commits count (session_commits.py records them). Read
from git state alone, the gate also fired for commits another chat, a terminal
or a running Ralph stage had left unpushed, and it interrupted sessions that
had committed nothing. A chat closed before its review leaves its commits to
the PR review.

A blocking hook can trap a session, so every doubt lets the stop through: inside
a stage, after two blocks, and on any git failure. Workspace commits are never
gated, because the workspace holds docs, config and scripts, not deployed code.
"""
from __future__ import annotations

import json
import os
import sys

from guard import is_source_path
from session_commits import find_checkouts, git, settle, state_file, unpushed_commits
from workspace_config import ConfigError

MAX_BLOCKS = 2
# Must match the reviewer entry in STAGES in scripts/ralph-once.sh, which names the marker folder.
REVIEW_STAGE = "reviewer"
# Guard counts docs as source because an editor should own them. A review of prose has nothing to check.
DOC_EXTENSIONS = (".md", ".mdx")


def is_review_worthy(path: str) -> bool:
    """Separates source from docs, so a README commit in a component repo is not reviewed as code.

    @param path a path from a commit
    @returns True when a change to this file needs a review
    """
    return is_source_path(path) and not path.lower().endswith(DOC_EXTENSIONS)


def describe_unreviewed(checkout: str, session_commits: set[str]) -> str | None:
    """Names what this session left to review in one checkout.

    The base is the parent of the oldest unreviewed commit, so the range is the
    work left to review, and it stays valid after the reviewer commits on top.

    @param checkout absolute path of a component checkout or worktree
    @param session_commits the commits this session's own commands made
    @returns the block message entry for this checkout, or None when it needs no review
    """
    git_dir = git(checkout, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if not git_dir:
        return None

    unreviewed = []
    touched_files: set[str] = set()
    for commit in unpushed_commits(checkout):
        if commit not in session_commits:
            continue
        if os.path.exists(os.path.join(git_dir, "stage-markers", REVIEW_STAGE, commit)):
            continue
        # -z, because git otherwise quotes a non-ASCII name and the closing quote hides its extension.
        files = (git(checkout, "show", "-z", "--format=", "--name-only", commit) or "").split("\0")
        if any(is_review_worthy(file) for file in files):
            unreviewed.append(commit)
            touched_files.update(file for file in files if file)
    if not unreviewed:
        return None

    # No parent means a repo with no remote at all, which is no component clone and has no range to name.
    base = git(checkout, "rev-parse", "--short", f"{unreviewed[-1]}^")
    if not base:
        return None
    file_lines = "\n".join(f"  {file}" for file in sorted(touched_files))
    return (
        f"Checkout: {checkout}\n"
        f"Range: {base}..HEAD ({len(unreviewed)} unreviewed)\n"
        f"Mark: scripts/mark-stage.sh {checkout} {REVIEW_STAGE} {base}..HEAD\n"
        f"Files:\n{file_lines}"
    )


def read_block_count(path: str) -> int:
    """Reads a missing file as zero, because a session starts with no blocks.

    @param path the counter file
    @returns how many times this session was blocked
    """
    if not os.path.exists(path):
        return 0
    with open(path, encoding="utf-8") as handle:
        return int(handle.read())


def write_block_count(path: str, count: int) -> None:
    """Runs before the block is answered, so a block that cannot be counted never reaches the session.

    @param path the counter file
    @param count the new total for this session
    """
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(str(count))


def block_reason(entries: list[str], block_number: int) -> str:
    """Spells out both steps, because the agent reading this has never seen the gate.

    @param entries one description per checkout with unreviewed commits
    @param block_number which block of this session this is
    @returns the text the agent gets in place of stopping
    """
    listing = "\n\n".join(entries)
    return (
        "Stop gate: these commits of this session have no review marker.\n\n"
        f"{listing}\n\n"
        "For each checkout above, before you stop:\n"
        "1. Run the reviewer agent with its Checkout and Range, plus the Ticket and PRD of this work. "
        "For chat work with no ticket, say what the work was for in their place.\n"
        "2. When it finishes without a block, run its Mark command from the workspace root. "
        "A blocked review earns no mark: give the user its block reason instead.\n\n"
        f"Block {block_number} of {MAX_BLOCKS} this session."
    )


def main() -> None:
    """Answers with exit 0 and JSON on a block, and with silence on every other path."""
    if os.environ.get("RALPH_STAGE"):
        return
    payload = json.load(sys.stdin)
    project_dir = os.environ["CLAUDE_PROJECT_DIR"]
    session_id = payload["session_id"]
    count_path = state_file(project_dir, session_id)
    if not count_path:
        return
    block_count = read_block_count(count_path)
    if block_count >= MAX_BLOCKS:
        return

    try:
        session_commits = settle(project_dir, session_id)
        checkouts = find_checkouts(project_dir) if session_commits else []
    except ConfigError as error:
        # Exit 1 lets the stop through and shows the user the one line that names the broken config.
        print(error, file=sys.stderr)
        sys.exit(1)
    if not session_commits:
        return
    entries = [entry for entry in (describe_unreviewed(checkout, session_commits) for checkout in checkouts) if entry]
    if not entries:
        return
    write_block_count(count_path, block_count + 1)
    print(json.dumps({"decision": "block", "reason": block_reason(entries, block_count + 1)}))


if __name__ == "__main__":
    main()
