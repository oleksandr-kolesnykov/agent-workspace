#!/usr/bin/env python3
"""PreToolUse guard for hard workspace rules.

1. No `git add -A` / `git add .` at the workspace root (see .gitignore): it
   would stage repos/ and .scratch/. Where the add runs is read from the
   session's directory, each `cd` before it and `git -C`, so the same command
   inside a component repo passes.
2. No skipped hooks, force pushes, hard resets or husky bypass, and no deleting
   a protected branch on the remote. Auto mode ran `git reset --hard` and a
   force push when a prompt asked for them, and an allow rule such as
   Bash(git push:*) resolves without the classifier, so this hook is the
   floor. The protected branches come from workspace.json.
3. No source file writes from the shell. They skip the edit hooks, so they go
   through the Edit and Write tools.
4. No migration file created, changed or removed, and no migration generated
   or run, in a repo whose workspace.json entry names a `migrationsDir`. The
   maintainer generates, changes and runs migrations. MIGRATION_COMMANDS lists
   the commands; add your own tool's there.

It also notes each commit-making git command for the Stop gate, which reviews
only the commits a session's own commands made (see session_commits.py).

The Bash rules read parsed commands, not raw text: a commit message may mention
`--no-verify`, and `cd repos/backend && git reset --hard` must still be seen.
Long flags are matched the way git reads them, by any prefix (`--no-verif`).
This stops habit and obedience, not an agent determined to get round it.

Exit 2 blocks the tool call and feeds stderr back to the agent.
"""
from __future__ import annotations

import json
import os
import re
import sys
from dataclasses import dataclass, field
from typing import Callable, Iterable, Iterator

from session_commits import note_command
from workspace_config import (
    DEFAULT_PROTECTED_BRANCHES,
    ROOT,
    ConfigError,
    load,
    protected_branches,
    repo_field,
    repo_names,
)

SKIPPED_HOOKS_MESSAGE = "Blocked: never skip git hooks (--no-verify, -n). Fix what the hook reports and run the command again."
FORCE_PUSH_MESSAGE = (
    "Blocked: no force push. --force, -f, +refspec and --mirror are never allowed, and the protected branches "
    "({branches}) take no force push at all. On a feature branch, name it: "
    "git push --force-with-lease origin <feature-branch>."
)
DELETE_BRANCH_MESSAGE = (
    "Blocked: do not delete a protected branch on the remote ({branches}). --delete, -d and an empty-source "
    "refspec (:branch) are allowed only on a named feature branch."
)
HARD_RESET_MESSAGE = "Blocked: `git reset --hard` discards work. Restore named paths with `git restore`, or add a new commit."
HUSKY_MESSAGE = "Blocked: do not bypass husky (HUSKY=0, core.hooksPath, removing .husky). Fix what the hook reports."
SCRIPTED_WRITE_MESSAGE = (
    "Blocked: do not write source files from the shell (python heredocs, sed -i, redirection, tee). "
    "Use the Edit or Write tool."
)
WORKSPACE_ADD_MESSAGE = (
    "Blocked: never `git add -A` / `git add .` in the workspace root (stages repos/, .scratch/). Stage explicit paths."
)
MIGRATION_MESSAGE = (
    "Blocked: the maintainer creates and changes migration files. Change the model and stop; "
    "inside a Ralph stage, follow the quit protocol and name the migration the maintainer must write."
)
MIGRATION_COMMAND_MESSAGE = (
    "Blocked: the maintainer generates and runs migrations, and the migration is the maintainer's ticket. "
    "Change the model and stop; inside a Ralph stage, follow the quit protocol and name the migration "
    "the maintainer must write."
)

# Each of these can leave a new commit behind, which the Stop gate then counts as this session's.
COMMIT_MAKING_SUBCOMMANDS = {"commit", "merge", "cherry-pick", "revert", "rebase", "pull", "am"}

PUSH_FLAGS_WITH_VALUE = {"-o", "--push-option", "--repo", "--receive-pack", "--exec"}
# git reads its global options exactly, so these take no prefix matching.
GIT_GLOBAL_FLAGS_WITH_VALUE = {"-C", "-c", "--config-env", "--git-dir", "--work-tree", "--namespace", "--exec-path"}
# Matched exactly on purpose: these lift the hook-path rule, so an abbreviated read is blocked, never let through.
GIT_CONFIG_READ_FLAGS = {"--get", "--get-all", "--get-regexp", "--list", "-l", "get", "list"}
COMMIT_SHORT_FLAGS_WITH_VALUE = "mFcCt"
# `git stage` is git's own synonym for `git add`.
ADD_SUBCOMMANDS = {"add", "stage"}
# Each of these names the whole tree from the directory the add runs in.
WHOLE_TREE_PATHSPECS = {".", "*", ":/"}
DIRECTORY_COMMANDS = {"cd", "pushd", "popd"}

# Commands that generate or run migrations. An entry matches when its words appear in this order in one
# command, so "alembic upgrade" also matches `alembic -c alembic.ini upgrade head`. Add your own tool's here.
MIGRATION_COMMANDS = (
    "migration:generate", "migration:create", "migration:run", "migration:revert",  # TypeORM, Sequelize
    "prisma migrate",
    "alembic revision", "alembic upgrade", "alembic downgrade",
    "manage.py makemigrations", "manage.py migrate",  # Django
    "db:migrate", "db:rollback",  # Rails, Sequelize
    "migrate:make", "migrate:latest", "migrate:rollback",  # Knex
)
# These only read or print their arguments, so `grep db:migrate package.json` is not a migration run.
MIGRATION_COMMAND_READERS = {"cat", "echo", "gh", "git", "grep", "ls", "printf", "rg"}
# The programs that create, change or remove a file named on their command line.
MIGRATION_FILE_COMMANDS = {"cp", "mv", "rm", "tee", "touch"}

