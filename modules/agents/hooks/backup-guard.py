# Copyright (c) 2026 Bad3r

"""PreToolUse hook that keeps agent backups inside the scratch session dirs.

Agents copy files aside before they edit them and snapshot repositories with
branches and worktrees. Backups belong in the session's $TMPDIR, and git
history already keeps every commit. The hook denies a call that makes a backup
anywhere else and tells the agent what to do instead.

A backup is recognised by the shape of the call rather than by a suffix list:

- cp, mv, rsync, install, `cat >` and a local git clone whose target is the
  source name plus a decoration (foo.nix.pre-fix, dir-20261210), or that lands
  in a new directory that reads as a backup (pre-edit/, backups/);
- a new file or directory named like a backup (.bak, .orig, ~, -backup, or a
  backup word beside a date), also through Write, apply_patch and redirections;
- a tar, zip, 7z or git archive named like a backup or like an input plus a
  date or backup word, and every git bundle;
- in-place edits that keep a copy (sed -i.bak, perl -pi.bak) and the backup
  options of cp, mv, install, ln and rsync;
- branches, tags and pushed refs named like backups, branch copies, and
  worktrees named like snapshots.

Targets under the scratch sessions dir pass, and /tmp is left to scratch-guard.
The rules read command text only, apart from a few stat calls: whether a copy
destination is an existing directory, whether a new name such as
antigravity-backup has its bare sibling beside it, and whether a directory a
copy lands in belongs to a git work tree. A path built by an interpreter, a
variable set in an earlier call, or a command inside a parse error passes
unread; an unknown variable still compares with itself, as in cp "$f" "$f.bak".
"""

from __future__ import annotations

import json
import os
import posixpath
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, cast

if TYPE_CHECKING:
    from collections.abc import Callable, Iterable, Iterator

    from tree_sitter import Node

SCRATCH = sys.argv[1] if len(sys.argv) > 1 else "/data/agents"
SESSIONS = posixpath.join(SCRATCH, "sessions")
SESSION_ID = re.compile(r"[A-Za-z0-9-]+")
CLAUDE_SCRATCH = re.compile(re.escape(SCRATCH) + r"/claude-\d+(?:/|$)")
# Stands in for a word the hook cannot resolve, so argument positions hold.
UNKNOWN = "\0"

# Words that can create, copy or archive something; anything else passes
# without loading the parser.
TRIGGER = re.compile(
    r"\b(?:cp|mv|rsync|install|ln|cat|tee|dd|tar|bsdtar|zip|7z[az]?|git|sed|perl|mkdir|touch"
    r"|apply_patch)\b|>"
)

DATE = re.compile(
    r"(?<!\d)(?:19|20)\d{2}-?(?:0[1-9]|1[0-2])-?(?:0[1-9]|[12]\d|3[01])(?!\d)"
    r"|(?<!\d)1\d{9}(?:\d{3})?(?!\d)"
)
SUFFIX = re.compile(
    r"(?:\.(?:bak|bk|backup|orig|old|save?|prev)|[-_](?:bak|bk|orig|old)|~)"
    r"\d*(?:[._-]\d+)*$",
    re.IGNORECASE,
)
TOKEN_SPLIT = re.compile(r"[._\-\s~]+")
BACKUP_WORDS = frozenset(
    {
        "bak",
        "bk",
        "backup",
        "backups",
        "orig",
        "original",
        "old",
        "save",
        "saved",
        "prev",
        "previous",
        "snapshot",
        "snapshots",
        "copy",
    }
)
DECORATION_WORDS = BACKUP_WORDS | {"pre", "before", "keep"}
# Words that mark a directory or ref as a snapshot rather than a working copy.
DIR_WORDS = (BACKUP_WORDS - {"copy"}) | {"pre", "before"}
REF_WORDS = BACKUP_WORDS - {"copy", "original", "prev", "previous"}
# Whole directory names that hold copies wherever they sit (backups/, old/).
SNAPSHOT_DIRS = DIR_WORDS - {"pre", "before", "original"}
REVISION = re.compile(r"(?:r|v|rev)?\d+", re.IGNORECASE)
DATE_MARK = "\x01"
ARCHIVE_EXTENSIONS = re.compile(
    r"(?:\.(?:tar|cpio))?\.(?:gz|tgz|xz|txz|zst|tzst|bz2|tbz2?|lz4|lzma|z|7z|zip|tar|cpio|bundle)$",
    re.IGNORECASE,
)
# Git hook names, whose pre- is no snapshot (pre-commit.d/).
GIT_HOOKS = frozenset(
    {
        "pre-commit",
        "pre-push",
        "pre-rebase",
        "pre-receive",
        "pre-merge-commit",
        "pre-applypatch",
        "pre-auto-gc",
    }
)
WORK_PREFIXES = frozenset(
    {"feat", "fix", "refactor", "chore", "docs", "test", "ci", "perf", "build", "style", "revert"}
)
REF_NAMESPACES = frozenset(
    {"backup", "backups", "bak", "bk", "old", "snapshot", "snapshots", "save"}
)

REPO_HINT = (
    " Git history and the reflog already keep every commit."
    " Save staged changes with `git diff --cached --binary --no-textconv --no-ext-diff`"
    " and unstaged changes with `git diff --binary --no-textconv --no-ext-diff`."
    " Write each patch to a separate new file under"
    " $TMPDIR. Copy any untracked files you need there too."
)
ASK_HINT = (
    " If this is not a backup, ask the user before retrying under another name;"
    " a backup the user asked for is theirs to run."
)
TRACKED_HINT = (
    " For a file git tracks, history preserves the committed version."
    " Save uncommitted changes separately."
)


@dataclass
class Context:
    """What the hook knows about where a command runs."""

    cwd: str | None
    session: str
    home: str
    variables: dict[str, str] = field(default_factory=dict[str, str])
    stack: list[str | None] = field(default_factory=list[str | None])
    # Directories made earlier in the same call, which a later copy may enter.
    created: set[str] = field(default_factory=set[str])
    # False inside a loop's second pass, so nested loops cannot double each other.
    repeat: bool = True

    def at(self, cwd: str | None) -> Context:
        """The same context in another working directory."""
        return Context(
            cwd, self.session, self.home, self.variables, self.stack, self.created, self.repeat
        )

    def fork(self) -> Context:
        """A subshell's context: its cd and assignments stay inside it."""
        return Context(
            self.cwd,
            self.session,
            self.home,
            dict(self.variables),
            list(self.stack),
            self.created,
            self.repeat,
        )

    def is_dir(self, path: str) -> bool:
        """Tell whether a path is a directory now or was made earlier in the call."""
        return path in self.created or Path(path).is_dir()


@dataclass
class Segment:
    """A piece of a shell word; quoted pieces never take part in brace expansion."""

    text: str
    quoted: bool


class UnresolvedError(Exception):
    """A word whose value the hook cannot know from the command text."""


class DeniedError(Exception):
    """A backup outside the session dir, with the reason for the agent."""


def allowed(path: str) -> bool:
    """Tell whether a resolved path sits in a session dir or under /tmp."""
    # /tmp is scratch-guard's to police; claude-<uid> holds Claude Code's scratchpads.
    roots = (SESSIONS, "/tmp")  # noqa: S108
    if any(path == root or path.startswith(root + "/") for root in roots):
        return True
    return bool(CLAUDE_SCRATCH.match(path))


def absolute(path: str, ctx: Context) -> str | None:
    """Resolve a path against the tracked working directory."""
    if UNKNOWN in path or not path:
        return None
    if not posixpath.isabs(path):
        if ctx.cwd is None:
            return None
        path = posixpath.join(ctx.cwd, path)
    # normpath keeps exactly two leading slashes, which Linux reads as one.
    return "/" + posixpath.normpath(path).lstrip("/")


def tokens(name: str) -> list[str]:
    """Lowercase name parts split on separators."""
    return [token for token in TOKEN_SPLIT.split(name.lower()) if token]


def dated_word(name: str, words: frozenset[str]) -> bool:
    """Tell whether one of the words sits right beside a date in a name."""
    parts = tokens(DATE.sub(f".{DATE_MARK}.", name))
    return any(
        part == DATE_MARK
        and any(0 <= near < len(parts) and parts[near] in words for near in (index - 1, index + 1))
        for index, part in enumerate(parts)
    )


