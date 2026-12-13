#!/usr/bin/env python3
"""The one reader of workspace.json for the Python hooks.

workspace.json is the only place that names repos. Every hook asks this module
instead of parsing the file, so a broken config fails the same way, with one
line, wherever it is read. The checks match scripts/config.sh, the shell reader.

Run as a command it answers the same questions as the shell reader:

    workspace_config.py repos                  # repo names, one per line
    workspace_config.py field <repo> <field>   # one field of one repo
    workspace_config.py protected-branches     # protected branches, main and master if unset
    workspace_config.py check                  # validate only
"""
from __future__ import annotations

import json
import os
import sys
from typing import Any

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CONFIG_PATH = os.path.join(ROOT, "workspace.json")
# The usual shared branch names, so a config without the field still keeps force pushes off them.
# Kept in step with scripts/config.sh.
DEFAULT_PROTECTED_BRANCHES = ["main", "master"]


class ConfigError(Exception):
    """Carries the one line a hook shows when the config cannot be used."""


def _is_text(value: Any) -> bool:
    """Treats an empty string like a missing one, as the shell reader does.

    @param value a field read from the config
    @returns whether the value is a non-empty string
    """
    return isinstance(value, str) and value != ""


def _repo_problem(number: int, repo: Any) -> str | None:
    """Names what makes one repo entry unusable, in the shell reader's words.

    @param number the repo's position in the list, counted from 1
    @param repo the repo entry
    @returns the problem, or None when the entry is valid
    """
    if not isinstance(repo, dict):
        return f"repo {number} is not an object"
    name = repo.get("name")
    if not _is_text(name):
        return f'repo {number} has no "name"'
    if not _is_text(repo.get("url")):
        return f'repo "{name}" has no "url"'
    if "/" in name:
        return f'repo name "{name}" contains a slash'
    if name in (".", ".."):
        return f'repo name "{name}" is not a folder name'
    return None


def _problem(config: Any) -> str | None:
    """Finds the first problem, so no hook acts on a half-valid config.

    @param config the parsed file
    @returns the problem, or None when the config is valid
    """
    if not isinstance(config, dict):
        return "the top level is not an object"
    repos = config.get("repos")
    if not isinstance(repos, list):
        return '"repos" is missing or not a list'
    branches = config.get("protectedBranches")
    if branches is not None and not isinstance(branches, list):
        return '"protectedBranches" is not a list'
    for number, repo in enumerate(repos, 1):
        problem = _repo_problem(number, repo)
        if problem:
            return problem
    seen: set[str] = set()
    for name in sorted(repo["name"] for repo in repos):
        if name in seen:
            return f'repo name "{name}" appears more than once'
        seen.add(name)
    return None


def load(path: str = CONFIG_PATH) -> dict[str, Any]:
    """Reads and checks the config in one step, so callers never see an invalid one.

    @param path the config file
    @returns the parsed config
    """
    try:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
    except FileNotFoundError:
        raise ConfigError(f"workspace.json: not found at {path}") from None
    try:
        config = json.loads(text)
    except json.JSONDecodeError:
        raise ConfigError("workspace.json: not valid JSON") from None
    problem = _problem(config)
    if problem:
        raise ConfigError(f"workspace.json: {problem}")
    return config


def repo_names(config: dict[str, Any] | None = None) -> list[str]:
    """Lists the repos in config order, which is the order setup clones them.

    @param config an already loaded config, or None to read the file
    @returns the repo names
    """
    config = config if config is not None else load()
    return [repo["name"] for repo in config["repos"]]


def repo_field(repo: str, field: str, config: dict[str, Any] | None = None) -> Any:
    """Reads one setting of one repo, with a missing optional field as empty.

    @param repo the repo name
    @param field the field name
    @param config an already loaded config, or None to read the file
    @returns the value, or "" when the field is missing or null
    """
    config = config if config is not None else load()
    for entry in config["repos"]:
        if entry["name"] == repo:
            value = entry.get(field)
            return "" if value is None else value
    raise ConfigError(f'workspace.json: no repo named "{repo}"')


def protected_branches(config: dict[str, Any] | None = None) -> list[str]:
    """Reads the branches the guard keeps force pushes off.

    @param config an already loaded config, or None to read the file
    @returns the branch names, main and master when the field is missing
    """
    config = config if config is not None else load()
    branches = config.get("protectedBranches")
    return [str(branch) for branch in (DEFAULT_PROTECTED_BRANCHES if branches is None else branches)]


def _print_value(value: Any) -> None:
    """Prints a value the way the shell reader does, so both commands read alike.

    @param value a value read from the config
    """
    if value == "" or value is None:
        return
    if isinstance(value, list):
        for item in value:
            print(item if isinstance(item, str) else json.dumps(item))
    elif isinstance(value, str):
        print(value)
    else:
        print(json.dumps(value))


def main(argv: list[str]) -> int:
    """Lets the hooks' reader be run and tested as a command, like the shell reader.

    @param argv the arguments after the script name
    @returns the exit code
    """
    command = argv[0] if argv else ""
    if command not in ("repos", "field", "protected-branches", "check") or (command == "field") != (len(argv) == 3):
        print(__doc__.split("\n\n")[-1].rstrip(), file=sys.stderr)
        return 2
    try:
        if command == "repos":
            _print_value(repo_names())
        elif command == "field":
            _print_value(repo_field(argv[1], argv[2]))
        elif command == "protected-branches":
            _print_value(protected_branches())
        else:
            load()
    except ConfigError as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