SHELLS = {"sh", "bash", "zsh", "dash"}
SHELL_RESERVED_WORDS = {"if", "then", "elif", "else", "while", "until", "do", "!", "{", "time"}
COMMAND_WRAPPERS = {"env", "command", "builtin", "exec", "nohup", "sudo", "nice", "timeout", "xargs", "find"}
GUARDED_PROGRAMS = SHELLS | {"eval", "git", "sed", "gsed", "perl", "tee", "ruby", "node", "bun", "deno"}
HUSKY_REMOVERS = {"rm", "mv", "chmod", "unlink"}

ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=.*", re.DOTALL)
HUSKY_ASSIGNMENT = re.compile(r"HUSKY(_SKIP_HOOKS)?=.*", re.DOTALL)
PYTHON_PROGRAM = re.compile(r"python[0-9.]*")
INLINE_CODE_FLAG = re.compile(r"-[a-zA-Z]*[ce]|--eval")
SHELL_COMMAND_FLAG = re.compile(r"-[a-zA-Z]*c")
SED_IN_PLACE_FLAG = re.compile(r"-[nErsuz]*i.*")
PERL_IN_PLACE_FLAG = re.compile(r"-[a-zA-Z0-9]*i.*")
FORCE_SHORT_FLAG = re.compile(r"-[a-zA-Z0-9]*f[a-zA-Z0-9]*")
DELETE_SHORT_FLAG = re.compile(r"-[a-zA-Z0-9]*d[a-zA-Z0-9]*")
ADD_ALL_SHORT_FLAG = re.compile(r"-[a-zA-Z]*A[a-zA-Z]*")
ADD_UPDATE_SHORT_FLAG = re.compile(r"-[a-zA-Z]*u[a-zA-Z]*")
# A component repo checkout, in the main clone (repos/<name>) or a worktree (worktrees/<slug>/repos/<name>).
COMPONENT_REPO_PATH = re.compile(r"(?:^|/)repos/([^/]+)")
# A path that starts with one of these cannot be placed: a variable, a substitution or another user's home.
UNPLACEABLE_PATH_STARTS = ("$", "`", "~")