def backup_name(name: str) -> bool:
    """Tell whether a name reads as a backup on its own.

    A date must sit beside the backup word: 2026-12-10-restic-backup.md is a
    post about backups, while config-backup-20261210 is one.
    """
    return bool(SUFFIX.search(name)) or dated_word(name, BACKUP_WORDS - {"copy"})


def backup_dir_name(name: str) -> bool:
    """Tell whether a new directory a copy lands in reads as a backup dir."""
    parts = tokens(name)
    return backup_name(name) or bool(parts and (parts[0] in DIR_WORDS or parts[-1] in DIR_WORDS))


def in_work_tree(path: str) -> bool:
    """Tell whether a path sits inside a git work tree."""
    # A worktree's .git is a file; an empty .git directory is no repository.
    return any(
        (parent / ".git").is_file() or (parent / ".git" / "HEAD").is_file()
        for parent in (Path(path), *Path(path).parents)
    )


def holds_copies(path: str, ctx: Context, *, landing: bool) -> bool:
    """Tell whether a directory on a copy's way reads as a snapshot dir.

    Only the directory the copy lands in and directories new in this call
    count, so a worktree or project directory on the way never does. Inside a
    repository, outside the topic dirs, only a new plain snapshot name counts
    (backups/, old/): restic-backup/, pre-commit.d/ and __snapshots__/ are
    directories of the project.
    """
    fresh = path in ctx.created or not Path(path).is_dir()
    if not (landing or fresh):
        return False
    name = posixpath.basename(path)
    if in_work_tree(path) and not path.startswith(SCRATCH + "/"):
        return fresh and snapshot_dir(name)
    return snapshot_dir(name) or aside_dir(name)


def aside_dir(name: str) -> bool:
    """Tell whether a directory name ends in a backup word or starts with pre or before.

    core-before/ and storage-review-snapshot/ hold copies even inside a
    repository, where backup-guard/ names a directory of its own.
    """
    parts = tokens(name)
    if "-".join(parts[:2]) in GIT_HOOKS or "-".join(parts[:3]) in GIT_HOOKS:
        return False
    return bool(parts) and (parts[-1] in DIR_WORDS or parts[0] in {"pre", "before"})


def snapshot_dir(name: str) -> bool:
    """Tell whether a directory name holds copies wherever it sits."""
    # __snapshots__/ belongs to a test runner.
    if name.startswith("__"):
        return False
    words = [token for token in tokens(name) if not token.isdigit()]
    return backup_name(name) or (bool(words) and all(word in SNAPSHOT_DIRS for word in words))


def decoration(text: str, words: frozenset[str] = DECORATION_WORDS) -> bool:
    """Tell whether added name text carries a backup word or a date."""
    return bool(set(tokens(text)) & words) or bool(DATE.search(text))


def decorated(target: str, source: str) -> bool:
    """Tell whether a target name is the source name plus a backup decoration."""
    if not source or len(target) <= len(source):
        return False
    stem, dot, extension = source.rpartition(".")
    has_extension = bool(dot and stem)
    if target.startswith(source):
        rest = target[len(source) :]
        if rest.startswith("~") or decoration(rest):
            return True
        # A revision number keeps a copy (restore.sh.r2); any other second
        # extension gives the file a type (app.js.map, README.md).
        # libfoo.so.1 is a shared library's version, not a copy.
        return rest[0] == "." and bool(REVISION.fullmatch(rest[1:])) and extension != "so"
    suffix = dot + extension
    if has_extension and target.startswith(stem) and target.endswith(suffix):
        middle = target[len(stem) : len(target) - len(suffix)]
        # run-tests.vm-copy.sh is a variant beside run-tests.sh, not a backup of it.
        words = DECORATION_WORDS - {"copy"}
        if middle[0] != ".":
            words -= {"keep"}
        return middle[0] in "._-" and decoration(middle, words)
    return False


def sibling_copy(path: str) -> bool:
    """Tell whether a new name is an existing sibling's name plus a backup word or date."""
    directory, name = posixpath.split(path.rstrip("/"))
    # A file that already exists is being edited, not set aside (iptables-save);
    # in a repository, restic-backup/ beside restic.nix is a module of its own.
    if Path(path).exists() or (in_work_tree(directory) and not path.startswith(SCRATCH + "/")):
        return False
    for separator in re.finditer(r"[._-]", name):
        base, rest = name[: separator.start()], name[separator.start() :]
        # restic-backup.nix beside restic/ is a file of its own type, not a copy.
        words = [token for token in tokens(rest) if not token.isdigit()]
        named = bool(words) and words[-1] in DIR_WORDS
        if base.strip(".") and named and Path(directory, base).exists():
            return True
    return False


def copy_reason(target: str, source: str, ctx: Context) -> str:
    """The deny reason for a backup copy."""
    return (
        f"`{target}` looks like a backup of `{source}`. Keep backups under $TMPDIR"
        f" ({ctx.session}) and nowhere else." + TRACKED_HINT + ASK_HINT
    )


def check_copy(target: str, source: str, ctx: Context, *, move: bool = False) -> None:
    """Deny a copy or move whose target reads as a backup of its source.

    A move leaves one copy, so only a move into a new directory right beside
    the source (deck.pptx into pre-migration/) counts as setting it aside.
    """
    # A copy out of the session dir promotes a result; it is not a backup.
    if allowed(target) or allowed(source):
        return
    target_name = posixpath.basename(target)
    source_name = posixpath.basename(source.rstrip("/"))
    if target_name != source_name and (
        decorated(target_name, source_name) or backup_name(target_name)
    ):
        raise DeniedError(copy_reason(target, source, ctx))
    if target_name != source_name:
        return
    target_dir = posixpath.dirname(target)
    source_dir = posixpath.dirname(source.rstrip("/")) or "/"
    shared = posixpath.commonpath([target_dir, source_dir])
    relative = posixpath.relpath(target_dir, shared)
    parts = [] if relative == "." else relative.split("/")
    if move and (len(parts) != 1 or shared != source_dir):
        return
    if any(
        holds_copies(
            posixpath.join(shared, *parts[: index + 1]), ctx, landing=index == len(parts) - 1
        )
        for index in range(len(parts))
    ):
        raise DeniedError(copy_reason(target, source, ctx))


def check_created(path: str, ctx: Context) -> None:
    """Deny a new file or directory named like a backup."""
    if allowed(path):
        return
    if backup_name(posixpath.basename(path.rstrip("/"))) or sibling_copy(path):
        raise DeniedError(
            f"`{path}` is named like a backup. Keep backups under $TMPDIR ({ctx.session})"
            " and nowhere else." + TRACKED_HINT + ASK_HINT
        )


# Words


def brace_expand(text: str, limit: int = 64) -> list[str]:
    """Expand comma braces; quoted braces were escaped before this runs."""
    depth, start = 0, -1
    for index, char in enumerate(text):
        if char == "{":
            if depth == 0:
                start = index
            depth += 1
        elif char == "}" and depth:
            depth -= 1
            parts = split_top(text[start + 1 : index]) if depth == 0 else []
            if len(parts) > 1:
                prefix, suffix = text[:start], text[index + 1 :]
                out: list[str] = []
                for part in parts:
                    out.extend(brace_expand(prefix + part + suffix, limit))
                    if len(out) > limit:
                        raise UnresolvedError
                return out
    return [text]


def split_top(inner: str) -> list[str]:
    """Split brace contents on commas outside nested braces."""
    parts: list[str] = []
    current: list[str] = []
    depth = 0
    for char in inner:
        if char == "," and depth == 0:
            parts.append("".join(current))
            current = []
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        current.append(char)
    parts.append("".join(current))
    return parts


# Private-use stand-ins keep quoted brace characters out of brace expansion.
HIDE = str.maketrans({"{": "", "}": "", ",": ""})
SHOW = str.maketrans({"": "{", "": "}", "": ","})


def node_text(node: Node) -> str:
    """The source text of a node."""
    return (node.text or b"").decode("utf-8", "replace")


def lookup(name: str, ctx: Context) -> str:
    """The value of a variable the hook can know."""
    if name in ctx.variables:
        return ctx.variables[name]
    if name == "HOME":
        return ctx.home
    if name == "TMPDIR":
        return ctx.session
    if name == "PWD" and ctx.cwd is not None:
        return ctx.cwd
    # An unknown variable keeps its name, so cp "$f" "$f.bak" still compares.
    return f"{UNKNOWN}{name}{UNKNOWN}"


