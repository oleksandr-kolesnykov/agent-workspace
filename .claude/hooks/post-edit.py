#!/usr/bin/env python3
"""PostToolUse hook: formats and lints a file an agent just edited in a component repo.

An agent that sees a lint error on the turn that caused it fixes it there, not
at commit time. The edit has already happened, so nothing is blocked: problems
go back as additional context, and a clean file produces no output at all.

The commands come from the repo's workspace.json entry: `formatFile` runs
first, `lintFile` second, each with the file's repo-relative path added as the
last argument and run from the repo root. `lintGlob` limits them to matching
files. A repo with neither command, or no workspace.json at all, is skipped,
so the template works before any guardrails are set up.
"""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
import time
from typing import Any

from workspace_config import CONFIG_PATH, ConfigError, load, repo_field, repo_names

# Worktrees sit inside the workspace, so one project-relative pattern covers both layouts.
COMPONENT_FILE = re.compile(r"((?:worktrees/[^/]+/)?repos/([^/]+))/(.+)")

# Formatter first, so the linter sees the final text.
COMMAND_FIELDS = ("formatFile", "lintFile")

# Stays under the timeout in settings.json, so a slow run reports itself instead of being killed silently.
BUDGET_SECONDS = float(os.environ.get("POST_EDIT_BUDGET_SECONDS", "50"))


class ProblemReport(Exception):
    """Carries a config problem to the agent, because a broken entry must not pass for a clean file."""


def glob_to_regex(pattern: str) -> str:
    """Turns one lintGlob pattern into a regex, because fnmatch lets `*` cross folders and has no `**`.

    `**/` matches zero or more folders, `**` anything, `*` and `?` stay inside one
    folder, and `{a,b}` matches either word, as in lint-staged globs.

    @param pattern a glob relative to the repo root
    @returns the equivalent regex, for fullmatch
    """
    regex = ""
    index = 0
    in_braces = False
    while index < len(pattern):
        character = pattern[index]
        if pattern.startswith("**/", index):
            regex += "(?:.*/)?"
            index += 3
            continue
        if pattern.startswith("**", index):
            regex += ".*"
            index += 2
            continue
        if character == "*":
            regex += "[^/]*"
        elif character == "?":
            regex += "[^/]"
        elif character == "{" and not in_braces:
            regex += "(?:"
            in_braces = True
        elif character == "}" and in_braces:
            regex += ")"
            in_braces = False
        elif character == "," and in_braces:
            regex += "|"
        else:
            regex += re.escape(character)
        index += 1
    return regex


def matches_lint_glob(lint_glob: Any, relative_path: str) -> bool:
    """Decides whether the commands apply, with no lintGlob meaning every file in the repo.

    @param lint_glob the repo's lintGlob: empty, one pattern or a list of patterns
    @param relative_path file path from the repo root
    @returns whether the file is in scope
    """
    if lint_glob in ("", []):
        return True
    patterns = [lint_glob] if isinstance(lint_glob, str) else lint_glob
    if not isinstance(patterns, list) or not all(isinstance(pattern, str) for pattern in patterns):
        raise ProblemReport('"lintGlob" is not a pattern or a list of patterns')
    return any(re.fullmatch(glob_to_regex(pattern), relative_path) for pattern in patterns)


def planned_commands(config: dict[str, Any], repo: str, relative_path: str) -> list[tuple[str, str]]:
    """Picks the repo's commands for this file, in the order they run.

    @param config the loaded workspace.json
    @param repo component repo name
    @param relative_path file path from the repo root
    @returns (field name, command) pairs, empty when nothing applies
    """
    commands = []
    for field in COMMAND_FIELDS:
        command = repo_field(repo, field, config)
        if not isinstance(command, str):
            raise ProblemReport(f'"{field}" is not a command string')
        if command:
            commands.append((field, command))
    if not commands or not matches_lint_glob(repo_field(repo, "lintGlob", config), relative_path):
        return []
    return commands


def run_command(field: str, command: str, relative_path: str, repo_root: str, deadline: float) -> str | None:
    """Runs one configured command from the repo root, because its config files resolve from there.

    The shell takes the command as written and the path as "$@", so the path is
    the last argument and never parsed as shell text. It runs in its own process
    group, so a hang is ended whole and its open output does not hold the hook.

    @param field the config field the command came from
    @param command the command text from workspace.json
    @param relative_path file path from the repo root
    @param repo_root absolute path of the component checkout
    @param deadline time.monotonic() value the run must finish by
    @returns what the agent needs to know, or None when the command passed
    """
    process = subprocess.Popen(
        ["/bin/sh", "-c", f'{command} "$@"', "sh", relative_path],
        cwd=repo_root,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
        start_new_session=True,
    )
    try:
        output, _ = process.communicate(timeout=max(deadline - time.monotonic(), 0))
    except subprocess.TimeoutExpired:
        # The group can empty itself between the timeout and the kill; the report still stands.
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.communicate()
        return f"{field} ({command}) did not finish within {BUDGET_SECONDS:g} seconds, so this file was not checked. Run it by hand."
    if process.returncode == 0:
        return None
    return f"{field} ({command}) failed:\n{output.strip()}"


def read_config() -> dict[str, Any] | None:
    """Reads workspace.json, with a missing file meaning no repo has commands yet.

    @returns the config, or None when there is no config file
    """
    if not os.path.exists(CONFIG_PATH):
        return None
    try:
        return load()
    except ConfigError as error:
        raise ProblemReport(str(error)) from None


def check_file(file_path: str, project_dir: str, deadline: float) -> str | None:
    """Stops at the first failing command, because the linter would only repeat a syntax error the formatter hit.

    @param file_path absolute path from the tool call
    @param project_dir workspace root
    @param deadline time.monotonic() value the run must finish by
    @returns the additional context for the agent, or None when there is nothing to say
    """
    relative_to_project = os.path.relpath(file_path, project_dir)
    component_file = COMPONENT_FILE.fullmatch(relative_to_project)
    if not component_file:
        return None
    repo_path, repo, relative_path = component_file.groups()
    try:
        config = read_config()
        if config is None or repo not in repo_names(config):
            return None
        commands = planned_commands(config, repo, relative_path)
    except ProblemReport as problem:
        return f"Post-edit check of {relative_to_project} skipped: {problem}. Fix workspace.json."
    repo_root = os.path.join(project_dir, repo_path)
    for field, command in commands:
        problem = run_command(field, command, relative_path, repo_root, deadline)
        if problem:
            return f"Post-edit check of {relative_to_project}: {problem}\nFix this before moving on."
    return None


def main() -> None:
    """Answers with exit 0 and JSON, because the edit stands and only the context is news to the agent."""
    deadline = time.monotonic() + BUDGET_SECONDS
    payload = json.load(sys.stdin)
    context = check_file(payload["tool_input"]["file_path"], os.environ["CLAUDE_PROJECT_DIR"], deadline)
    if context:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": context}}))


if __name__ == "__main__":
    main()