SOURCE_EXTENSIONS = {
    "bash", "c", "cjs", "cpp", "css", "cts", "go", "graphql", "h", "html", "java", "js", "json", "jsonc", "jsx",
    "kt", "less", "md", "mdx", "mjs", "mts", "php", "prisma", "py", "rb", "rs", "sass", "scss", "sh", "sql",
    "swift", "tf", "toml", "ts", "tsx", "vue", "yaml", "yml", "zsh",
}
SOURCE_FILE_NAMES = {".gitignore", "Dockerfile", "Makefile"}
TEMP_PATH_PREFIXES = (
    "/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/", "/dev/", "$TMPDIR", "${TMPDIR",
)
TEMP_DIRECTORY_COMMAND = re.compile(r"\$\(\s*mktemp\b|`\s*mktemp\b")
LEADING_VARIABLE = re.compile(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?")
# A trailing "(" is a call such as response.json(), not a path.
PATH_LITERAL = re.compile(r"[\w./*~$-]+(?![\w./*~$(-])")
SCRIPTED_WRITE_CALL = re.compile(
    r"""open\([^)]*,\s*(mode\s*=\s*)?['"][rbt]*[wax+]"""
    r"""|\.write_(text|bytes)\(|shutil\.(copy|move)|os\.(rename|replace)\("""
    r"""|(write|append)File(Sync)?\(|createWriteStream\(|File\.write\("""
)

REDIRECT_OPERATOR = re.compile(r"<<<|<<-|<<|<>|<&|>>|>\||>&|<|>")
WRITE_REDIRECTS = {">", ">>", ">|", ">&", "<>"}
HEREDOC_DELIMITER = re.compile(r"[ \t]*([^\s;&|()<>]+)")
BACKTICK_BODY = re.compile(r"(?:[^`\\]|\\.)*", re.DOTALL)

WORD_IS_ARGUMENT = "argument"
WORD_IS_REDIRECT_TARGET = "redirect target"
WORD_IS_HERESTRING = "herestring"
WORD_IS_INPUT_FILE = "input file"


def read_config() -> dict | None:
    """Reads workspace.json once per call, and never crashes: an exit 1 would let every command through.

    @returns the config, or None when it cannot be read
    """
    try:
        return load()
    except ConfigError:
        return None


def shared_branches(config: dict | None) -> list[str]:
    """Falls back to the usual branch names, so a broken config never opens main to a force push.

    @param config the config, or None when it cannot be read
    @returns the branches that take no force push
    """
    return protected_branches(config) if config is not None else list(DEFAULT_PROTECTED_BRANCHES)


@dataclass
class ShellCommand:
    """One simple command, with the parts of it that never reach argv kept apart."""

    words: list[str] = field(default_factory=list)
    redirect_targets: list[str] = field(default_factory=list)
    heredocs: list[str] = field(default_factory=list)
    # True inside ( ), $( ), backticks or a nested shell, where a `cd` does not outlive the group.
    in_subshell: bool = False


class ShellScanner:
    """Splits shell text into simple commands, quotes and heredocs honoured.

    Total by construction: unterminated quotes end at the end of the text. A
    crash here would exit 1, and Claude Code treats that as non-blocking.
    """

    def __init__(self, text: str, position: int = 0, inside_substitution: bool = False) -> None:
        self.text = text
        self.position = position
        self.inside_substitution = inside_substitution
        self.paren_depth = 0
        self.commands: list[ShellCommand] = []
        self.current = ShellCommand()
        self.word: str | None = None
        self.word_role = WORD_IS_ARGUMENT
        self.pending_heredocs: list[tuple[str, bool, ShellCommand]] = []

    def scan(self) -> list[ShellCommand]:
        """Reads to the end of the text, or to the ")" closing a substitution.

        @returns every simple command found, nested substitutions included
        """
        while self.position < len(self.text) and not self.closes_substitution():
            self.read_next()
        self.end_command()
        return self.commands

    def closes_substitution(self) -> bool:
        """Lets a child scanner hand the position back to its parent.

        @returns True when this scanner has just consumed its closing paren
        """
        if not self.inside_substitution or self.paren_depth or self.text[self.position] != ")":
            return False
        self.position += 1
        return True

    def read_next(self) -> None:
        """Dispatches on one character, because shell meaning depends on the first one."""
        char = self.text[self.position]
        if char == "\\":
            self.read_escape()
        elif char == "'":
            self.read_single_quoted()
        elif char == '"':
            self.read_double_quoted()
        elif char == "`":
            self.read_backticks()
        elif self.text.startswith("$(", self.position):
            self.read_substitution()
        elif char == "#" and self.word is None:
            self.skip_comment()
        elif char == "\n":
            self.read_newline()
        elif char in " \t":
            self.end_word()
            self.position += 1
        elif self.text.startswith("&>", self.position):
            self.position += 1
            self.read_redirect()
        elif char in "<>":
            self.read_redirect()
        elif char in ";&|()":
            self.read_operator(char)
        else:
            self.append(char)
            self.position += 1

    def append(self, text: str) -> None:
        """Starts a word on first use, so an empty quoted string still counts as one.

        @param text characters to add to the word in progress
        """
        self.word = (self.word or "") + text

    def read_escape(self) -> None:
        """A backslash newline joins lines; any other escape is the next character."""
        escaped = self.text[self.position + 1:self.position + 2]
        if escaped != "\n":
            self.append(escaped)
        self.position += 2

    def read_single_quoted(self) -> None:
        """Everything up to the next quote is literal, so nothing in it can run."""
        closing = self.text.find("'", self.position + 1)
        closing = len(self.text) if closing == -1 else closing
        self.append(self.text[self.position + 1:closing])
        self.position = closing + 1

    def read_double_quoted(self) -> None:
        """Substitutions run inside double quotes, so they are scanned, not skipped."""
        self.append("")
        self.position += 1
        while self.position < len(self.text):
            char = self.text[self.position]
            if char == '"':
                self.position += 1
                return
            if char == "\\":
                self.append(self.text[self.position + 1:self.position + 2])
                self.position += 2
            elif self.text.startswith("$(", self.position):
                self.read_substitution()
            elif char == "`":
                self.read_backticks()
            else:
                self.append(char)
                self.position += 1

    def read_substitution(self) -> None:
        """A child scanner finds the closing paren, past any quotes or heredocs inside."""
        child = ShellScanner(self.text, self.position + 2, inside_substitution=True)
        self.commands.extend(child.scan())
        self.append(self.text[self.position:child.position])
        self.position = child.position

    def read_backticks(self) -> None:
        """Backticks do not nest without escapes, so the body can be cut out first."""
        closing = BACKTICK_BODY.match(self.text, self.position + 1).end()
        body = self.text[self.position + 1:closing].replace("\\`", "`")
        self.commands.extend(mark_subshell(ShellScanner(body).scan()))
        self.append(self.text[self.position:closing + 1])
        self.position = closing + 1

    def skip_comment(self) -> None:
        """Comments may quote a banned command; the newline itself still ends the command."""
        newline = self.text.find("\n", self.position)
        self.position = len(self.text) if newline == -1 else newline

    def read_newline(self) -> None:
        """Heredoc bodies start on the line after their command."""
        self.end_command()
        self.position += 1
        self.read_heredoc_bodies()

    def read_operator(self, char: str) -> None:
        """Every control operator ends a command; repeats just end an empty one.

        @param char the operator character at the current position
        """
        self.end_command()
        if char == "(":
            self.paren_depth += 1
        if char == ")" and self.paren_depth:
            self.paren_depth -= 1
        self.position += 1

    def read_redirect(self) -> None:
        """Sets what the next word means. A bare number before it is a file descriptor."""
        if self.word is not None and self.word.isdigit():
            self.word = None
        self.end_word()
        operator = REDIRECT_OPERATOR.match(self.text, self.position).group()
        self.position += len(operator)
        if operator in ("<<", "<<-"):
            self.read_heredoc_delimiter(strip_tabs=operator == "<<-")
        elif operator == "<<<":
            self.word_role = WORD_IS_HERESTRING
        elif operator in WRITE_REDIRECTS:
            self.word_role = WORD_IS_REDIRECT_TARGET
        else:
            self.word_role = WORD_IS_INPUT_FILE

    def read_heredoc_delimiter(self, strip_tabs: bool) -> None:
        """Queues the body for the next newline, because more of this line may follow.

        @param strip_tabs True for <<-, whose closing line may be indented with tabs
        """
        match = HEREDOC_DELIMITER.match(self.text, self.position)
        if not match:
            return
        self.position = match.end()
        delimiter = re.sub(r"""['"\\]""", "", match.group(1))
        self.pending_heredocs.append((delimiter, strip_tabs, self.current))

    def read_heredoc_bodies(self) -> None:
        """Consumes bodies, so that their text is never mistaken for commands."""
        for delimiter, strip_tabs, command in self.pending_heredocs:
            lines = []
            while self.position < len(self.text):
                newline = self.text.find("\n", self.position)
                newline = len(self.text) if newline == -1 else newline
                line = self.text[self.position:newline]
                self.position = newline + 1
                if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                    break
                lines.append(line)
            command.heredocs.append("\n".join(lines))
        self.pending_heredocs = []

    def end_word(self) -> None:
        """Files the finished word by the role the last redirect gave it."""
        if self.word is None:
            return
        if self.word_role == WORD_IS_REDIRECT_TARGET:
            self.current.redirect_targets.append(self.word)
        elif self.word_role == WORD_IS_HERESTRING:
            self.current.heredocs.append(self.word)
        elif self.word_role == WORD_IS_ARGUMENT:
            self.current.words.append(self.word)
        self.word = None
        self.word_role = WORD_IS_ARGUMENT

    def end_command(self) -> None:
        """Keeps a command with no words, because `> file.ts` alone still writes."""
        self.end_word()
        self.word_role = WORD_IS_ARGUMENT
        if self.current.words or self.current.redirect_targets or self.current.heredocs:
            self.current.in_subshell = self.inside_substitution or self.paren_depth > 0
            self.commands.append(self.current)
        self.current = ShellCommand()


def mark_subshell(commands: list[ShellCommand]) -> list[ShellCommand]:
    """Flags commands scanned from text the scanner cannot tell is a subshell: backticks and nested shells.

    @param commands commands scanned from such text
    @returns the same commands, each marked as running in a subshell
    """
    for command in commands:
        command.in_subshell = True
    return commands


def is_guarded_program(word: str) -> bool:
    """Finds the real command behind a wrapper such as xargs or find -exec.

    @param word one word of the wrapper's arguments
    @returns True when the word names a program a rule looks at
    """
    name = os.path.basename(word)
    return name in GUARDED_PROGRAMS or bool(PYTHON_PROGRAM.fullmatch(name))


def command_words(words: list[str]) -> list[str]:
    """Strips what comes before the program without being it: keywords and assignments.

    @param words the command's words as scanned
    @returns the words from the program or its wrapper onwards
    """
    index = 0
    while index < len(words) and (words[index] in SHELL_RESERVED_WORDS or ASSIGNMENT.fullmatch(words[index])):
        index += 1
    return words[index:]


def effective_words(words: list[str], is_program: Callable[[str], bool] = is_guarded_program) -> list[str]:
    """Strips what runs a command without being it: keywords, assignments, wrappers.

    @param words the command's words as scanned
    @param is_program tells which word behind a wrapper is the program a rule looks at
    @returns the words from the program that does the work onwards
    """
    remaining = command_words(words)
    if not remaining or os.path.basename(remaining[0]) not in COMMAND_WRAPPERS:
        return remaining
    for position, word in enumerate(remaining[1:], 1):
        if is_program(word):
            return remaining[position:]
    return []


def nested_scripts(command: ShellCommand) -> list[str]:
    """Finds shell text that a command runs, which the scanner saw as plain strings.

    @param command a scanned command
    @returns the scripts given to a shell or to eval
    """
    words = effective_words(command.words)
    program = os.path.basename(words[0]) if words else ""
    if program == "eval":
        return [" ".join(words[1:])]
    if program not in SHELLS:
        return []
    inline = [words[index + 1] for index in range(1, len(words) - 1) if SHELL_COMMAND_FLAG.fullmatch(words[index])]
    return inline + command.heredocs


def expand_nested_shells(commands: Iterable[ShellCommand]) -> Iterator[ShellCommand]:
    """Walks commands so that `bash -c 'git reset --hard'` is judged like the bare command.

    @param commands scanned commands
    @returns those commands followed by whatever they run through a shell
    """
    for command in commands:
        yield command
        for script in nested_scripts(command):
            yield from expand_nested_shells(mark_subshell(ShellScanner(script).scan()))


def abbreviates(arg: str, flag: str) -> bool:
    """Matches a long flag the way git reads it: any unambiguous prefix, so `--no-verif` skips hooks too.

    A prefix git itself would refuse as ambiguous also counts, because blocking it costs nothing.

    @param arg one word of the command, with or without an =value
    @param flag the long flag in full
    @returns True when the word is that flag or a prefix of it
    """
    name = arg.split("=", 1)[0]
    return len(name) > 2 and flag.startswith(name)


@dataclass
class GitInvocation:
    """One git command, with the global options that change what its subcommand does kept apart."""

    subcommand: str = ""
    args: list[str] = field(default_factory=list)
    config_overrides: list[str] = field(default_factory=list)
    directories: list[str] = field(default_factory=list)


def split_git_invocation(args: list[str]) -> GitInvocation:
    """Separates global options, which can sit before the subcommand and carry overrides.

    @param args the words after `git`
    @returns the subcommand, its arguments, the -c / --config-env values and the -C directories
    """
    index = 0
    invocation = GitInvocation()
    while index < len(args) and args[index].startswith("-"):
        arg = args[index]
        if arg.startswith("--config-env="):
            invocation.config_overrides.append(arg.split("=", 1)[1])
        if arg in GIT_GLOBAL_FLAGS_WITH_VALUE:
            index += 1
            if arg in ("-c", "--config-env") and index < len(args):
                invocation.config_overrides.append(args[index])
            if arg == "-C" and index < len(args):
                invocation.directories.append(args[index])
        index += 1
    if index < len(args):
        invocation.subcommand, invocation.args = args[index], args[index + 1:]
    return invocation


def commit_skips_hooks(args: list[str]) -> bool:
    """Reads short flags, because -n hides in clusters such as -an and a value such as -m -n is not a flag.

    @param args the words after `git commit`
    @returns True when -n is a real flag
    """
    value_follows = False
    for arg in args:
        if value_follows:
            value_follows = False
            continue
        if arg == "--":
            return False
        if arg.startswith("--") or not arg.startswith("-"):
            continue
        for index, flag in enumerate(arg[1:], 1):
            if flag == "n":
                return True
            if flag in COMMIT_SHORT_FLAGS_WITH_VALUE:
                value_follows = index == len(arg) - 1
                break
    return False


def takes_push_value(arg: str) -> bool:
    """Tells a flag whose value is the next word from one that carries it after an = sign.

    @param arg one word after `git push`
    @returns True when the next word is this flag's value, not a remote or a refspec
    """
    if arg in PUSH_FLAGS_WITH_VALUE:
        return True
    return "=" not in arg and any(abbreviates(arg, flag) for flag in PUSH_FLAGS_WITH_VALUE)


def parse_push(args: list[str]) -> tuple[list[str], list[str]]:
    """Splits flags from positionals, so a push option's value is not read as a remote.

    @param args the words after `git push`
    @returns the flags and the positional words
    """
    flags: list[str] = []
    positionals: list[str] = []
    words = iter(args)
    for arg in words:
        if takes_push_value(arg):
            next(words, None)
        elif arg.startswith("-"):
            flags.append(arg)
        else:
            positionals.append(arg)
    return flags, positionals


def is_feature_destination(refspec: str, protected: list[str]) -> bool:
    """Accepts only a named branch: HEAD or a variable could turn out to be a shared one.

    @param refspec one refspec from the push
    @param protected the branches that take no force push
    @returns True when the destination is provably not shared
    """
    destination = refspec.rsplit(":", 1)[-1]
    if destination.startswith("refs/heads/"):
        destination = destination[len("refs/heads/"):]
    if not destination or destination in ("HEAD", "@") or "$" in destination:
        return False
    return destination not in protected


def is_force_flag(flag: str) -> bool:
    """Names the flags that overwrite the remote with no lease, in every spelling git accepts.

    @param flag one flag of the push
    @returns True for --force, --mirror, a prefix of either, or a short cluster holding -f
    """
    return abbreviates(flag, "--force") or abbreviates(flag, "--mirror") or bool(FORCE_SHORT_FLAG.fullmatch(flag))


def deleted_branches(flags: list[str], refspecs: list[str]) -> list[str]:
    """Finds what a push removes from the remote: a push can delete a branch without forcing anything.

    @param flags the flags of the push
    @param refspecs the positional words after the remote
    @returns the refspecs that delete their destination
    """
    if any(abbreviates(flag, "--delete") or DELETE_SHORT_FLAG.fullmatch(flag) for flag in flags):
        return refspecs
    return [refspec for refspec in refspecs if refspec.startswith(":") and refspec != ":"]


def check_push(args: list[str], protected: list[str]) -> str | None:
    """Allows force-with-lease on a named feature branch and no other forced push, and no deleting a protected branch.

    @param args the words after `git push`
    @param protected the branches that take no force push and no deletion
    @returns the block message, if any
    """
    flags, positionals = parse_push(args)
    refspecs = positionals[1:]
    branches = ", ".join(protected) or "none"
    message = FORCE_PUSH_MESSAGE.format(branches=branches)
    if any(is_force_flag(flag) for flag in flags) or any(refspec.startswith("+") for refspec in refspecs):
        return message
    if not all(is_feature_destination(refspec, protected) for refspec in deleted_branches(flags, refspecs)):
        return DELETE_BRANCH_MESSAGE.format(branches=branches)
    if not any(abbreviates(flag, "--force-with-lease") for flag in flags):
        return None
    if refspecs and all(is_feature_destination(refspec, protected) for refspec in refspecs):
        return None
    return message


def changes_hooks_path(subcommand: str, args: list[str], config_overrides: list[str]) -> bool:
    """Husky works through core.hooksPath, so changing it turns every hook off.

    @param subcommand the git subcommand
    @param args its arguments
    @param config_overrides -c / --config-env values
    @returns True when the command overrides or rewrites the setting
    """
    if any(override.lower().startswith("core.hookspath=") for override in config_overrides):
        return True
    if subcommand != "config" or GIT_CONFIG_READ_FLAGS & set(args):
        return False
    return len(args) > 1 and any(arg.lower() == "core.hookspath" for arg in args)


def check_git(args: list[str], protected: list[str]) -> str | None:
    """Applies the git rules to one invocation.

    @param args the words after `git`
    @param protected the branches that take no force push
    @returns the block message, if any
    """
    invocation = split_git_invocation(args)
    subcommand, subcommand_args = invocation.subcommand, invocation.args
    if changes_hooks_path(subcommand, subcommand_args, invocation.config_overrides):
        return HUSKY_MESSAGE
    no_verify = any(abbreviates(arg, "--no-verify") for arg in subcommand_args)
    if no_verify or (subcommand == "commit" and commit_skips_hooks(subcommand_args)):
        return SKIPPED_HOOKS_MESSAGE
    if subcommand == "reset" and any(abbreviates(arg, "--hard") for arg in subcommand_args):
        return HARD_RESET_MESSAGE
    if subcommand == "push":
        return check_push(subcommand_args, protected)
    return None


def environment_assignments(words: list[str]) -> list[str]:
    """Collects words that reach the environment, so `echo HUSKY=0` does not count.

    @param words the command's words as scanned
    @returns the prefix assignments, plus the arguments of env or export
    """
    assignments = []
    for position, word in enumerate(words):
        if ASSIGNMENT.fullmatch(word):
            assignments.append(word)
        elif word in ("env", "export"):
            return assignments + words[position + 1:]
        elif word not in SHELL_RESERVED_WORDS:
            break
    return assignments


def bypasses_husky(command_words: list[str], program: str, args: list[str]) -> bool:
    """Covers the bypasses that are not git flags: the environment and the hook files.

    @param command_words the command's words as scanned
    @param program the program that does the work
    @param args that program's arguments
    @returns True when the command disables husky
    """
    if any(HUSKY_ASSIGNMENT.fullmatch(word) for word in environment_assignments(command_words)):
        return True
    return program in HUSKY_REMOVERS and any(arg == ".husky" or ".husky/" in arg for arg in args)


def is_temp_path(path: str, temp_variables: frozenset[str] = frozenset()) -> bool:
    """Temp files are not source, whatever their extension.

    @param path a path as written in the command
    @param temp_variables names the same command set to a temp directory
    @returns True for a path under a temp directory or /dev
    """
    if path.startswith(TEMP_PATH_PREFIXES):
        return True
    variable = LEADING_VARIABLE.match(path)
    return bool(variable) and variable.group(1) in temp_variables


def find_temp_variables(commands: list[ShellCommand]) -> frozenset[str]:
    """Follows `S=/tmp/x; gh pr view > $S/body.md`, which agents write to hold a PR body.

    Without this the redirect target reads as a source path, and the agent is
    told to use an editor tool for a scratch file. A name also assigned anything
    else is left out, so a reassignment cannot borrow the exemption.

    @param commands every simple command of one Bash call, in order
    @returns the names assigned only temp directories
    """
    temp: set[str] = set()
    other: set[str] = set()
    for command in commands:
        for word in command.words:
            if not ASSIGNMENT.fullmatch(word):
                break
            name, value = word.split("=", 1)
            if is_temp_path(value, frozenset(temp - other)) or TEMP_DIRECTORY_COMMAND.search(value):
                temp.add(name)
            else:
                other.add(name)
    return frozenset(temp - other)


def is_source_path(path: str, temp_variables: frozenset[str] = frozenset()) -> bool:
    """Names what an editor tool should own. A log or a data dump stays a shell write.

    @param path a path as written in the command
    @param temp_variables names the same command set to a temp directory
    @returns True when a write to this path must go through Edit or Write
    """
    if is_temp_path(path, temp_variables):
        return False
    name = os.path.basename(path)
    extension = name.rsplit(".", 1)[-1].lower() if "." in name else ""
    return ".husky/" in path or name in SOURCE_FILE_NAMES or extension in SOURCE_EXTENSIONS


def edits_in_place(program: str, args: list[str], temp_variables: frozenset[str]) -> bool:
    """Blocks unless the target is provably temp, because `xargs sed -i` names no file at all.

    @param program the program that does the work
    @param args that program's arguments
    @param temp_variables names the same command set to a temp directory
    @returns True for an in-place edit outside a temp directory
    """
    sed_in_place = any(SED_IN_PLACE_FLAG.fullmatch(arg) or abbreviates(arg, "--in-place") for arg in args)
    in_place = (program in ("sed", "gsed") and sed_in_place) or (
        program == "perl" and any(PERL_IN_PLACE_FLAG.fullmatch(arg) for arg in args)
    )
    if not in_place:
        return False
    names_source = any(is_source_path(arg, temp_variables) for arg in args)
    return names_source or not any(is_temp_path(arg, temp_variables) for arg in args)


def code_writes_source(code: str) -> bool:
    """Needs a write call and a source path, so a read-only script runs freely.

    @param code the inline script
    @returns True when the script looks like it rewrites a source file
    """
    if not SCRIPTED_WRITE_CALL.search(code):
        return False
    return any(is_source_path(literal) for literal in PATH_LITERAL.findall(code))


def inline_code(words: list[str], heredocs: list[str]) -> list[str]:
    """Collects code given to an interpreter on the command line or on stdin.

    @param words the interpreter's command
    @param heredocs the command's heredoc bodies
    @returns each inline script
    """
    flagged = [words[index + 1] for index in range(1, len(words) - 1) if INLINE_CODE_FLAG.fullmatch(words[index])]
    return flagged + heredocs


def writes_source_from_shell(
    command: ShellCommand, program: str, words: list[str], temp_variables: frozenset[str]
) -> bool:
    """Applies each way of writing a source file from the shell.

    @param command the scanned command
    @param program the program that does the work
    @param words the words from that program onwards
    @param temp_variables names the same Bash call set to a temp directory
    @returns True when the command writes a source file
    """
    if any(is_source_path(target, temp_variables) for target in command.redirect_targets):
        return True
    if program == "tee" and any(is_source_path(word, temp_variables) for word in words[1:]):
        return True
    if edits_in_place(program, words[1:], temp_variables):
        return True
    if program not in ("perl", "ruby", "node", "bun", "deno") and not PYTHON_PROGRAM.fullmatch(program):
        return False
    return any(code_writes_source(code) for code in inline_code(words, command.heredocs))


def check_shell_command(command: ShellCommand, temp_variables: frozenset[str], protected: list[str]) -> str | None:
    """Applies the hook, history and scripted-write rules to one simple command.

    @param command the scanned command
    @param temp_variables names the same Bash call set to a temp directory
    @param protected the branches that take no force push
    @returns the block message, if any
    """
    words = effective_words(command.words)
    program = os.path.basename(words[0]) if words else ""
    if bypasses_husky(command.words, program, words[1:]):
        return HUSKY_MESSAGE
    message = check_git(words[1:], protected) if program == "git" else None
    if message:
        return message
    if writes_source_from_shell(command, program, words, temp_variables):
        return SCRIPTED_WRITE_MESSAGE
    return None


def start_directory(payload: dict) -> str:
    """Claude Code names the directory a command starts in; without one the workspace root is the safe guess.

    @param payload the PreToolUse payload
    @returns the absolute directory the Bash command starts in
    """
    directory = payload.get("cwd")
    return directory if isinstance(directory, str) and os.path.isabs(directory) else ROOT


def resolve_path(directory: str, path: str) -> str:
    """Follows a path from the directory a command runs in, as text only: nothing is read from disk.

    A path that starts with a variable cannot be placed, so it is kept as written and never joined to a
    known directory: `cd repos/backend && cd "$ROOT"` must not still look like the component repo.

    @param directory the directory the command runs in
    @param path a path as written in the command
    @returns the path the command means
    """
    path = os.path.expanduser(path)
    if os.path.isabs(path) or path.startswith(UNPLACEABLE_PATH_STARTS):
        return os.path.normpath(path)
    return os.path.normpath(os.path.join(directory, path))


def component_repo(path: str) -> str | None:
    """Names the component repo a path is in, counted from the workspace root.

    Counting from the root matters when the workspace itself sits under some other repos/ folder.

    @param path a resolved path, absolute or starting with a variable
    @returns the repo name, or None for the workspace root and anything else outside repos/<name>
    """
    if os.path.isabs(path):
        relative = os.path.relpath(os.path.realpath(path), os.path.realpath(ROOT))
        path = path if relative == ".." or relative.startswith("../") else relative
    match = COMPONENT_REPO_PATH.search(path)
    return match.group(1) if match else None


def change_directory(directory: str, start: str, program: str, args: list[str]) -> str:
    """Reads where one `cd` leads. A target that cannot be known lands outside every component repo.

    @param directory the directory the command runs in
    @param start the directory the Bash call started in
    @param program cd, pushd or popd
    @param args that program's arguments
    @returns the directory the commands after it run in
    """
    if program == "popd":
        return start
    targets = [arg for arg in args if not arg.startswith("-")]
    return resolve_path(directory, targets[0] if targets else "~")


def locate_commands(commands: list[ShellCommand], start: str) -> list[tuple[ShellCommand, str]]:
    """Pairs each command with the directory it runs in, by following each `cd` in order.

    A `cd` inside a subshell or a substitution lasts until the next command outside one, so
    `(cd repos/backend && ls); git add -A` is still seen at the root. No more of the shell is modelled.

    @param commands every simple command of one Bash call, in order
    @param start the directory the Bash call starts in
    @returns each command with its directory
    """
    located = []
    outer = start
    inner: str | None = None
    for command in commands:
        if not command.in_subshell:
            inner = None
        directory = outer if inner is None else inner
        located.append((command, directory))
        words = effective_words(command.words)
        program = words[0] if words else ""
        if program not in DIRECTORY_COMMANDS:
            continue
        moved = change_directory(directory, start, program, words[1:])
        if command.in_subshell:
            inner = moved
        else:
            outer = moved
    return located


def stages_everything(args: list[str]) -> bool:
    """Reads `git add` the way git does, so `-- .`, `./`, `*` and `--al` count like `-A` and `.`.

    `-u` is left alone: it stages tracked files only, so it cannot pick up repos/ or .scratch/.

    @param args the words after `git add`
    @returns True when the add takes in every file under the directory it runs in
    """
    separator = args.index("--") if "--" in args else len(args)
    flags = [arg for arg in args[:separator] if arg.startswith("-")]
    pathspecs = [arg for arg in args[:separator] if not arg.startswith("-")] + args[separator + 1:]
    if any(abbreviates(flag, "--all") or ADD_ALL_SHORT_FLAG.fullmatch(flag) for flag in flags):
        return True
    if any(abbreviates(flag, "--update") or ADD_UPDATE_SHORT_FLAG.fullmatch(flag) for flag in flags):
        return False
    return any(
        pathspec in WHOLE_TREE_PATHSPECS or os.path.normpath(pathspec) in WHOLE_TREE_PATHSPECS
        for pathspec in pathspecs
    )


def check_workspace_add(located: list[tuple[ShellCommand, str]]) -> str | None:
    """Only the workspace root must not stage everything: in a component repo it is fine.

    Decided by where the add runs, not by the command's text: `ls repos/ && git add -A` runs at the root.

    @param located each command with the directory it runs in
    @returns the block message, if any
    """
    for command, directory in located:
        words = effective_words(command.words)
        if not words or os.path.basename(words[0]) != "git":
            continue
        invocation = split_git_invocation(words[1:])
        if invocation.subcommand not in ADD_SUBCOMMANDS or not stages_everything(invocation.args):
            continue
        for git_directory in invocation.directories:
            directory = resolve_path(directory, git_directory)
        if component_repo(directory) is None:
            return WORKSPACE_ADD_MESSAGE
    return None


def check_bash(command: str, config: dict | None, start: str) -> str | None:
    """Runs every rule on every command. Only the `git add` rule exempts a component repo.

    @param command the raw Bash command
    @param config the config, or None when it cannot be read
    @param start the directory the Bash call starts in
    @returns the block message, if any
    """
    protected = shared_branches(config)
    shell_commands = list(expand_nested_shells(ShellScanner(command).scan()))
    temp_variables = find_temp_variables(shell_commands)
    for shell_command in shell_commands:
        message = check_shell_command(shell_command, temp_variables, protected)
        if message:
            return message
    located = locate_commands(shell_commands, start)
    return check_workspace_add(located) or check_migration_commands(located, config)


def makes_commits(command: str) -> bool:
    """Reads parsed commands, so a commit message that mentions `git merge` does not count.

    @param command the raw Bash command
    @returns True when the command runs a git subcommand that can create a commit
    """
    for shell_command in expand_nested_shells(ShellScanner(command).scan()):
        words = effective_words(shell_command.words)
        if words and os.path.basename(words[0]) == "git":
            if split_git_invocation(words[1:]).subcommand in COMMIT_MAKING_SUBCOMMANDS:
                return True
    return False


def note_session_commits(payload: dict, command: str) -> None:
    """Tells the Stop gate which commits are this session's, before the command creates them.

    A Ralph stage is skipped because the gate never fires inside one. Any failure
    is swallowed: this is bookkeeping, and a crash here would exit 1 on a command
    that passed every rule.

    @param payload the PreToolUse payload
    @param command the raw Bash command, already allowed
    """
    project_dir = os.environ.get("CLAUDE_PROJECT_DIR")
    session_id = payload.get("session_id")
    if os.environ.get("RALPH_STAGE") or not project_dir or not session_id:
        return
    try:
        note_command(project_dir, session_id, makes_commits(command))
    except Exception:
        return


def migration_directories(config: dict | None) -> dict[str, str]:
    """Finds the repos whose migrations are the maintainer's, so every other repo is left untouched.

    @param config the config, or None when it cannot be read
    @returns each repo that sets migrationsDir, with the folder as a path inside the repo
    """
    if config is None:
        return {}
    directories = {}
    for name in repo_names(config):
        folder = repo_field(name, "migrationsDir", config)
        relative = os.path.normpath(folder).strip("/") if isinstance(folder, str) and folder else ""
        if relative and relative != ".":
            directories[name] = relative
    return directories


def migration_folders(config: dict | None) -> list[str]:
    """Turns each repo's migrationsDir into a path fragment that matches the main clone and every worktree.

    @param config the config, or None when it cannot be read
    @returns fragments such as /repos/backend/db/migrations/, one per repo that sets the field
    """
    return [f"/repos/{name}/{relative}/" for name, relative in migration_directories(config).items()]


def is_migration_file_command(word: str) -> bool:
    """Finds the file command behind a wrapper, so `sudo rm` is read like `rm`.

    @param word one word of the wrapper's arguments
    @returns True when the word names a program that creates, changes or removes a file
    """
    return os.path.basename(word) in MIGRATION_FILE_COMMANDS


def writes_migration_file(command: ShellCommand, directory: str, folders: list[str]) -> bool:
    """Catches the shell ways to create, change or remove a migration file, which never reach Edit or Write.

    `cp` only writes its last argument, so copying a migration out to read it elsewhere passes.

    @param command the scanned command
    @param directory the directory the command runs in
    @param folders the migration folder fragments
    @returns True when the command writes into a migration folder, or moves or removes the folder itself
    """
    words = effective_words(command.words, is_migration_file_command)
    program = os.path.basename(words[0]) if words else ""
    targets = list(command.redirect_targets)
    if program in MIGRATION_FILE_COMMANDS:
        paths = [word for word in words[1:] if not word.startswith("-")]
        targets += paths[-1:] if program == "cp" else paths
    resolved = [resolve_path(directory, target) + "/" for target in targets]
    return any(folder in path for path in resolved for folder in folders)


def runs_migration_tool(words: list[str]) -> bool:
    """Matches the commands in MIGRATION_COMMANDS, whatever runs them: npm, npx, python, bundle, a full path.

    @param words the command's words as scanned
    @returns True when the command generates or runs migrations
    """
    names = [os.path.basename(word) for word in command_words(words)]
    if not names or names[0] in MIGRATION_COMMAND_READERS:
        return False
    for migration_command in MIGRATION_COMMANDS:
        remaining = iter(names)
        if all(word in remaining for word in migration_command.split()):
            return True
    return False


def names_migration_repo(words: list[str], directory: str, repos: set[str]) -> bool:
    """Limits the command rule to repos that set migrationsDir: a migration run anywhere else is not the guard's.

    @param words the command's words as scanned
    @param directory the directory the command runs in
    @param repos the repos that set migrationsDir
    @returns True when the command runs in one of those repos, or names one by path or by name
    """
    if component_repo(directory) in repos:
        return True
    return any(
        word in repos or component_repo(resolve_path(directory, word.rsplit("=", 1)[-1])) in repos for word in words
    )


def check_migration_commands(located: list[tuple[ShellCommand, str]], config: dict | None) -> str | None:
    """Keeps migrations the maintainer's from the shell too: Edit and Write are not the only way to one.

    @param located each command with the directory it runs in
    @param config the config, or None when it cannot be read
    @returns the block message, if any
    """
    repos = set(migration_directories(config))
    folders = migration_folders(config)
    if not repos:
        return None
    for command, directory in located:
        if writes_migration_file(command, directory, folders):
            return MIGRATION_MESSAGE
        if runs_migration_tool(command.words) and names_migration_repo(command.words, directory, repos):
            return MIGRATION_COMMAND_MESSAGE
    return None


def check_migration(path: str, config: dict | None) -> str | None:
    """Keeps migration files the maintainer's: an agent neither creates nor edits one.

    @param path the file an Edit or Write targets
    @param config the config, or None when it cannot be read
    @returns the block message, if any
    """
    if not path:
        return None
    absolute = os.path.abspath(path)
    if any(folder in absolute for folder in migration_folders(config)):
        return MIGRATION_MESSAGE
    return None


def main():
    payload = json.load(sys.stdin)
    tool_name = payload.get("tool_name")
    tool_input = payload.get("tool_input", {})
    message = None
    if tool_name == "Bash":
        command = tool_input.get("command", "")
        message = check_bash(command, read_config(), start_directory(payload))
        if not message:
            note_session_commits(payload, command)
    elif tool_name in ("Edit", "Write"):
        message = check_migration(tool_input.get("file_path", ""), read_config())
    if message:
        print(message, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