def segments(node: Node, ctx: Context) -> Iterator[Segment]:
    """The literal pieces of a word node."""
    kind = node.type
    if kind == "word":
        yield from unescape_word(node_text(node))
    elif kind == "number":
        yield Segment(node_text(node), quoted=False)
    elif kind == "raw_string":
        yield Segment(node_text(node)[1:-1], quoted=True)
    elif kind == "string":
        yield from string_segments(node, ctx)
    elif kind in {"simple_expansion", "expansion"}:
        yield Segment(expansion(node, ctx), quoted=True)
    elif kind == "concatenation":
        for child in node.children:
            yield from segments(child, ctx)
    else:
        raise UnresolvedError


def string_segments(node: Node, ctx: Context) -> Iterator[Segment]:
    """The pieces of a double-quoted string."""
    source = node.text or b""
    end = 0
    for child in node.children:
        # Tree-sitter leaves literal newlines between string_content nodes.
        start = child.start_byte - node.start_byte
        if start > end:
            yield Segment(source[end:start].decode("utf-8", "replace"), quoted=True)
        end = child.end_byte - node.start_byte
        if child.type == "string_content":
            text = re.sub(r'\\(?:([$`"\\])|\n)', r"\1", node_text(child))
            yield Segment(text, quoted=True)
        elif child.type in {"simple_expansion", "expansion"}:
            yield Segment(expansion(child, ctx), quoted=True)
        elif child.type != '"':
            raise UnresolvedError


def unescape_word(text: str) -> Iterator[Segment]:
    """Split an unquoted word into plain text and backslash-escaped characters."""
    plain: list[str] = []
    index = 0
    while index < len(text):
        char = text[index]
        if char == "\\" and index + 1 < len(text):
            if plain:
                yield Segment("".join(plain), quoted=False)
                plain = []
            if text[index + 1] != "\n":
                yield Segment(text[index + 1], quoted=True)
            index += 2
            continue
        plain.append(char)
        index += 1
    if plain:
        yield Segment("".join(plain), quoted=False)


def expansion(node: Node, ctx: Context) -> str:
    """The value of a plain parameter expansion; anything with operators is unresolved."""
    names = [child for child in node.children if child.type == "variable_name"]
    punctuation = {"variable_name", "$", "}"}
    others = [
        child
        for child in node.children
        if child.type not in punctuation and node_text(child) != "${"
    ]
    if len(names) != 1 or others:
        raise UnresolvedError
    return lookup(node_text(names[0]), ctx)


def word_values(node: Node, ctx: Context) -> list[str]:
    """The strings a word expands to, after tilde and brace expansion."""
    parts = list(segments(node, ctx))
    if parts and not parts[0].quoted and (parts[0].text == "~" or parts[0].text.startswith("~/")):
        parts[0] = Segment(ctx.home + parts[0].text[1:], quoted=False)
    joined = "".join(part.text.translate(HIDE) if part.quoted else part.text for part in parts)
    return [value.translate(SHOW) for value in brace_expand(joined)]


# Argument parsing

type Options = list[tuple[str, str | None]]


def split_options(
    args: list[str], short_values: str, long_values: frozenset[str] = frozenset()
) -> tuple[list[str], Options]:
    """Positionals and (option, value) pairs for a GNU-style argument list."""
    positionals: list[str] = []
    options: Options = []
    index = 0
    while index < len(args):
        word = args[index]
        index += 1
        if word == "--":
            positionals.extend(args[index:])
            break
        if word.startswith("--"):
            name, equals, value = word.partition("=")
            if not equals and name in long_values:
                options.append((name, args[index] if index < len(args) else None))
                index += 1
            else:
                options.append((name, value if equals else None))
        elif word.startswith("-") and word != "-":
            letters = word[1:]
            for position, letter in enumerate(letters):
                if letter in short_values:
                    attached = letters[position + 1 :]
                    if attached:
                        options.append(("-" + letter, attached))
                    else:
                        options.append(("-" + letter, args[index] if index < len(args) else None))
                        index += 1
                    break
                options.append(("-" + letter, None))
        else:
            positionals.append(word)
    return positionals, options


def has(options: Options, *names: str) -> bool:
    """Tell whether any of the named options is present."""
    return any(name in names for name, _ in options)


def value_of(options: Options, *names: str) -> str | None:
    """The last value given to any of the named options."""
    found = None
    for name, value in options:
        if name in names:
            found = value
    return found


def skip_options(args: list[str], with_value: set[str]) -> int:
    """How many leading option words a wrapper consumes."""
    index = 0
    while index < len(args) and args[index].startswith("-") and args[index] != "-":
        word = args[index]
        index += 1
        if word == "--":
            break
        if word in with_value:
            index += 1
    return index


def skip_env(args: list[str], ctx: Context) -> int:
    """How many words env consumes before its command; follows -C."""
    index = 0
    while index < len(args):
        word = args[index]
        if word in {"-u", "--unset"}:
            index += 2
        elif word in {"-C", "--chdir"} and index + 1 < len(args):
            ctx.cwd = absolute(args[index + 1], ctx)
            index += 2
        elif word.startswith("--chdir="):
            ctx.cwd = absolute(word.partition("=")[2], ctx)
            index += 1
        elif word.startswith(("-S", "--split-string")):
            return len(args)
        elif word.startswith("-") or ("=" in word and word.partition("=")[0].isidentifier()):
            index += 1
        else:
            break
    return index


WRAPPER_VALUES = {
    "sudo": {
        "-u",
        "-g",
        "-C",
        "-D",
        "-h",
        "-p",
        "-r",
        "-t",
        "-U",
        "-T",
        "--user",
        "--group",
        "--chdir",
    },
    "doas": {"-u", "-C"},
    "run0": {"-u", "-g", "-D", "--user", "--group", "--chdir", "--unit", "--property"},
    "nice": {"-n", "--adjustment"},
    "ionice": {"-c", "-n", "-p", "-P", "-u"},
    "stdbuf": {"-i", "-o", "-e"},
    "command": set[str](),
    "time": {"-f", "-o", "--format", "--output"},
}


def follow_chdir(options: list[str], ctx: Context) -> None:
    """Apply sudo -D and run0 --chdir to the wrapped command's directory."""
    for index, word in enumerate(options):
        if word in {"-D", "--chdir"} and index + 1 < len(options):
            ctx.cwd = absolute(options[index + 1], ctx)
        elif word.startswith("--chdir="):
            ctx.cwd = absolute(word.partition("=")[2], ctx)


def unwrap(argv: list[str], ctx: Context) -> list[str]:
    """Drop wrappers that run the rest of the line as a local command."""
    index = 0
    while index < len(argv):
        name = posixpath.basename(argv[index])
        rest = argv[index + 1 :]
        if name == "command" and rest[:1] and rest[0] in {"-v", "-V"}:
            return []
        if name in WRAPPER_VALUES:
            skipped = skip_options(rest, WRAPPER_VALUES[name])
            if name in {"sudo", "run0"}:
                follow_chdir(rest[:skipped], ctx)
            index += 1 + skipped
        elif name in {"nohup", "exec", "chronic", "builtin"}:
            index += 1
        elif name == "timeout":
            index += 2 + skip_options(rest, {"-k", "-s", "--kill-after", "--signal"})
        elif name == "env":
            index += 1 + skip_env(rest, ctx)
        elif name == "nix" and rest[:1] and rest[0] in {"develop", "shell"}:
            marks = [i for i, word in enumerate(rest) if word in {"-c", "--command"}]
            if not marks:
                return []
            index += 2 + marks[0]
        else:
            break
    return argv[index:]


# Command rules

RSYNC_VALUES = frozenset(
    {
        "--rsh",
        "--filter",
        "--exclude",
        "--include",
        "--exclude-from",
        "--include-from",
        "--files-from",
        "--temp-dir",
        "--backup-dir",
        "--suffix",
        "--chmod",
        "--chown",
        "--log-file",
        "--partial-dir",
        "--compare-dest",
        "--copy-dest",
        "--link-dest",
        "--remote-option",
        "--password-file",
        "--port",
        "--timeout",
        "--max-size",
        "--min-size",
        "--bwlimit",
        "--out-format",
        "--info",
        "--debug",
        "--iconv",
    }
)
COPY_VALUES = frozenset({"--target-directory", "--suffix", "--group", "--mode", "--owner"})


