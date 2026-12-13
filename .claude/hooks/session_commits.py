#!/usr/bin/env python3
"""Remembers which unpushed commits a session's own commands made.

The Stop gate asks a chat to review its own work. Read from git state alone it
also fired for commits another chat, a terminal or a running Ralph stage had
left unpushed, and it sent a session that had committed nothing off to review
them. So the guard notes each commit-making git command before it runs, and
the commits that appear after it belong to the session that ran it.

Attribution is a time window: a commit another process makes between the note
and the next hook of the same session is counted too. The window is one command
long, which is narrow enough for a gate that only asks for a review.
"""
from __future__ import annotations

import glob
import json
import os
import re
import subprocess

from workspace_config import repo_names

# Shared with the Stop gate's block counter, so one folder holds everything a session leaves behind.
STATE_FOLDER = "stop-gate"
UNSAFE_FILE_NAME_CHARACTERS = re.compile(r"[^A-Za-z0-9_-]")


def git(checkout: str, *args: str) -> str | None:
    """Turns a git failure into None, so one broken clone skips that clone and never traps the session.

    @param checkout directory to run git in
    @param args the git subcommand and its arguments
    @returns stripped stdout, or None when git failed
    """
    result = subprocess.run(["git", "-C", checkout, *args], capture_output=True, text=True, errors="replace")
    return result.stdout.strip() if result.returncode == 0 else None


def find_checkouts(project_dir: str) -> list[str]:
    """Takes the repos from workspace.json and the disk says which are cloned, so a repo not set up yet is skipped.

    @param project_dir workspace root
    @returns absolute paths of the component checkouts and their worktrees
    """
    checkouts = []
    for name in repo_names():
        checkouts += glob.glob(os.path.join(glob.escape(project_dir), "repos", glob.escape(name), ".git"))
        checkouts += glob.glob(os.path.join(glob.escape(project_dir), "worktrees", "*", "repos", glob.escape(name), ".git"))
    return sorted(os.path.dirname(checkout) for checkout in checkouts)


def unpushed_commits(checkout: str) -> list[str]:
    """Reads commits on no remote ref, which is ahead of upstream and also covers a branch never pushed.

    @param checkout absolute path of a component checkout or worktree
    @returns commit hashes, newest first, or an empty list when git failed
    """
    return (git(checkout, "rev-list", "--topo-order", "HEAD", "--not", "--remotes") or "").split()


def state_file(project_dir: str, session_id: str, suffix: str = "") -> str | None:
    """Keeps session state in the git directory, where the stage markers live and no status output shows it.

    @param project_dir workspace root
    @param session_id session id from the hook payload
    @param suffix which of the session's files this is
    @returns the file path, or None when the workspace has no git directory
    """
    git_dir = git(project_dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if not git_dir:
        return None
    # The id becomes a file name, so a slash must not walk out of the folder.
    return os.path.join(git_dir, STATE_FOLDER, UNSAFE_FILE_NAME_CHARACTERS.sub("_", session_id) + suffix)


def every_unpushed_commit(project_dir: str) -> set[str]:
    """Flattens the checkouts into one set, because a commit hash already says which clone it is in.

    @param project_dir workspace root
    @returns the unpushed commits of every checkout and worktree
    """
    commits: set[str] = set()
    for checkout in find_checkouts(project_dir):
        commits.update(unpushed_commits(checkout))
    return commits


def read_lines(path: str) -> list[str]:
    """Reads a missing file as empty, because a session starts with nothing recorded.

    @param path a state file
    @returns its non-empty lines
    """
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as handle:
        return [line.strip() for line in handle if line.strip()]


def settle(project_dir: str, session_id: str) -> set[str]:
    """Turns the last note into commits: whatever is unpushed now and was not before that command.

    @param project_dir workspace root
    @param session_id session id from the hook payload
    @returns every commit recorded for this session so far
    """
    ledger_path = state_file(project_dir, session_id, ".commits")
    pending_path = state_file(project_dir, session_id, ".pending")
    if not ledger_path or not pending_path:
        return set()
    if os.path.exists(pending_path):
        with open(pending_path, encoding="utf-8") as handle:
            before = set(json.load(handle))
        made = sorted(every_unpushed_commit(project_dir) - before)
        if made:
            with open(ledger_path, "a", encoding="utf-8") as handle:
                handle.write("".join(f"{commit}\n" for commit in made))
        os.remove(pending_path)
    return set(read_lines(ledger_path))


def note_command(project_dir: str, session_id: str, makes_commits: bool) -> None:
    """Runs before a Bash command: settles the previous note, then photographs git for this one.

    @param project_dir workspace root
    @param session_id session id from the hook payload
    @param makes_commits True when the command about to run can create commits
    """
    settle(project_dir, session_id)
    if not makes_commits:
        return
    pending_path = state_file(project_dir, session_id, ".pending")
    if not pending_path:
        return
    os.makedirs(os.path.dirname(pending_path), exist_ok=True)
    with open(pending_path, "w", encoding="utf-8") as handle:
        json.dump(sorted(every_unpushed_commit(project_dir)), handle)