REMOTE = re.compile(r"^[^/]*:")


def copy_operands(args: list[str], tool: str) -> tuple[list[str], str, Options] | None:
    """The sources, destination and options of cp, mv, install or rsync."""
    if tool == "rsync":
        positionals, options = split_options(args, "efBTM", RSYNC_VALUES)
    else:
        positionals, options = split_options(args, "tSgmo", COPY_VALUES)
    # rsync's -t keeps timestamps; only the coreutils tools take a target directory.
    target_dir = None if tool == "rsync" else value_of(options, "-t", "--target-directory")
    if target_dir is not None:
        return positionals, target_dir, options
    if len(positionals) >= 2:  # noqa: PLR2004
        return positionals[:-1], positionals[-1], options
    return None


def backup_option_reason(where: str, ctx: Context) -> str:
    """The deny reason for a copy tool's backup option."""
    return (
        f"The backup option keeps the old copy of each target in `{where}`."
        f" Drop it, and keep any backup under $TMPDIR ({ctx.session})." + ASK_HINT
    )


def backup_enabled(options: Options) -> bool:
    """Tell whether coreutils backup options are on; --backup=none wins over -S."""
    if value_of(options, "--backup") in {"none", "off"}:
        return False
    return has(options, "-b", "--backup", "-S", "--suffix")


def check_backup_option(options: Options, destination: str, tool: str, ctx: Context) -> None:
    """Deny a copy tool's backup option when the old copies land outside scratch."""
    if tool != "rsync":
        if backup_enabled(options) and not allowed(destination):
            raise DeniedError(backup_option_reason(destination, ctx))
        return
    backup_dir = value_of(options, "--backup-dir")
    if backup_dir is not None:
        # rsync reads a relative --backup-dir against the destination.
        where = absolute(posixpath.join(destination, backup_dir), ctx)
        if where is not None and not allowed(where):
            raise DeniedError(backup_option_reason(where, ctx))
    elif has(options, "-b", "--backup") and not allowed(destination):
        raise DeniedError(backup_option_reason(destination, ctx))


def check_copy_command(args: list[str], ctx: Context, tool: str) -> None:
    """Check cp, mv, install and rsync: backup options and backup-named targets."""
    if tool == "install" and any(word in {"-d", "--directory"} for word in args):
        check_names(args, ctx, mkdir=True)
        return
    operands = copy_operands(args, tool)
    if operands is None:
        return
    sources, destination, options = operands
    if tool == "rsync" and (has(options, "-n", "--dry-run", "--list-only")):
        return
    if tool == "rsync" and REMOTE.match(destination):
        return
    resolved = absolute(destination, ctx)
    if resolved is None:
        check_unresolved_copy(sources, destination, ctx)
        return
    check_backup_option(options, resolved, tool, ctx)
    if allowed(resolved):
        return
    into = (
        (tool != "rsync" and has(options, "-t", "--target-directory"))
        or len(sources) > 1
        or (
            not (tool != "rsync" and has(options, "-T", "--no-target-directory"))
            and (destination.endswith("/") or ctx.is_dir(resolved))
        )
    )
    for source in sources:
        if into and has(options, "--parents"):
            # cp --parents keeps the source's own path under the destination.
            source_path = absolute(source, ctx)
            if source_path is not None:
                check_copy(posixpath.join(resolved, source.lstrip("/")), source_path, ctx)
            continue
        check_copy_source(source, resolved, ctx, tool=tool, into=into)


def shown(word: str) -> str:
    """A word with its unknown variables written back as $name."""
    return re.sub(f"{UNKNOWN}(\\w*){UNKNOWN}", r"$\1", word).replace(UNKNOWN, "?")


def check_unresolved_copy(sources: list[str], destination: str, ctx: Context) -> None:
    """Judge a copy named through an unknown variable, as in cp "$f" "$f.bak"."""
    folder = absolute(posixpath.dirname(destination) or ".", ctx)
    if len(sources) != 1 or folder is None or allowed(folder):
        return
    target = posixpath.basename(destination)
    source = posixpath.basename(sources[0].rstrip("/"))
    if target != source and (decorated(target, source) or backup_name(target)):
        raise DeniedError(copy_reason(shown(destination), shown(sources[0]), ctx))


def check_copy_source(source: str, resolved: str, ctx: Context, *, tool: str, into: bool) -> None:
    """Check where one source of a copy lands."""
    contents = tool == "rsync" and source.endswith("/")
    if tool == "rsync" and REMOTE.match(source):
        # Only the name of a remote source is known; judge it as if it sat beside the target.
        remote = posixpath.basename(REMOTE.sub("", source).rstrip("/"))
        parent = resolved if into else posixpath.dirname(resolved)
        source_path = posixpath.join(parent, remote) if remote else None
    else:
        source_path = absolute(source, ctx)
    if source_path is None:
        if not into or contents:
            check_created(resolved, ctx)
        return
    if contents or (into and tool == "rsync" and REMOTE.match(source)):
        # rsync src/ dest/ fills dest with src's contents, and a remote source
        # has no local directory to compare: the destination's name decides.
        if not allowed(source_path) and holds_copies(resolved, ctx, landing=True):
            raise DeniedError(copy_reason(resolved, source_path, ctx))
        if contents:
            check_copy(resolved, source_path, ctx)
            return
    target = posixpath.join(resolved, posixpath.basename(source_path)) if into else resolved
    check_copy(target, source_path, ctx, move=tool == "mv")


def check_ln(args: list[str], ctx: Context) -> None:
    """Check ln for its backup options."""
    positionals, options = split_options(args, "St", frozenset({"--suffix", "--target-directory"}))
    if not positionals or not backup_enabled(options):
        return
    directory = value_of(options, "-t", "--target-directory")
    # ln TARGET alone makes the link, and its backup, in the working directory.
    if directory is None and len(positionals) == 1:
        directory = "."
    target = absolute(directory or positionals[-1], ctx)
    if target is not None and not allowed(target):
        raise DeniedError(
            f"The backup option keeps the old link beside `{target}`. Drop it." + ASK_HINT
        )


PERL_DIGITS = {"0": re.compile(r"x[0-9A-Fa-f]*|[0-7]*"), "l": re.compile(r"[0-7]*")}


@dataclass
class InPlace:
    """What an in-place editor's arguments say."""

    script_letters: str
    attached_letters: str
    suffix: str | None = None
    has_script: bool = False
    skip_next: bool = False
    files: list[str] = field(default_factory=list[str])

    def short(self, letters: str) -> None:
        """Read one cluster of short options."""
        position = 0
        while position < len(letters):
            letter = letters[position]
            position += 1
            if letter == "i":
                self.suffix = letters[position:] or self.suffix
                return
            if letter in self.script_letters:
                self.has_script = True
                self.skip_next = position == len(letters)
                return
            if letter in "0l" and letter in self.attached_letters:
                # perl -0 and -l take optional digits, then more letters (-0777pi.bak).
                digits = PERL_DIGITS[letter].match(letters, position)
                position = digits.end() if digits else position
            elif letter in self.attached_letters:
                return

    def read(self, args: list[str]) -> None:
        """Read a whole argument list."""
        words = iter(args)
        for word in words:
            if self.skip_next:
                self.skip_next = False
            elif word == "--":
                self.files.extend(words)
                break
            elif word.startswith("--in-place="):
                self.suffix = word.partition("=")[2] or self.suffix
            elif word in {"--expression", "--file"}:
                self.has_script = self.skip_next = True
            elif word.startswith(("--expression=", "--file=")):
                self.has_script = True
            elif word.startswith("-") and not word.startswith("--") and word != "-":
                self.short(word[1:])
            elif not word.startswith("-"):
                self.files.append(word)
        if not self.has_script:
            self.files = self.files[1:]


def check_in_place(args: list[str], ctx: Context, script_letters: str, attached: str) -> None:
    """Check sed and perl for an in-place edit that keeps a suffixed copy."""
    reader = InPlace(script_letters, attached)
    reader.read(args)
    suffix, files = reader.suffix, reader.files
    if not suffix:
        return
    for name in files:
        path = absolute(name, ctx)
        if path is None:
            continue
        # GNU sed and perl put each * in the suffix to the file's name, and a
        # suffix with a slash names a path of its own.
        backup = (
            suffix.replace("*", posixpath.basename(path))
            if "*" in suffix
            else posixpath.basename(path) + suffix
        )
        where = (
            absolute(backup, ctx)
            if "/" in backup
            else posixpath.join(posixpath.dirname(path), backup)
        )
        if where is not None and not allowed(where):
            raise DeniedError(
                f"`-i{suffix}` keeps a backup copy at `{where}`. Edit in place"
                f" without a suffix, and copy the file to $TMPDIR ({ctx.session}) first if"
                " you need the old version." + ASK_HINT
            )


def check_archive(archive: str | None, inputs: Iterable[str], ctx: Context) -> None:
    """Deny an archive outside the session dir named like a backup."""
    path = absolute(archive, ctx) if archive is not None else None
    if path is None or allowed(path):
        return
    core = ARCHIVE_EXTENSIONS.sub("", posixpath.basename(path))
    parts = tokens(core)
    named = backup_name(core) or bool(set(parts) & (BACKUP_WORDS - {"copy"}))
    for name in inputs:
        base = posixpath.basename(name.rstrip("/"))
        if base and base != UNKNOWN and core.startswith(base) and len(core) > len(base):
            rest = core[len(base) :]
            named = named or bool(DATE.search(rest)) or bool(set(tokens(rest)) & DECORATION_WORDS)
    if named:
        raise DeniedError(
            f"`{path}` looks like a backup archive. Keep backups under $TMPDIR"
            f" ({ctx.session}) and nowhere else." + REPO_HINT + ASK_HINT
        )


def check_tar(args: list[str], ctx: Context, redirects: list[str]) -> None:
    """Check tar archives being created, including one written to stdout."""
    if not args:
        return
    first = args[0]
    if not first.startswith("-") and re.fullmatch(r"[A-Za-z]+", first):
        if "c" not in first:
            return
        rest = args[1:]
        archive = None
        if "f" in first and rest:
            archive, rest = rest[0], rest[1:]
        inputs = [word for word in rest if not word.startswith("-")]
    else:
        positionals, options = split_options(
            args, "fCbTXIH", frozenset({"--file", "--directory", "--exclude"})
        )
        if not has(options, "-c", "--create"):
            return
        archive, inputs = value_of(options, "-f", "--file"), positionals
    for path in redirects if archive in {None, "-"} else [archive]:
        check_archive(path, inputs, ctx)


def check_zip(args: list[str], ctx: Context, redirects: list[str]) -> None:
    """Check zip archives, including one written to stdout; deleting entries creates nothing."""
    positionals, options = split_options(args, "bntOP")
    if positionals and not has(options, "-d", "--delete"):
        for path in redirects if positionals[0] == "-" else positionals[:1]:
            check_archive(path, positionals[1:], ctx)


def check_7z(args: list[str], ctx: Context) -> None:
    """Check 7z add."""
    positionals = [word for word in args if not word.startswith("-")]
    if len(positionals) >= 2 and positionals[0] == "a":  # noqa: PLR2004
        check_archive(positionals[1], positionals[2:], ctx)


def check_cat(args: list[str], redirects: list[str], ctx: Context) -> None:
    """Treat cat FILE > TARGET as a copy."""
    sources = [word for word in args if not word.startswith("-")]
    source = absolute(sources[0], ctx) if len(sources) == 1 else None
    for target in redirects:
        if source is not None:
            check_copy(target, source, ctx)
        check_created(target, ctx)


def check_names(args: list[str], ctx: Context, *, mkdir: bool = False) -> None:
    """Check mkdir and touch operands for backup names; remember made directories."""
    if mkdir:
        positionals, _ = split_options(args, "mZ", frozenset({"--mode"}))
    else:
        positionals, _ = split_options(args, "rdt", frozenset({"--reference", "--date"}))
    for word in positionals:
        path = absolute(word, ctx)
        if path is None:
            continue
        check_created(path, ctx)
        while mkdir and posixpath.dirname(path) != path and not ctx.is_dir(path):
            ctx.created.add(path)
            path = posixpath.dirname(path)


def check_dd(args: list[str], ctx: Context) -> None:
    """Treat dd if=FILE of=TARGET as a copy."""
    operands = dict(word.partition("=")[::2] for word in args if "=" in word)
    target = absolute(operands.get("of", ""), ctx)
    source = absolute(operands.get("if", ""), ctx)
    if target is None:
        return
    if source is not None:
        check_copy(target, source, ctx)
    check_created(target, ctx)


# Git

GIT_GLOBAL_VALUES = frozenset({"-c", "--git-dir", "--work-tree", "--namespace", "--config-env"})
BRANCH_LISTING = frozenset(
    {
        "-d",
        "-D",
        "--delete",
        "-m",
        "-M",
        "--move",
        "-l",
        "--list",
        "-a",
        "--all",
        "-r",
        "--remotes",
        "-v",
        "--verbose",
        "--show-current",
        "--edit-description",
        "-u",
        "--set-upstream-to",
        "--unset-upstream",
        "--contains",
        "--no-contains",
        "--merged",
        "--no-merged",
        "--points-at",
        "--sort",
        "--format",
        "--column",
        "--no-column",
        "-i",
        "--ignore-case",
        "--omit-empty",
    }
)
BRANCH_VALUES = frozenset(
    {
        "--set-upstream-to",
        "--contains",
        "--no-contains",
        "--merged",
        "--no-merged",
        "--points-at",
        "--sort",
        "--format",
    }
)
TAG_LISTING = frozenset(
    {
        "-l",
        "--list",
        "-d",
        "--delete",
        "-v",
        "--verify",
        "--contains",
        "--no-contains",
        "--merged",
        "--no-merged",
        "--points-at",
        "-n",
        "--sort",
        "--format",
        "--column",
        "--no-column",
    }
)
TAG_VALUES = frozenset(
    {"--message", "--file", "--local-user", "--sort", "--format", "--contains", "--points-at"}
)
CLONE_VALUES = frozenset(
    {
        "--branch",
        "--origin",
        "--upload-pack",
        "--reference",
        "--reference-if-able",
        "--separate-git-dir",
        "--depth",
        "--shallow-since",
        "--shallow-exclude",
        "--config",
        "--template",
        "--jobs",
        "--filter",
        "--server-option",
        "--bundle-uri",
    }
)


def ref_backup_name(name: str, *, tag: bool = False, aside: bool = False) -> bool:
    """Tell whether a branch or tag name reads as a backup ref.

    A branch made without checking it out (aside) is judged by any backup word
    in it; a branch for new work such as feat/restic-backup only by a backup
    namespace or a dated name.
    """
    segments_ = [part for part in name.removeprefix("refs/").split("/") if part]
    if segments_[:1] in (["heads"], ["tags"]):
        segments_ = segments_[1:]
    if not segments_:
        return False
    if len(segments_) > 1 and segments_[0].lower() in REF_NAMESPACES:
        return True
    last = segments_[-1]
    parts = tokens(last)
    if tag and parts and parts[0] in DIR_WORDS:
        return True
    # Without a work-type prefix such as feat/, any backup word marks a branch
    # set aside (patched-backup-alpha7-r1); feat/restic-backup names new work.
    if aside and not (len(segments_) > 1 and segments_[0].lower() in WORK_PREFIXES):
        return bool(set(parts) & (REF_WORDS | {"pre", "before"})) or backup_name(last)
    # feat/restic-backup is new work under a type prefix; a bare main-backup,
    # main.bak or main-backup-20261210 is not.
    if not tag and len(segments_) == 1 and parts and parts[-1] in REF_WORDS:
        return True
    return dated_word(last, BACKUP_WORDS - {"copy"}) or last.lower().endswith(
        (".bak", ".bk", ".orig", ".old", ".backup")
    )


def ref_reason(name: str) -> str:
    """The deny reason for a backup-named ref."""
    return f"`{name}` names a backup ref." + REPO_HINT + ASK_HINT


def ref_store(path: str) -> str:
    """The directory holding a repository's refs, following a linked worktree to its main repo."""
    for parent in (Path(path), *Path(path).parents):
        marker = parent / ".git"
        # A stray empty .git directory, as /data/agents has, is not a repository.
        if (marker / "HEAD").is_file():
            return str(marker)
        if marker.is_file():
            try:
                gitdir = marker.read_text().removeprefix("gitdir:").strip()
                linked = parent / gitdir
                common = (linked / "commondir").read_text().strip()
            except OSError, ValueError:
                return path
            return posixpath.normpath(str(linked / common))
    return path


def check_git(args: list[str], ctx: Context, redirects: list[str]) -> None:
    """Check git subcommands that snapshot a repository."""
    repo = ctx
    git_dir: str | None = None
    index = 0
    while index < len(args) and args[index].startswith("-"):
        word = args[index]
        value = args[index + 1] if index + 1 < len(args) else UNKNOWN
        if word == "-C":
            repo = repo.at(absolute(value, repo))
        elif word == "--git-dir" or word.startswith("--git-dir="):
            git_dir = word.partition("=")[2] if "=" in word else value
        index += 2 if word in GIT_GLOBAL_VALUES or word == "-C" else 1
    if index >= len(args):
        return
    sub, rest = args[index], args[index + 1 :]
    # Refs live in the git dir, which only follows the working directory by default.
    refs_at = repo.cwd if git_dir is None else absolute(git_dir, repo)
    in_scratch = refs_at is not None and allowed(ref_store(refs_at))
    rules: dict[str, Callable[[], None]] = {
        "worktree": lambda: (
            check_worktree_add(rest[1:], repo, check_refs=not in_scratch)
            if rest[:1] == ["add"]
            else None
        ),
        "clone": lambda: check_clone(rest, repo),
        "bundle": lambda: check_bundle(rest, repo, redirects),
        "archive": lambda: check_git_archive(rest, repo, redirects),
        # A pushed ref lands in the remote, wherever the local refs live.
        "push": lambda: check_pushed_refs(rest, repo),
    }
    if not in_scratch:
        # Refs are judged by name; a branch copy is denied only in a located repo.
        rules |= {
            "branch": lambda: check_git_branch(rest, copies=refs_at is not None),
            "tag": lambda: check_git_tag(rest),
            "switch": lambda: check_new_branch(
                rest, "cC", "--create", "--force-create", "--orphan"
            ),
            "checkout": lambda: check_new_branch(rest, "bB", "--orphan"),
            "update-ref": lambda: check_update_ref(rest),
        }
    rule = rules.get(sub)
    if rule is not None:
        rule()


def check_git_branch(args: list[str], *, copies: bool) -> None:
    """Deny git branch creating a backup-named branch or copying a branch."""
    positionals, options = split_options(args, "u", BRANCH_VALUES)
    if not positionals:
        return
    copy = has(options, "-c", "-C", "--copy")
    if copy and copies:
        raise DeniedError(
            "`git branch --copy` duplicates a branch to keep its history."
            + REPO_HINT
            + " Start new work with `git switch -c` or `git worktree add -b`."
            + ASK_HINT
        )
    if any(name in BRANCH_LISTING for name, _ in options):
        return
    name = positionals[-1] if copy else positionals[0]
    if ref_backup_name(name, aside=True):
        raise DeniedError(ref_reason(name))


def check_git_tag(args: list[str]) -> None:
    """Deny a tag named like a backup."""
    positionals, options = split_options(args, "mFu", TAG_VALUES)
    if any(name in TAG_LISTING for name, _ in options) or not positionals:
        return
    if ref_backup_name(positionals[0], tag=True):
        raise DeniedError(ref_reason(positionals[0]))


def check_pushed_refs(args: list[str], ctx: Context) -> None:
    """Deny a push that creates a backup-named ref on the remote; deleting one passes."""
    positionals, options = split_options(
        args, "o", frozenset({"--repo", "--push-option", "--receive-pack"})
    )
    if has(options, "-d", "--delete", "-n", "--dry-run"):
        return
    repo_option = value_of(options, "--repo")
    remote = repo_option or (positionals[0] if positionals else "")
    remote = remote.removeprefix("file://")
    if remote.startswith(("/", ".")):
        # A local remote keeps its refs where its own repository does.
        where = absolute(remote, ctx)
        if where is None or allowed(ref_store(where)):
            return
    for refspec in positionals if repo_option else positionals[1:]:
        source, colon, destination = refspec.lstrip("+").partition(":")
        name = destination if colon else source
        if source and name and ref_backup_name(name):
            raise DeniedError(ref_reason(name))


def check_update_ref(args: list[str]) -> None:
    """Deny update-ref writing a backup-named ref."""
    positionals, options = split_options(args, "m")
    if positionals and not has(options, "-d", "--stdin") and ref_backup_name(positionals[0]):
        raise DeniedError(ref_reason(positionals[0]))


def check_new_branch(args: list[str], letters: str, *long_names: str) -> None:
    """Deny a new checked-out branch named like a backup."""
    _, options = split_options(args, letters, frozenset(long_names))
    name = value_of(options, *(f"-{letter}" for letter in letters), *long_names)
    if name and ref_backup_name(name):
        raise DeniedError(ref_reason(name))


def snapshot_worktree(name: str) -> bool:
    """Tell whether a worktree name reads as a snapshot (backup-main, pre-x-20261210)."""
    parts = tokens(name)
    # fix-restic-backup follows the <type>-<name> worktree convention; nixos-backup does not.
    if not parts or parts[0] in WORK_PREFIXES:
        return dated_word(name, DIR_WORDS)
    return dated_word(name, DIR_WORDS) or parts[0] in SNAPSHOT_DIRS or parts[-1] in SNAPSHOT_DIRS


def check_worktree_add(args: list[str], ctx: Context, *, check_refs: bool) -> None:
    """Deny a worktree or new branch named like a snapshot outside the session dir.

    Detached worktrees of HEAD, a tag or a commit serve builds and baselines in
    topic dirs, so only the name decides.
    """
    positionals, options = split_options(args, "bB", frozenset({"--reason"}))
    branch = value_of(options, "-b", "-B")
    if check_refs and branch and ref_backup_name(branch):
        raise DeniedError(ref_reason(branch))
    path = absolute(positionals[0], ctx) if positionals else None
    if path is not None and not allowed(path) and snapshot_worktree(posixpath.basename(path)):
        raise DeniedError(
            f"A worktree at `{path}` would snapshot a commit outside $TMPDIR"
            f" ({ctx.session})."
            + REPO_HINT
            + " Inspect an old commit with `git show`, or put a detached worktree"
            " under $TMPDIR." + ASK_HINT
        )


def check_clone(args: list[str], ctx: Context) -> None:
    """Treat a local git clone as a copy."""
    positionals, _ = split_options(args, "bouj", CLONE_VALUES)
    if not positionals:
        return
    repo = positionals[0]
    if not repo.startswith("file://") and re.match(r"^(?:[A-Za-z][A-Za-z0-9+.-]*://|[^/]+:)", repo):
        return
    source = absolute(repo.removeprefix("file://"), ctx)
    if source is None:
        return
    # git names a clone of repo.git or repo/.git after repo.
    named = source.rstrip("/").removesuffix("/.git").removesuffix(".git") or source
    target = absolute(positionals[1] if len(positionals) > 1 else posixpath.basename(named), ctx)
    if target is not None:
        check_copy(target, source, ctx)
        if named != source:
            check_copy(target, named, ctx)


def check_bundle(args: list[str], ctx: Context, redirects: list[str]) -> None:
    """Deny a git bundle outside the session dir."""
    if args[:1] != ["create"]:
        return
    positionals, _ = split_options(args[1:], "", frozenset({"--version"}))
    if not positionals:
        return
    # A bundle file of - goes to stdout and lands wherever stdout is redirected.
    paths = redirects if positionals[0] == "-" else [absolute(positionals[0], ctx)]
    for path in paths:
        if path is not None and not allowed(path):
            raise DeniedError(
                f"`git bundle create` archives the repository to `{path}`, outside"
                f" $TMPDIR ({ctx.session})." + REPO_HINT + ASK_HINT
            )


def check_git_archive(args: list[str], ctx: Context, redirects: list[str]) -> None:
    """Check git archive output names, including an archive written to stdout."""
    values = frozenset({"--output", "--prefix", "--format", "--remote"})
    _, options = split_options(args, "o", values)
    output = value_of(options, "-o", "--output")
    for path in [output] if output is not None else redirects:
        check_archive(path, [], ctx)


# Tree walk


def walk(node: Node, ctx: Context) -> None:
    """Check every simple command in a parse tree, in source order."""
    walk_nodes(node.children, ctx)


def walk_nodes(nodes: Iterable[Node], ctx: Context) -> None:
    """Check a sequence of sibling nodes, in source order."""
    for child in nodes:
        kind = child.type
        if kind in {"heredoc_body", "ERROR", "comment"}:
            continue
        if kind == "variable_assignment":
            assign(child, ctx)
        elif kind == "redirected_statement":
            statement(child, ctx)
        elif kind == "command":
            command(child, [], ctx)
        elif kind in {
            "subshell",
            "command_substitution",
            "process_substitution",
            "function_definition",
        }:
            # A function body runs later, if at all; its cd must not move this context.
            walk(child, ctx.fork())
        elif kind == "list":
            walk_list(child, ctx)
        elif kind in BRANCHES:
            walk_branch(child, ctx)
        elif kind == "pipeline":
            walk_pipeline(child, ctx)
        else:
            walk(child, ctx)


BRANCHES = frozenset(
    {"if_statement", "case_statement", "for_statement", "c_style_for_statement", "while_statement"}
)


ARMS = frozenset({"elif_clause", "else_clause", "case_item", "do_group"})
LOOPS = frozenset({"for_statement", "c_style_for_statement", "while_statement"})
ALWAYS_RUN = frozenset({"condition", "value", "initializer"})


def branch_arms(node: Node, ctx: Context) -> list[list[Node]]:
    """Walk the parts of a branch or loop that always run; return the arms that may not."""
    arms: list[list[Node]] = []
    current: list[Node] | None = None
    loop_variable: str | None = None
    for index, child in enumerate(node.children):
        field = node.field_name_for_child(index)
        if child.type == "then":
            current = []
            arms.append(current)
        elif not child.is_named or child.type == "comment":
            continue
        elif field in ALWAYS_RUN:
            walk_nodes([child], ctx)
        elif field == "variable":
            loop_variable = node_text(child)
        elif current is not None and child.type not in ARMS:
            current.append(child)
        else:
            current = None
            arms.append([child])
    if loop_variable is not None:
        # The list is expanded first; the variable then holds an unknown item.
        ctx.variables[loop_variable] = f"{UNKNOWN}{loop_variable}{UNKNOWN}"
    return arms


def walk_branch(node: Node, ctx: Context) -> None:
    """Walk an if, case or loop; each arm may not run, and only one of if's arms does.

    Each arm starts from the context after the condition. Afterwards a moved
    directory is settled like one after &&, and what an arm changed is unknown.
    """
    ends: list[Context] = []
    for arm in branch_arms(node, ctx):
        inner = ctx.fork()
        walk_nodes(arm, inner)
        if node.type in LOOPS and ctx.repeat and inner.cwd != ctx.cwd:
            # A second pass starts in the directory the first one left.
            inner.repeat = False
            walk_nodes(arm, inner)
            inner.repeat = True
        ends.append(inner)
    cwd = ctx.cwd
    changed: set[str] = set()
    for inner in ends:
        if inner.cwd != ctx.cwd:
            cwd = settle(cwd, inner.cwd)
        changed |= {
            name
            for name in inner.variables.keys() | ctx.variables.keys()
            if inner.variables.get(name) != ctx.variables.get(name)
        }
    if any(inner.stack != ctx.stack for inner in ends):
        ctx.stack[:] = [None] * max(len(inner.stack) for inner in [ctx, *ends])
    ctx.cwd = cwd
    for name in changed:
        ctx.variables[name] = f"{UNKNOWN}{name}{UNKNOWN}"


def walk_pipeline(node: Node, ctx: Context) -> None:
    """Walk a pipeline; Bash runs each part in its own subshell."""
    for part in node.children:
        walk_nodes([part], ctx.fork())


def chain(node: Node) -> list[tuple[str, Node]]:
    """The commands of a left-nested && / || list with the operator before each."""
    named = [child for child in node.children if child.is_named]
    operators = [child.type for child in node.children if not child.is_named]
    if node.type != "list" or len(named) != 2 or not operators:  # noqa: PLR2004
        return [("", node)]
    return [*chain(named[0]), (operators[0], named[1])]


def walk_list(node: Node, ctx: Context) -> None:
    """Walk a && or || list; a cd after its first command may not have run.

    Within a && chain the later commands run in the new directory; after the
    list, or past a ||, the directory is unknown.
    """
    items = chain(node)
    if len(items) == 1:
        walk(node, ctx)
        return
    walk_nodes([items[0][1]], ctx)
    start = ctx.cwd
    moved = False
    for operator, element in items[1:]:
        if operator == "||" and moved:
            ctx.cwd = settle(start, ctx.cwd)
        before = ctx.cwd
        walk_nodes([element], ctx)
        moved = moved or ctx.cwd != before
    if moved:
        ctx.cwd = settle(start, ctx.cwd)


def settle(start: str | None, end: str | None) -> str | None:
    """The directory after a cd that may not have run.

    When both candidates are known and outside scratch, either gives the same
    decisions on names, so the later one stands; otherwise it is unknown.
    """
    if start is None or end is None or allowed(start) or allowed(end):
        return None
    return end


SHELLS = frozenset({"sh", "bash", "dash", "zsh", "ksh"})
SHELL_VALUES = frozenset({"--rcfile", "--init-file"})


def shell_script(args: list[str]) -> str | None:
    """The command string of sh -c, bash -lc, bash -euc and the like."""
    script = False
    index = 0
    while index < len(args):
        word = args[index]
        index += 1
        if word in {"--", "-"}:
            return args[index] if script and index < len(args) else None
        if not word.startswith(("-", "+")) or word == "+":
            return word if script else None
        if word in SHELL_VALUES:
            index += 1
        elif not word.startswith("--"):
            # -o and -O take the next word, even inside a group such as -eo pipefail.
            script = script or "c" in word[1:]
            index += word.count("o") + word.count("O")
    return None


HEREDOC_PARTS = frozenset({"heredoc_start", "heredoc_body", "heredoc_end", "file_redirect"})


def statement(node: Node, ctx: Context) -> None:
    """Check a statement with redirections."""
    body = node.child_by_field_name("body")
    targets = redirect_targets(node, ctx)
    if body is not None and body.type == "command":
        heredocs = [
            node_text(part)
            for redirect in node.children_by_field_name("redirect")
            if redirect.type == "heredoc_redirect"
            for part in redirect.children
            if part.type == "heredoc_body"
        ]
        command(body, targets, ctx, heredocs)
        # cat > a <<EOF && cp b b.bak: the rest of the line hangs off the heredoc.
        for redirect in node.children_by_field_name("redirect"):
            if redirect.type == "heredoc_redirect":
                walk_nodes(
                    [part for part in redirect.named_children if part.type not in HEREDOC_PARTS],
                    ctx,
                )
        return
    if body is not None:
        # (cd x) > log keeps its subshell's cd inside it.
        walk_nodes([body], ctx)
    for target in targets:
        check_created(target, ctx)


def assign(node: Node, ctx: Context) -> None:
    """Record NAME=value when the value is known."""
    name = node.child_by_field_name("name")
    if name is None:
        return
    key = node_text(name)
    substitutions(node, ctx)
    value = node.child_by_field_name("value")
    try:
        values = word_values(value, ctx) if value is not None else [""]
    except UnresolvedError:
        values = []
    if len(values) == 1:
        ctx.variables[key] = values[0]
    else:
        ctx.variables.pop(key, None)


def redirect_targets(node: Node, ctx: Context) -> list[str]:
    """The files a statement's output redirections create."""
    targets: list[str] = []
    for redirect in node.children_by_field_name("redirect"):
        operators = [child.type for child in redirect.children if not child.is_named]
        destination = redirect.child_by_field_name("destination")
        descriptor = redirect.child_by_field_name("descriptor")
        # stderr and other descriptors write logs, not copies.
        if descriptor is not None and node_text(descriptor) != "1":
            continue
        if (
            redirect.type != "file_redirect"
            or not operators
            or operators[0] not in {">", ">>", ">|", "&>", "&>>"}
            or destination is None
        ):
            continue
        try:
            values = word_values(destination, ctx)
        except UnresolvedError:
            continue
        for value in values:
            path = absolute(value, ctx)
            if path is not None and not path.startswith("/dev/"):
                targets.append(path)
    return targets


def substitutions(node: Node, ctx: Context) -> None:
    """Check the commands substituted into a command's words."""
    for child in node.children:
        if child.type in {"command_substitution", "process_substitution"}:
            walk(child, ctx.fork())
        elif child.type in {"string", "concatenation"}:
            substitutions(child, ctx)


def command(
    node: Node, redirects: list[str], ctx: Context, heredocs: list[str] | None = None
) -> None:
    """Check one simple command and the commands substituted inside it."""
    substitutions(node, ctx)
    name = node.child_by_field_name("name")
    if name is not None and name.type == "command_name" and name.named_child_count:
        name = name.named_children[0]
    if name is None:
        for target in redirects:
            check_created(target, ctx)
        return
    argv: list[str] = []
    for word in [name, *node.children_by_field_name("argument")]:
        try:
            argv.extend(word_values(word, ctx))
        except UnresolvedError:
            if word == name:
                return
            argv.append(UNKNOWN)
    run(argv, redirects, ctx, heredocs or [])


def change_dir(name: str, args: list[str], ctx: Context) -> None:
    """Follow cd, pushd and popd."""
    operands = [word for word in args if not word.startswith("-") or word == "-"]
    if name == "popd":
        ctx.cwd = ctx.stack.pop() if ctx.stack and not args else None
        return
    if name == "pushd":
        if not operands or operands[-1].startswith(("+", "-")):
            ctx.cwd = None
            return
        ctx.stack.append(ctx.cwd)
    if not operands:
        ctx.cwd = ctx.home if not args else ctx.cwd
    elif operands[-1] == "-":
        ctx.cwd = None
    else:
        ctx.cwd = absolute(operands[-1], ctx)


def run(argv: list[str], redirects: list[str], ctx: Context, heredocs: list[str]) -> None:
    """Dispatch a resolved argument vector to the rule for its command."""
    local = ctx.at(ctx.cwd)
    argv = unwrap(argv, local)
    if not argv:
        return
    name = posixpath.basename(argv[0])
    args = argv[1:]
    if name in {"cd", "pushd", "popd"}:
        change_dir(name, args, ctx)
        return
    if name == "apply_patch":
        for patch in [*args[:1], *heredocs]:
            check_patch(patch, local)
        return
    if name == "cat":
        check_cat(args, redirects, local)
        return
    if name in SHELLS and (script := shell_script(args)) is not None:
        # bash -c 'cp a a.bak' runs in the same directory; a new shell sees only
        # exported variables, which the hook does not track.
        check_shell(script, Context(local.cwd, local.session, local.home, created=local.created))
    for target in redirects:
        check_created(target, local)
    rules: dict[str, Callable[[], None]] = {
        "cp": lambda: check_copy_command(args, local, "cp"),
        "mv": lambda: check_copy_command(args, local, "mv"),
        "install": lambda: check_copy_command(args, local, "install"),
        "rsync": lambda: check_copy_command(args, local, "rsync"),
        "ln": lambda: check_ln(args, local),
        "tar": lambda: check_tar(args, local, redirects),
        "bsdtar": lambda: check_tar(args, local, redirects),
        "zip": lambda: check_zip(args, local, redirects),
        "7z": lambda: check_7z(args, local),
        "7za": lambda: check_7z(args, local),
        "7zz": lambda: check_7z(args, local),
        "sed": lambda: check_in_place(args, local, "ef", "l"),
        "perl": lambda: check_in_place(args, local, "eE", "IMmlxCdD0"),
        "git": lambda: check_git(args, local, redirects),
        "mkdir": lambda: check_names(args, local, mkdir=True),
        "tee": lambda: check_names(args, local),
        "dd": lambda: check_dd(args, local),
        "touch": lambda: check_names(args, local),
    }
    rule = rules.get(name)
    if rule is not None:
        rule()


def check_shell(text: str, ctx: Context) -> None:
    """Parse a shell command and check every command in it."""
    if not TRIGGER.search(text):
        return
    import tree_sitter_bash  # noqa: PLC0415
    from tree_sitter import Language, Parser  # noqa: PLC0415

    parser = Parser(Language(tree_sitter_bash.language()))
    # JSON can carry lone surrogates, which UTF-8 cannot encode.
    walk(parser.parse(text.encode("utf-8", "replace")).root_node, ctx)


def check_patch(text: str, ctx: Context) -> None:
    """Check the files an apply_patch envelope adds or moves."""
    current = None
    for line in text.splitlines():
        header, _, value = line.partition(": ")
        path = absolute(value.strip(), ctx) if value else None
        if header == "*** Update File":
            current = path
        elif header in {"*** Add File", "*** Move to"} and path is not None:
            if header == "*** Move to" and current is not None:
                check_copy(path, current, ctx, move=True)
            check_created(path, ctx)


# Payloads


def text_field(data: dict[str, object], key: str) -> str | None:
    """A string field of a payload object, or None."""
    value = data.get(key)
    return value if isinstance(value, str) else None


def object_field(data: dict[str, object], key: str) -> dict[str, object]:
    """An object field of a payload object, or an empty one."""
    value = data.get(key)
    return cast("dict[str, object]", value) if isinstance(value, dict) else {}


def context(payload: dict[str, object], session_key: str) -> Context:
    """The context a payload describes."""
    session_id = text_field(payload, session_key) or ""
    session = SESSIONS
    if SESSION_ID.fullmatch(session_id):
        session = posixpath.join(SESSIONS, session_id)
    cwd = text_field(payload, "cwd")
    home = os.environ.get("HOME", "/root")
    return Context(posixpath.normpath(cwd) if cwd and cwd.startswith("/") else None, session, home)


def check_antigravity(payload: dict[str, object]) -> None:
    """Check an Antigravity run_command or write_file call."""
    ctx = context(payload, "conversationId")
    call = object_field(payload, "toolCall")
    args = object_field(call, "args")
    name = text_field(call, "name")
    if name == "run_command":
        cwd = text_field(args, "Cwd")
        if cwd:
            ctx.cwd = absolute(cwd, ctx)
        command_line = text_field(args, "CommandLine")
        if command_line is not None:
            check_shell(command_line, ctx)
    elif name == "write_file":
        path = text_field(args, "Path")
        resolved = absolute(path, ctx) if path else None
        if resolved is not None:
            check_created(resolved, ctx)


def check_claude_codex(payload: dict[str, object]) -> None:
    """Check a Claude Code or Codex Bash, Write or apply_patch call."""
    ctx = context(payload, "session_id")
    tool = text_field(payload, "tool_name")
    tool_input = object_field(payload, "tool_input")
    if tool == "Write":
        path = text_field(tool_input, "file_path")
        resolved = absolute(path, ctx) if path else None
        if resolved is not None:
            check_created(resolved, ctx)
        return
    text = text_field(tool_input, "command")
    if tool not in {"Bash", "apply_patch"} or text is None:
        return
    # check_patch reads header lines wherever they sit, so leading space changes nothing.
    if tool == "apply_patch" or text.startswith("*** Begin Patch"):
        check_patch(text, ctx)
    else:
        check_shell(text, ctx)


def evaluate(payload: dict[str, object]) -> str | None:
    """The deny reason for a payload, or None to let it pass."""
    try:
        if "toolCall" in payload:
            check_antigravity(payload)
        else:
            check_claude_codex(payload)
    except DeniedError as denied:
        return str(denied)
    except UnresolvedError:
        return None
    except RecursionError:
        print("backup-guard: command nested too deep; not checked", file=sys.stderr)
        return None
    return None


def main() -> None:
    """Read a PreToolUse payload on stdin and print a deny decision if needed."""
    try:
        payload = cast("object", json.load(sys.stdin))
    except ValueError, RecursionError:
        return
    if not isinstance(payload, dict):
        return
    payload_dict = cast("dict[str, object]", payload)
    reason = evaluate(payload_dict)
    if reason is None:
        return
    # An Antigravity "allow" can auto-approve, so only a deny is printed.
    if "toolCall" in payload_dict:
        json.dump({"decision": "deny", "reason": reason}, sys.stdout)
        return
    decision = {
        "hookEventName": "PreToolUse",
        "permissionDecision": "deny",
        "permissionDecisionReason": reason,
    }
    json.dump({"hookSpecificOutput": decision}, sys.stdout)


if __name__ == "__main__":
    main()
