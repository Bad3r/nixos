# Copyright (c) 2026 Bad3r

"""Round report hooks for Claude Code, Codex, and Antigravity.

Subcommands, each reading its hook payload on stdin:
  log-failure  PostToolUseFailure: append the failed call to the session log.
  log-edit     PostToolUse of an edit tool: record the state it left each file in.
  round-start  UserPromptSubmit: snapshot the git working tree.
  round-end    Stop: show the files changed and calls failed this round, and
               send the agent back once to account for them.

Antigravity runs log-failure on every PostToolUse, log-edit after its edit
tools, round-start on each PreInvocation, and round-end on Stop;
from_antigravity maps its payloads onto the Claude Code fields the handlers
read, and to_antigravity maps the reply.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import selectors
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import IO, NamedTuple, cast

type Json = dict[str, object]

SCRATCH = Path(os.environ["ROUND_REPORT_SCRATCH"])
LIST_CAP = 20
# Larger files or large snapshots fingerprint by size and mtime instead of reading contents.
HASH_MAX_BYTES = 1 << 20
HASH_COUNT_CAP = 200
# Untracked directories past this count collapse to one tree entry, and total
# untracked entries are capped so an untracked checkout cannot stall hooks.
UNTRACKED_DIR_CAP = 200
UNTRACKED_CAP = 500
PORCELAIN_PREFIX = 3
GIT = r"git(?:\s+(?:-[Cc]\s+\S+|-(?![Cc]\s)\S+))*\s+"
# Exit statuses that are these commands' documented answer, not an error: no
# match, differs, not found, checks pending. systemctl's are left out, since a
# failed unit or an unreachable manager can exit with the same status.
ANSWERS = {
    1: (
        r"grep|rg|egrep|fgrep|diff|cmp|test|\[\[?|which|command\s+-v"
        rf"|{GIT}(?:diff|grep|check-ignore|merge-base\s+--is-ancestor)"
        # With a pid file, status 1 can also mean that the file is unreadable.
        r"|pgrep(?!\s[^|;&]*(?<=\s)(?:-\w*F|--pidfile))"
    ),
    # Pending checks. git push and sleep are often joined to them and never exit 8 themselves.
    8: rf"gh\s+pr\s+checks|{GIT}push|sleep",
}
ANSWERED = {
    status: re.compile(rf"(?:{commands})(?:[\s)]|$)") for status, commands in ANSWERS.items()
}
# Setup says why it failed, unless its messages are redirected.
SETUP = re.compile(
    r"(?!.*2>)(?:(?:cd|pushd|echo|printf|export|set|true|exit|return)(?:[\s)]|$)"
    r"|\w+=(?:(?!\$_)[^\s)])*[\s)]*$)"
)
EXIT = re.compile(r"\b(?:exit|return)\s+(\d+)(?=[\s;)]|$)")
# An "exit 1" that ends a command on purpose. After "||" it passes on a failed check.
DELIBERATE = re.compile(r"(?:^|[;\n&(){]|\b(?:then|else|do)\s)\s*(?:exit|return)\s+[^\s;)]")
STATUS_TEST = re.compile(r"(?:test|\[\[?)(?:[\s)]|$)")
KEYWORDS = re.compile(
    r"\A(?:[\s()!]|[012]?>{1,2}(?:\s*[^\s;&|()<>]+)?|(?:if|elif|then|else|do|while|until)(?!\S)|(?:fi|done)\b)*"
)
# Commands that only read, without the options that change something or give a verdict.
READER = re.compile(
    r"(?!find\s.*-(?:exec|ok|delete)|awk\s(?:.*\s)?-(?:f|-file)"
    r"|sed\s(?:.*\s)?-(?:\w*i|-in-place)|sort\s(?:.*\s)?-(?:\w*[cCo]|-check|-output)"
    r"|jq\s(?:.*\s)?-\w*e|gh\s+api\s(?!graphql\s|(?:.*\s)?(?:-X|--method)[\s=]*GET\b)"
    r"(?:.*\s)?-(?:\w*[XfF]|-method|-field|-raw|-input)"
    r"|gh\s.*(?:2>\s*[^\s)]|>.*2>)|.*--exit-status)"
    r"(?:awk|basename|cat|cut|date|dirname|du|file|find|head|hostname|id|jq|ls|mktemp|nproc|ps|pwd"
    r"|readlink|realpath|sed|seq|sort|stat|tail|tr|uname|uniq|wc|whoami|gh\s+(?:api|\w+\s+(?:list|view))"
    rf"|{GIT}(?:branch\s+--show-current|describe|log|ls-files|remote\s+(?:-v|get-url)"
    r"|rev-list|rev-parse|show|status))(?:[\s)]|$)"
)
# Reads that print an error when they fail, and that error. It can follow output that did
# not end its line.
LOUD_READER = re.compile(r"(?:cat|ls|pwd)\b|git\s(?!.*\s-(?:q|-quiet)\b)")
LOUD_ERROR = re.compile(r"(?:cat|error|fatal|ls|pwd): |\(os error \d+\)$", re.MULTILINE)
# Commands whose failure a later test cannot stand for.
HARMLESS = re.compile(
    r"(?:(?:cd|pushd|popd|echo|printf|export|set|shopt|unset|true|false|:|let|read|shift|sleep"
    r"|exit|return|break|continue|exec\s+\d*[<>]\S*)(?:[\s)]|$)"
    r"|(?:(?:local|declare|typeset|readonly)\s+(?:-\w+\s+)*)?\w+(?:\+?=(?:\([^()]*\)|[^\s()]*)|\+\+|--)[\s)]*$)"
)
# Between these brackets, "&&" and "||" belong to the test.
CONDITION = re.compile(r"(?<![^\s;&|(])\[\[\s.*?\s\]\](?![^\s;&|)])", re.DOTALL)
# Variables set for one command only.
ENVIRONMENT = re.compile(r"\A(?:\w+=(?!\()(?:(?!\$_)[^\s)])*[ \t]+)+(?=[^\s)])")
# An error from the shell itself, such as a failed cd, export or redirection, also exits 1:
# "bash: line 1: cd: /x: ...", "zsh:cd:1: ...", "(eval):1: ...". So does git diff
# --no-index when it cannot read a file. A shell's error with a line number can follow
# output that did not end its line.
COMMAND_ERROR = re.compile(
    r"^(?:(?:\S*/)?(?:ba|da|z)?sh: |(?:\(eval\)|(?:\S*/)?zsh):(?:\w+:)?\d+: "
    r"|error: Could not access )"
    r"|(?:ba|da|z)?sh: (?:line )?\d+: |(?:\(eval\)|zsh):(?:\w+:)?\d+: ",
    re.MULTILINE,
)
# Under pipefail, an error from a filter at the end of a pipeline.
FILTER_ERROR = re.compile(r"^(?:head|tail|sort|uniq|wc|cat|tee): ", re.MULTILINE)
# When a test decides, an error from a command that only reads. `ls` can be eza, which puts the
# path first.
READER_ERROR = re.compile(
    r"^(?:(?:awk|cat|cut|error|fatal|gh|GraphQL|HTTP \d+|jq|ls|sed|stat|wc): "
    r"|(?:date|find|head|sort|tail): (?:cannot|invalid|unknown|unrecognized|option|missing)\b"
    r"|(?:grep|rg|diff|pgrep): (?!(?:.*: )?warning: |.*: binary file matches$)"
    r"|no pull requests found |failed to |could not "
    r"|error connecting to |[Uu]nknown (?:JSON field|flag|command)|(?:Get|Post) \"https?:"
    r"|\w+: .*: (?:No such file|Permission denied|Is a directory|Not a directory)\b"
    r"|\"[^\"\n]*\": .*\(os error \d+\)$)",
    re.MULTILINE,
)
# awk with a status of its own.
AWK_EXIT = re.compile(
    r"\bawk\b(?:[^\n;|&'\"]|'[^']*'|\"[^\"]*\")*(?:'[^']*|\"[^\"]*)\bexit\b\s*(?!0\s*[;}'\"])[^\s;}'\"]"
)
ERREXIT = re.compile(
    r"\bset\s+(?:-\w*o\s+\w+\s+|-\w+\s+)*-\w*e|\b(?:set|setopt|shopt)\s[^;\n|&]*\berr_?exit\b",
    re.IGNORECASE,
)
# Only a failed cd ends the command here, and it says so unless its messages are redirected.
CD_GUARD = re.compile(
    r"((?:\A|[;\n])\s*(?:cd|pushd)\s[^;\n|&()<>]*)\|\|\s*(?:exit|return)(?:\s+\d+)?(?=\s*[;\n])"
)
# With one of these, a command can end before its last statement.
ENDS_EARLY = re.compile(
    ERREXIT.pattern + r"|(?:^|[;\n|&({]|\b(?:then|else|do)\s)\s*"
    r"(?:(?:exit|return)(?![\w-])|exec\s+(?!\d*[<>])[-\w./$])",
    re.IGNORECASE,
)
PIPEFAIL = re.compile(r"\b(?:set|setopt|shopt)\s[^;\n|&]*\bpipe_?fail\b", re.IGNORECASE)
# A group whose output is piped on. Its commands do not decide the status one by one.
PIPED_GROUP = re.compile(r"\([^()]*\)\s*(?:\d?[<>][^|;&()\n]*)?(?=\|(?!\|))")
LOOP = re.compile(
    r"\b(?:for\s[^;\n()]*[;\n]|(?:while|until)\s([^;\n()]*[;\n]))\s*do\s((?:(?!\bdo\s|\bdone\b).)*)(?<=[;\n\s])done\b",
    re.DOTALL,
)
# Input for a loop or output of a group. Error output stays, since setup must not hide it.
GROUP_INPUT = re.compile(r"\)[ \t]*0?<[ \t]*[^\s|;&()<>]+")
GROUP_OUTPUT = re.compile(r"(?:\)|\b(?:fi|done|esac))[ \t]*[012]?>|\bexec\s+[1&]?>>?\s*[\w./~$]")
# Under pipefail, a block that feeds a pipeline.
BLOCK_PIPED = re.compile(r"\b(?:fi|done|esac)[ \t]*\|(?!\|)")
GROUP_REDIRECT = re.compile(r"\)[ \t]*[01]?[<>][ \t]*[^\s|;&()<>]+")
# A guard that says why it ends the command.
LOUD_EXIT = re.compile(r"\|\|\s*\(\s*(?:echo|printf)\s+[^\s;&|()>][^;&|()>]*;[^()]*\)")
BRACE = re.compile(r"(?<![^\s;&|(])\{(?=\s)|(?<=[;\n\s])\}(?![^\s;&|)])")
# Under pipefail these pass on the status of the command that feeds them.
FILTER = re.compile(r"(?:head|tail|sort|uniq|wc|cat|tee)(?:[\s)]|$)")
STATEMENT_END = re.compile(r"[;\n]|\|\||(?<![&|])&(?!&)")
# A variable set to one substitution, as shell_code shows it.
ASSIGNMENT = re.compile(r"(\w+=)\$_[\s)]*")
PIPE = re.compile(r"\|&?")
# A line that ends in one of these goes on in the next line.
CONTINUED = re.compile(r"(&&|\|)\s*\n\s*")
# One piece of shell code. An unclosed quote runs to the end, as in bash.
SHELL_TOKEN = re.compile(
    r"""
    (?P<dropped>\\\n | (?<![^\s;&|()])\#[^\n]*)
    | (?P<masked>\\. | \$'(?:\\.|[^'\\])*+(?:'|\Z) | '[^']*(?:'|\Z) | `(?:\\.|[^`\\])*+(?:`|\Z))
    | (?P<heredoc>(?<!<)<<(?P<tabs>-?)[ \t]*\\?(?P<quote>['"]?)(?P<tag>[A-Za-z_][\w.-]*)(?P=quote))
    | (?P<quoted>")
    | (?P<substitution>[$<>]\()
    | (?P<newline>\n)
    | (?P<code>.)
    """,
    re.VERBOSE | re.DOTALL,
)
# The rest of a double-quoted string, up to its end or its next command substitution.
QUOTED_TEXT = re.compile(
    r'(?:\\.|\$(?!\()|[^"\\$`])*+'
    r'(?:(?P<substitution>\$\()|(?P<backticks>`(?:\\.|[^`\\])*+(?:`|\Z))|"|\\?\Z)',
    re.DOTALL,
)
# Error output that goes elsewhere.
ERRORS_AWAY = re.compile(r"2>|&>")
BACKTICKS = re.compile(r"`((?:\\.|[^`\\])*)`", re.DOTALL)
SUBSTITUTED = re.compile(r"(?<!\\)(?:\$\(|`)")
REDIRECT = re.compile(r"(?<!\d)\d{0,4}>&\d+")
ERROR_REDIRECT = re.compile(r"(?<!\d)2>&\d+|&>")
ANSI_STYLE = re.compile(r"\x1b\[[0-9;]*m")
# A line that says what went wrong: "error: ...", "ValueError: ...".
ERROR_LINE = re.compile(
    r"(?:^|[\s:\]])[\w.]*(?:error|exception|fatal|panic)(?:\[\w+\])?:\s*\S"
    r"|^failed (?:to\b|\S.*? - \S)|\bpanicked at\b"
    r"|\bsyntax error\b|\b(?:unrecognized|unknown|invalid|illegal) option\b",
    re.IGNORECASE,
)
# A summary, or npm's report of one error over several lines. The first one counts, and
# only when no line above it names the error.
WEAK_ERROR_LINE = re.compile(r"^(?:failed\b|npm (?:error|err!) )", re.IGNORECASE)
# What cargo, rustc and nix add after the error itself, or nix for each dependent.
ERROR_SUMMARY = re.compile(
    r"^(?:error: (?:could not (?:compile|build wheels)|test failed, to rerun|\d+ targets? failed"
    r"|aborting due to|cannot build|metadata-generation-failed|failed-wheel-build-for-install"
    r"|recipe `[^`]*` failed)|(?:error: )?failed (?:to build|building wheel))\b",
    re.IGNORECASE,
)
# A warning, or a line of a diff, can quote an error.
QUOTED_ERROR = re.compile(r"^(?:warning:|[+-] )")
TRACEBACK = "Traceback (most recent call last):"
# Dirty submodules and nested repositories whose own state is recorded at round start.
NESTED_CAP = 20
NESTED_COMMIT_CAP = 200
COMMIT_HASH = re.compile(r"\b[0-9a-f]{7,64}\b")
INPUT_KEYS = ("command", "cmd", "file_path", "path", "url", "pattern", "code")
EDIT_PATH_KEYS = ("file_path", "notebook_path", "path")
PATCH_PATH = re.compile(
    r"^\*\*\* (?:Add File|Update File|Delete File|Move to): (.+)$", re.MULTILINE
)
SHELL_TOOLS = frozenset({"Bash", "run_command"})
# Antigravity reports a command's exit status only in the result text.
AGY_EXIT = re.compile(r"^Command exited with code (\d+)\.$", re.MULTILINE)
# hooks.md documents this error form for a failed command.
AGY_EXIT_ERROR = re.compile(r"exit status (\d+)")
AGY_OUTPUT = "\nCommand output:\n"
AGY_ARG_KEYS = {
    "CommandLine": "command",
    "Path": "path",
    "AbsolutePath": "path",
    "TargetFile": "path",
    "Url": "url",
    "Query": "pattern",
}
# The final model response sits near the transcript's end.
TRANSCRIPT_TAIL_BYTES = 4 << 20


def state_dir(payload: Json) -> Path:
    """Return the per-session state directory, creating it."""
    session = str(payload.get("session_id") or "unknown")
    if session in {".", ".."} or any(sep in session for sep in ("/", "\\", "\0")):
        message = f"invalid session id {session!r}"
        raise ValueError(message)
    root = os.path.normpath(SCRATCH / "sessions")
    target = os.path.normpath(f"{root}/{session}/hooks/round-report")
    if not target.startswith(root + os.sep):
        message = f"session id {session!r} leaves {root}"
        raise ValueError(message)
    path = Path(target)
    path.mkdir(parents=True, exist_ok=True)
    return path


class Changes(NamedTuple):
    """What changed in the working tree during a round."""

    # Changed paths this session has to account for.
    files: list[str]
    # Changed paths another session's edit tools left as they are.
    elsewhere: list[str]
    # Files and commits that changed inside each submodule or nested repository, and
    # whether files are missing from the list.
    nested: dict[str, tuple[list[str], list[str], bool]]


GIT_TIMEOUT_S = 15


def git(cwd: Path, *args: str) -> str | None:
    """Run git in cwd without optional locks; None when it fails or times out."""
    try:
        result = subprocess.run(
            ["git", "--no-optional-locks", "-C", str(cwd), *args],
            capture_output=True,
            encoding="utf-8",
            errors="surrogateescape",
            timeout=GIT_TIMEOUT_S,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return None
    return result.stdout if result.returncode == 0 else None


def porcelain_entries(status: str) -> tuple[dict[str, str], list[str]]:
    """Split NUL-separated porcelain v1 paths into tracked code map and untracked list."""
    tracked: dict[str, str] = {}
    untracked: list[str] = []
    entries = iter(status.split("\0"))
    for entry in entries:
        if len(entry) <= PORCELAIN_PREFIX:
            continue
        code, path = entry[:2], entry[PORCELAIN_PREFIX:]
        if code == "??":
            untracked.append(path)
            continue
        tracked[path] = code
        if "R" in code or "C" in code:
            source = next(entries, "")
            if source:
                tracked.setdefault(source, code)
    return tracked, untracked


def _read_untracked_stream(stdout: IO[bytes], deadline: float) -> list[str] | None:
    """Read NUL-separated paths from unbuffered stdout until EOF, cap, or deadline."""
    members: list[str] = []
    pending = b""
    with selectors.DefaultSelector() as selector:
        selector.register(stdout, selectors.EVENT_READ)
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not selector.select(remaining):
                return None
            chunk = stdout.read(1 << 16)
            if not chunk:
                break
            *names, pending = (pending + chunk).split(b"\0")
            members += [name.decode(errors="surrogateescape") for name in names if name]
            if len(members) > UNTRACKED_DIR_CAP:
                return None
    if pending:
        members.append(pending.decode(errors="surrogateescape"))
        if len(members) > UNTRACKED_DIR_CAP:
            return None
    return members


def untracked_members(top: Path, entry: str) -> list[str] | None:
    """Untracked, non-ignored files under a directory; None past UNTRACKED_DIR_CAP."""
    command = [
        "git",
        "--no-optional-locks",
        "--literal-pathspecs",
        "-C",
        str(top),
        "ls-files",
        "-z",
        "--others",
        "--exclude-standard",
        "--",
        entry,
    ]
    deadline = time.monotonic() + GIT_TIMEOUT_S
    # Unbuffered stdout ensures one read() syscall per selector wakeup.
    with subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=0,
    ) as proc:
        stdout = cast("IO[bytes]", proc.stdout)
        members = _read_untracked_stream(stdout, deadline)
        if members is None:
            proc.kill()
            return None
        try:
            proc.wait(timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            proc.kill()
            return None
    if proc.returncode != 0:
        return [entry]
    return members


def expand_untracked(top: Path, entries: list[str]) -> tuple[list[str], dict[str, str], str | None]:
    """Expand small untracked directories to file paths; collapse huge ones early."""
    kept: list[str] = []
    collapsed: dict[str, str] = {}
    truncated = False
    for entry in entries:
        if len(kept) >= UNTRACKED_CAP:
            truncated = True
            break
        if not entry.endswith("/") or (top / entry / ".git").exists():
            kept.append(entry)
            continue
        members = untracked_members(top, entry)
        if members is None:
            collapsed[entry] = f"tree:>{UNTRACKED_DIR_CAP}"
        else:
            kept.extend(members)
    if len(kept) > UNTRACKED_CAP:
        truncated = True
        kept = kept[:UNTRACKED_CAP]
    cutoff = kept[-1] if truncated and kept else None
    return kept, collapsed, cutoff


def past_cutoff(path: str, cutoff: str | None) -> bool:
    """Tell whether path sorts past the start snapshot's truncated untracked window."""
    if cutoff is None:
        return False
    return path.encode("utf-8", "surrogateescape") > cutoff.encode("utf-8", "surrogateescape")


def repo_path(top: Path, rel: str) -> Path:
    """Resolve a repository-relative path under top, refusing paths that leave it."""
    root = os.path.normpath(top)
    prefix = root if root.endswith(os.sep) else root + os.sep
    target = os.path.normpath(top / rel)
    if not target.startswith(prefix) or target == root:
        message = f"repo path {rel!r} leaves {root}"
        raise ValueError(message)
    return Path(target)


def path_state(path: Path, *, hash_content: bool = True) -> str:
    """Fingerprint one dirty path: mode and content, size and mtime, link target, or nested repo."""
    try:
        if path.is_symlink():
            return "link:" + str(path.readlink())
        if path.is_dir():
            nested = git(path, "status", "--porcelain=v1", "-z") or ""
            head = git(path, "rev-parse", "HEAD") or ""
            digest = hashlib.sha256((head + nested).encode("utf-8", "surrogateescape")).hexdigest()
            return "dir:" + digest
        if path.is_file():
            info = path.stat()
            # The owner's execute bit is the only permission git tracks.
            mode = "exec:" if info.st_mode & stat.S_IXUSR else ""
            if not hash_content or info.st_size > HASH_MAX_BYTES:
                return f"{mode}stat:{info.st_size}:{info.st_mtime_ns}"
            return mode + hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError as error:
        return f"unreadable:{error.errno}"
    return "absent"


def _recheck_known(
    top: Path,
    files: dict[str, str],
    known: set[str] | None,
    known_trees: set[str] | None,
    *,
    use_hash: bool,
) -> None:
    """Record round-start paths and collapsed trees missing from files after cap truncation."""
    for p in known or ():
        if p not in files:
            files[p] = path_state(repo_path(top, p), hash_content=use_hash)
    for entry in known_trees or ():
        if entry not in files and untracked_members(top, entry) is None:
            files[entry] = f"tree:>{UNTRACKED_DIR_CAP}"


def snapshot(
    cwd: Path,
    *,
    hash_content: bool | None = None,
    known: set[str] | None = None,
    known_trees: set[str] | None = None,
    untracked_end: str | None = None,
) -> Json | None:
    """Record HEAD and a fingerprint of every dirty or known path in cwd's repository."""
    top_out = git(cwd, "rev-parse", "--show-toplevel")
    if top_out is None:
        return None
    top = Path(top_out.removesuffix("\n"))
    head = (git(top, "rev-parse", "--verify", "-q", "HEAD") or "").removesuffix("\n")
    status = git(top, "status", "--porcelain=v1", "-z", "--untracked-files=normal")
    if status is None:
        return None
    tracked, untracked = porcelain_entries(status)
    kept_untracked, collapsed, cutoff = expand_untracked(top, untracked)
    paths = list(tracked) + kept_untracked
    use_hash = len(paths) <= HASH_COUNT_CAP if hash_content is None else hash_content
    files: dict[str, str] = {}
    for p in paths:
        if (
            p not in tracked
            and known is not None
            and p not in known
            and past_cutoff(p, untracked_end)
        ):
            continue
        prefix = f"{tracked[p]}:" if p in tracked else ""
        # At round end, paths absent from the start snapshot are already known changed.
        if known is not None and p not in known:
            files[p] = f"{prefix}new"
        else:
            files[p] = f"{prefix}{path_state(repo_path(top, p), hash_content=use_hash)}"
    for entry, tree_state in collapsed.items():
        if (
            known_trees is not None
            and entry not in known_trees
            and past_cutoff(entry, untracked_end)
        ):
            continue
        files[entry] = tree_state
    # Paths and collapsed trees dirty at round start get re-checked even when
    # clean or pushed past the untracked cap now, so a cap shift reports nothing.
    _recheck_known(top, files, known, known_trees, use_hash=use_hash)
    return {
        "top": str(top),
        "head": head,
        "hashed": use_hash,
        "untracked_end": cutoff,
        "files": files,
    }


def changed_files(start: Json | None, end: Json | None) -> list[str]:
    """Paths whose working-tree state or committed content changed between snapshots."""
    if start is None or end is None or start["top"] != end["top"]:
        return []
    start_files = cast("dict[str, str]", start["files"])
    end_files = cast("dict[str, str]", end["files"])
    names = set(start_files) | set(end_files)
    collapsed_roots = [
        n
        for n in names
        if start_files.get(n, "").startswith("tree:") or end_files.get(n, "").startswith("tree:")
    ]
    changed: set[str] = set()
    for name in names:
        if start_files.get(name) == end_files.get(name):
            continue
        parent = next(
            (root for root in collapsed_roots if name != root and name.startswith(root)),
            None,
        )
        changed.add(parent or name)
    start_head, end_head = str(start["head"]), str(end["head"])
    top = Path(str(end["top"]))
    if end_head and start_head != end_head:
        committed = (
            git(top, "diff", "--name-only", "-z", "--no-renames", start_head, end_head)
            if start_head
            else git(top, "ls-tree", "-r", "--name-only", "-z", end_head)
        )
        changed.update(p for p in (committed or "").split("\0") if p)
    return sorted(changed)


def in_codex_home(cwd: Path) -> bool:
    """Codex's own background threads (memory consolidation) run inside CODEX_HOME."""
    home = os.environ.get("CODEX_HOME")
    if not home:
        return False
    home_path = Path(home)
    if not home_path.is_absolute():
        home_path = Path.cwd() / home_path
    codex_root = Path(os.path.normpath(home_path))
    cwd_norm = Path(os.path.normpath(cwd if cwd.is_absolute() else Path.cwd() / cwd))
    return cwd_norm.is_relative_to(codex_root) or cwd.resolve().is_relative_to(codex_root)


def round_key(payload: Json) -> str:
    """Codex scopes a round to its turn id; Claude has one round at a time."""
    return str(payload.get("turn_id") or "main")


def read_state(path: Path) -> Json:
    """Load the state file, or an empty state."""
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except OSError, ValueError:
        return {}
    return cast("Json", value) if isinstance(value, dict) else {}


def write_state(path: Path, value: Json) -> None:
    """Replace the state file atomically."""
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle)
        tmp.replace(path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def first_line(text: object, limit: int = 200) -> str:
    """First non-blank line of text, shortened."""
    for line in str(text or "").splitlines():
        if line.strip():
            return line.strip()[:limit]
    return ""


def error_line(output: str, limit: int = 200) -> str:
    """The line of a failed command's output that names the error, or its last line."""
    last = named = ""
    traceback_indent: int | None = None
    panicked = caused = poisoned = False
    for line in ANSI_STYLE.sub("", output).splitlines():
        text = line.strip()
        if not text:
            continue
        # The notice of a timeout comes before the output so far.
        if not last and text.startswith("Command timed out"):
            return text[:limit]
        last = text
        indent = len(line) - len(line.lstrip())
        if panicked:
            panicked = False
            caused = poisoned = True
            named = text
        elif text == TRACEBACK:
            traceback_indent = indent
        elif traceback_indent is not None:
            # The exception follows the deeper frames, whatever its name.
            if indent <= traceback_indent:
                traceback_indent = None
                caused = True
                named = text
        elif ERROR_LINE.search(text) and not (
            ERROR_SUMMARY.match(text)
            or QUOTED_ERROR.match(text)
            # A tool's own "error: ..." only sums up the exception or panic above it.
            or (caused and text.lower().startswith("error: "))
            # The first panic often sets off others.
            or (poisoned and "panicked at" in text)
        ):
            named = text
            # Rust puts the reason on the line after "thread 'main' panicked at src/main.rs:2:5:".
            panicked = "panicked at" in text and text.endswith(":")
        elif not named and (WEAK_ERROR_LINE.search(text) or ERROR_SUMMARY.match(text)):
            named = text
    return (named or last)[:limit]


def span(text: object, limit: int = 160) -> str:
    """First and last non-blank lines of text; the last one decides a script's exit."""
    lines = [line.strip() for line in str(text).splitlines() if line.strip()]
    if len(lines) > 1:
        return f"{lines[0][: limit // 2]} ... {lines[-1][: limit // 2]}"
    return lines[0][:limit] if lines else ""


def describe_input(tool_input: object) -> str:
    """A one-line description of a tool call's input."""
    if isinstance(tool_input, dict):
        fields = cast("Json", tool_input)
        for key in INPUT_KEYS:
            if fields.get(key):
                return span(fields[key])
    return first_line(json.dumps(tool_input), 160)


def tool_command(tool_input: object) -> str:
    """The shell command of a Bash call, or an empty string."""
    if isinstance(tool_input, dict):
        return str(cast("Json", tool_input).get("command") or "")
    return ""


def add_backticks(text: str, bodies: list[str] | None) -> None:
    """Add the code inside each `...` of some text, and inside its own substitutions."""
    if bodies is not None:
        for escaped in BACKTICKS.findall(text):
            body = re.sub(r"\\([\\`$])", r"\1", escaped)
            bodies.append(body)
            shell_code(body, bodies=bodies)


def is_arithmetic(text: str, start: int, end: int) -> bool:
    """Tell $((...)) from a substitution that opens with a subshell."""
    depth = 0
    for bracket in re.compile(r"[()]").finditer(text, start + 2, end):
        depth += 1 if bracket[0] == "(" else -1
        if depth == 0:
            return text.startswith("$((", start) and bracket.end() == end - 1
    return False


def substitution_end(text: str, opening: re.Match[str], bodies: list[str] | None) -> int:
    """The position after a substitution. Adds the code inside it to bodies."""
    end = shell_code(text, opening.end(), nested=True, bodies=bodies)[1]
    # Arithmetic runs no command itself.
    if bodies is not None and not is_arithmetic(text, opening.start("substitution"), end):
        bodies.append(text[opening.end() : end - 1])
    return end


def quoted_end(text: str, pos: int, bodies: list[str] | None) -> int:
    """The position after the double-quoted string whose text starts at pos."""
    while match := QUOTED_TEXT.match(text, pos):
        pos = match.end()
        if match["substitution"]:
            pos = substitution_end(text, match, bodies)
        elif match["backticks"]:
            add_backticks(match["backticks"], bodies)
        else:
            break
    return pos


def heredoc_end(text: str, pos: int, heredoc: re.Match[str], bodies: list[str] | None) -> int:
    """The position after a heredoc body that starts at pos, or pos when nothing ends it.

    Substitutions in the body run, unless its tag is quoted.
    """
    indent = r"\t*" if heredoc["tabs"] else ""
    end = re.compile(rf"^{indent}{re.escape(heredoc['tag'])}$", re.MULTILINE).search(text, pos)
    if not end:
        return pos
    if not heredoc["quote"] and "\\" not in heredoc[0]:
        body = text[pos : end.start()]
        read = 0
        while read < len(body):
            read = quoted_end(body, read, bodies)
    return end.end()


def shell_code(
    text: str, pos: int = 0, *, nested: bool = False, bodies: list[str] | None = None
) -> tuple[str, int]:
    """The shell code from pos, and where it ends: at its closing parenthesis when nested.

    Quoted text and process substitutions become "_", and command substitutions,
    quoted or not, "$_"; comments and heredoc bodies are dropped, so any operator left
    belongs to the code itself. Code quoted for another program, such as an ssh host's
    shell, is not read. The code inside each command substitution goes to bodies.
    """
    code: list[str] = []
    heredocs: list[re.Match[str]] = []
    depth = 0
    while match := SHELL_TOKEN.match(text, pos):
        pos = match.end()
        piece = match[0]
        if match["code"]:
            depth += (piece == "(") - (piece == ")")
            if nested and depth < 0:
                break
        elif match["newline"]:
            for heredoc in heredocs:
                pos = heredoc_end(text, pos, heredoc, bodies)
            heredocs.clear()
        else:
            piece = "" if match["dropped"] else "$_" if piece.startswith(("$(", "`")) else "_"
            if piece == "$_" and match["masked"]:
                add_backticks(match[0], bodies)
            if match["heredoc"]:
                heredocs.append(match)
            elif match["quoted"]:
                start, pos = pos, quoted_end(text, pos, bodies)
                piece = "$_" if SUBSTITUTED.search(text, start, pos) else "_"
            elif match["substitution"]:
                start, pos = match.start(), substitution_end(text, match, bodies)
                runs = SUBSTITUTED.search(text, start + 2, pos)
                piece = "_" if is_arithmetic(text, start, pos) and not runs else piece
        code.append(piece)
    return "".join(code), pos


def assigned_code(command: str, name: str) -> str:
    """The code inside a command's final name=$(...), or "" when it does not end that way."""
    for opening in re.finditer(rf'\b{name}("?)\$\(', command):
        end = shell_code(command, opening.end(), nested=True)[1]
        rest = command[end:].removeprefix(opening[1])
        if not shell_code(rest)[0].strip("); \t\n"):
            return command[opening.end() : end - 1]
    return ""


def last_statement(code: str) -> str:
    """The statement whose status is the code's, with each group reduced to its last one.

    "make && (cd x; rg y)" gives "make && ( rg y)".
    """
    kept: list[str] = []
    depth = 0
    # The group whose earlier statements are being left out.
    skipped: int | None = None
    pos = len(code)
    ends = {match.start(): match.end() for match in STATEMENT_END.finditer(code)}
    starts = {end: start for start, end in ends.items()}
    while pos > 0:
        if pos in starts:
            pos = starts[pos]
            if skipped is None and "".join(kept).strip(") \t"):
                if depth <= 0:
                    break
                skipped = depth
            continue
        pos -= 1
        char = code[pos]
        depth += char == ")"
        if char == "(":
            if skipped == depth:
                skipped = None
            depth -= 1
        if skipped is None:
            kept.append(char)
    return "".join(reversed(kept))


type Statements = list[list[list[str]]]


def flat_code(command: str, status: int | None, *, whole: bool = False) -> str:
    """A command's own code, with loops and brace groups as "(...)" and piped groups as "_".

    An exit with a number other than status did not end it, so that becomes "true".
    The whole code also has the commands that end loops, and output redirections of groups.
    """
    code = CONTINUED.sub(r"\1 ", shell_code(command)[0].strip())
    code = CONDITION.sub("[[ _ ]]", REDIRECT.sub("", ERROR_REDIRECT.sub("2>", code)))
    code = CD_GUARD.sub(r"\1", code)
    code = EXIT.sub(lambda end: end[0] if end[1] == str(status) else "true", code)
    loops = 1
    while loops:
        code, loops = LOOP.subn(r"(\1\2)" if whole else r"(\2)", code)
    code = BRACE.sub(lambda brace: "(" if brace[0] == "{" else ")", code)
    redirect = GROUP_INPUT if whole else GROUP_REDIRECT
    return redirect.sub(")", PIPED_GROUP.sub("_ ", code))


def split_statements(code: str) -> Statements:
    """Each statement's stages by "&&" and "|", followed by the statement that decides."""
    statements = [
        [
            [ENVIRONMENT.sub("", stage.lstrip(" \t(")) for stage in PIPE.split(part)]
            for part in text.split("&&")
        ]
        for text in [*STATEMENT_END.split(code), last_statement(code)]
    ]
    if PIPEFAIL.search(code):
        # A filter at the end of a pipeline passes on an earlier status.
        for part in (part for parts in statements for part in parts):
            while len(part) > 1 and FILTER.match(part[-1]):
                part.pop()
    return statements


def commands(code: str) -> list[str]:
    """Each command of some shell code, without keywords and variables set for it."""
    stages = [
        ENVIRONMENT.sub("", KEYWORDS.sub("", stage)).strip()
        for text in STATEMENT_END.split(code)
        for part in text.split("&&")
        for stage in PIPE.split(part)
    ]
    return [stage for stage in stages if stage.strip(") ")]


def substituted(command: str, status: int | None) -> list[str]:
    """Each command inside the substitutions of a command, such as $(...) and <(...)."""
    bodies: list[str] = []
    shell_code(command, bodies=bodies)
    return [stage for body in bodies for stage in commands(flat_code(body, status, whole=True))]


def only_reads(command: str, status: int | None, error: str) -> bool:
    """Tell whether the substitutions of a command only read, and none of them failed."""
    if LOUD_ERROR.search(error) or ERRORS_AWAY.search(command):
        return False
    return all(
        READER.match(stage) and LOUD_READER.match(stage) for stage in substituted(command, status)
    )


def stands_for_failure(command: str, status: int, error: str, deciding: Statements) -> bool:
    """Tell whether a deciding test can stand for a failure of another command.

    It can for any command before it, through a variable, a file or its output.
    """
    if not any(STATUS_TEST.match(part[-1]) for parts in deciding for part in parts):
        return False
    if READER_ERROR.search(error) or AWK_EXIT.search(command):
        return True
    code = flat_code(command, status, whole=True)
    return not all(
        HARMLESS.match(stage) or READER.match(stage) or ANSWERED[1].match(stage)
        for stage in [*commands(code), *substituted(command, status)]
    )


def hides_failure(command: str, status: int | None) -> bool:
    """Tell whether a command that printed nothing can have ended early on a failure.

    A failure leaves a message, unless that went to a file, a pipe or a variable.
    """
    code = flat_code(command, status, whole=True)
    early = ENDS_EARLY.search(code)
    pipefail = PIPEFAIL.search(code)
    if not early and not pipefail:
        return False
    if AWK_EXIT.search(command):
        return True
    block = (early and GROUP_OUTPUT.search(code)) or (pipefail and BLOCK_PIPED.search(code))
    answer = ANSWERED[status or 0]
    hidden = [
        stage
        for text in (STATEMENT_END.split(code) if early or block else [last_statement(code)])
        for part in text.split("&&")
        if block or ">" in part or PIPE.search(part)
        for stage in commands(part)[0 if pipefail else -1 :]
    ]
    if early or "$_" in last_statement(code):
        hidden += substituted(command, status)
    return not all(
        SETUP.match(stage)
        or answer.match(stage)
        or ((READER.match(stage) or HARMLESS.match(stage)) and "2>" not in stage)
        for stage in hidden
    )


def shows_error(command: str, error: str) -> bool:
    """Tell whether the output names an error of the shell or of a filter that decides."""
    filtered = PIPEFAIL.search(command) and FILTER_ERROR.search(error)
    return bool(filtered or COMMAND_ERROR.search(error))


def is_answer(command: str, status: int | None, error: str) -> bool:
    """Whether an exit status is the documented answer of the command's last statement."""
    answer = ANSWERED.get(status or 0)
    if not answer or shows_error(command, error):
        return False
    code = flat_code(command, status)
    silent = not error.partition("\n")[2].strip()
    if silent:
        code = LOUD_EXIT.sub("", code)
    if DELIBERATE.search(code):
        return False
    statements = split_statements(code)
    last = statements[-1]
    deciding = statements if ENDS_EARLY.search(code) else [last]
    pipefail = PIPEFAIL.search(code)
    if stands_for_failure(command, status or 0, error, deciding) or (
        silent and hides_failure(command, status)
    ):
        return False
    # The status of name=$(...) is that of the code inside.
    if assignment := ASSIGNMENT.fullmatch(last[-1][-1]):
        inner = assigned_code(command, assignment[1])
        if pipefail:
            inner = f"set -o pipefail; {inner}"
        # zsh and bash's POSIX mode pass this on to the code inside.
        if ERREXIT.search(code):
            inner = f"set -e; {inner}"
        if not is_answer(inner, status, error):
            return False
        # The same assignment also ends the split statements, before any empty ones.
        split = next(parts for parts in reversed(statements[:-1]) if parts != [[""]])
        last[-1][-1] = split[-1][-1] = "true"
    elif not any(answer.match(part[-1]) for part in last):
        return False
    # The status can also be another command's: any joined with "&&", with pipefail any of
    # a pipeline, and any earlier statement's if that can end the command. All of those
    # must be setup or an answer too. A failure in the last two cases also leaves a message.
    first = 0 if pipefail and not silent else -1
    checked = [last] if silent else deciding
    reads = only_reads(command, status, error)
    return all(
        not stage
        or SETUP.match(stage)
        or answer.match(stage)
        or (reads and ASSIGNMENT.fullmatch(stage))
        for statement in checked
        for part in statement
        for stage in part[first:]
    )


def log_failure(payload: Json) -> Json | None:
    """Append one failed tool call to the session log."""
    agent = str(payload.get("agent_type") or "main")
    if payload.get("is_interrupt") or agent.endswith("-observer"):
        return None
    error = str(payload.get("error") or "")
    tool_input: object = payload.get("tool_input")
    command = tool_command(tool_input)
    exit_match = re.match(r"Exit code (\d+)", error)
    status = int(exit_match.group(1)) if exit_match else None
    # A command's error follows its other output; any other tool leads with it.
    detail = error_line(error.partition("\n")[2]) if exit_match else first_line(error)
    entry = {
        "time": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "agent": agent,
        "tool": payload.get("tool_name"),
        "input": describe_input(tool_input),
        "error": detail or first_line(error),
        "exit": status,
        "benign": payload.get("tool_name") in SHELL_TOOLS and is_answer(command, status, error),
    }
    with (state_dir(payload) / "failures.jsonl").open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(entry) + "\n")
    return None


def edited_paths(payload: Json) -> list[Path]:
    """The files an edit tool call changes: a symlink it names stands for its target."""
    tool_input = payload.get("tool_input")
    if payload.get("tool_name") == "apply_patch":
        names = [name.strip() for name in PATCH_PATH.findall(tool_command(tool_input))]
    elif isinstance(tool_input, dict):
        fields = cast("Json", tool_input)
        names = [str(fields[key]) for key in EDIT_PATH_KEYS if fields.get(key)][:1]
    else:
        names = []
    paths = [Path(str(payload.get("cwd") or Path.cwd())) / name for name in names]
    return list(dict.fromkeys(path.resolve() for path in paths))


def log_edit(payload: Json) -> Json | None:
    """Record the state an edit tool call left each of its files in."""
    if in_codex_home(Path(str(payload.get("cwd") or Path.cwd()))):
        return None
    now = time.time()
    lines = [
        json.dumps({"time": now, "path": str(path), "state": path_state(path)}) + "\n"
        for path in edited_paths(payload)
    ]
    if lines:
        with (state_dir(payload) / "edits.jsonl").open("a", encoding="utf-8") as handle:
            handle.write("".join(lines))
    return None


def logged_edits(log_path: Path, since: float) -> dict[str, str]:
    """The last recorded state of each path a session's edit tools touched since a time."""
    try:
        # File times can lag the clock that entries use by a few milliseconds.
        if log_path.stat().st_mtime < since - 1:
            return {}
        lines = log_path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return {}
    edits: dict[str, str] = {}
    for line in lines:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict) and entry.get("time", 0) >= since:
            edits[str(entry.get("path"))] = str(entry.get("state"))
    return edits


def edited_elsewhere(directory: Path, files: list[str], start: Json | None) -> set[str]:
    """Changed files that are as another session's edit tool left them during this round.

    A file this session's own edit tools touched is never one of them.
    """
    since = start.get("time") if start else None
    if start is None or not files or not isinstance(since, float):
        return set()
    top = Path(str(start["top"]))
    own_log = directory / "edits.jsonl"
    own = logged_edits(own_log, since)
    others = [
        logged_edits(log, since)
        for log in (SCRATCH / "sessions").glob("*/hooks/round-report/edits.jsonl")
        if log != own_log
    ]
    elsewhere: set[str] = set()
    for name in files:
        path = str(top / name)
        states = {edits[path] for edits in others if path in edits}
        if states and path not in own and path_state(Path(path)) in states:
            elsewhere.add(name)
    return elsewhere


def log_line_count(log_path: Path) -> int:
    """Number of recorded lines in the failure log, or 0 if absent."""
    try:
        return len(log_path.read_text(encoding="utf-8").splitlines())
    except OSError:
        return 0


def pins(top: Path, name: str, head: str) -> list[str | None]:
    """The commits that head, if there is one, and the index record for a submodule."""
    path = name.rstrip("/")
    return [
        git(top, "rev-parse", "-q", "--verify", f"{ref}:{path}") if ref is not None else None
        for ref in (head or None, "")
    ]


def nested_snapshots(start: Json) -> dict[str, Json | None]:
    """Snapshot the dirty submodules and nested repositories a snapshot lists."""
    top = Path(str(start["top"]))
    names = [
        name
        for name in cast("dict[str, str]", start["files"])
        if (repo_path(top, name) / ".git").exists()
    ]
    snapshots = {name: snapshot(repo_path(top, name)) for name in names[:NESTED_CAP]}
    for name, inner in snapshots.items():
        if inner:
            inner["pins"] = pins(top, name, str(start["head"]))
    return snapshots


def round_start(payload: Json) -> Json | None:
    """Snapshot the working tree and failure-log cursor at the start of a main-agent round."""
    cwd = Path(str(payload.get("cwd") or Path.cwd()))
    if payload.get("agent_id") or in_codex_home(cwd):
        return None
    directory = state_dir(payload)
    state_path = directory / "state.json"
    state = read_state(state_path)
    state["cursor"] = log_line_count(directory / "failures.jsonl")
    started = time.time()
    start = snapshot(cwd)
    if start:
        start["time"] = started
    state["starts"] = {round_key(payload): start}
    write_state(state_path, state)
    # Slow nested repositories can run into the hook's timeout, so the rest is saved first.
    if start and (nested := nested_snapshots(start)):
        start["nested"] = nested
        write_state(state_path, state)
    return None


def capped(items: list[str]) -> list[str]:
    """At most LIST_CAP items, with a count of the rest."""
    more = len(items) - LIST_CAP
    return items[:LIST_CAP] + ([f"... and {more} more"] if more > 0 else [])


def new_failures(log_path: Path, cursor: int) -> tuple[list[Json], int]:
    """Non-benign log entries past cursor, and the new cursor."""
    try:
        lines = log_path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return [], cursor
    failures: list[Json] = []
    for line in lines[cursor:]:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict) and not cast("Json", entry).get("benign"):
            failures.append(cast("Json", entry))
    return failures, len(lines)


def block_reason(unmentioned: list[str], failure_lines: list[str]) -> str:
    """The instruction that sends the agent back to complete its summary."""
    reason = [
        (
            "Round report check: before ending, lead with your substantive summary of "
            "changes, then append a brief validation section that:"
        ),
    ]
    if unmentioned:
        reason.append(
            "- names each of these files that git shows changed this round, and says so "
            "where another session sharing the tree changed one:",
        )
        reason += [f"    {f}" for f in capped(unmentioned)]
    if failure_lines:
        reason.append(
            "- briefly accounts for each failed tool call below: what failed, why, and "
            "whether it affects the result; call one unrelated only with the evidence:",
        )
        reason += [f"    {f}" for f in capped(failure_lines)]
    reason.append(
        "- summarizes each test or check you ran and its outcome, noting any failures "
        "or skips (quote result lines only for failures, skips, or caveats).",
    )
    return "\n".join(reason)


def end_snapshot(start: Json) -> Json | None:
    """Snapshot start's repository again, re-checking every path start recorded."""
    files = cast("dict[str, str]", start["files"])
    trees = {name for name, state in files.items() if state.startswith("tree:")}
    return snapshot(
        Path(str(start["top"])),
        hash_content=bool(start.get("hashed", True)),
        known=files.keys() - trees,
        known_trees=trees,
        untracked_end=cast("str | None", start.get("untracked_end")),
    )


def round_end(payload: Json) -> Json | None:
    """Report the round's changed files and failures; block once if unaccounted."""
    if in_codex_home(Path(str(payload.get("cwd") or Path.cwd()))):
        return None
    directory = state_dir(payload)
    state_path = directory / "state.json"
    log_path = directory / "failures.jsonl"
    state = read_state(state_path)
    failures, cursor = new_failures(log_path, int(cast("int", state.get("cursor", 0))))
    starts = cast("dict[str, Json | None]", state.get("starts") or {})
    start = starts.get(round_key(payload))
    changes = round_changes(directory, start) if start else Changes([], [], {})
    output = round_output(payload, changes, failures, log_path, start=start)
    state["cursor"] = cursor
    if output is None or "decision" not in output:
        starts.pop(round_key(payload), None)
    state["starts"] = starts
    write_state(state_path, state)
    return output


def path_mentioned(path: str, message: str, top: str | None = None) -> bool:
    """Tell whether path appears as a complete relative or repo-rooted path token.

    A submodule or nested repository is one entry to git, so a path inside it counts too.
    """
    prefixes = [r"\./"]
    if top:
        clean_top = top.rstrip("/")
        prefixes.append(rf"(?:file://)?{re.escape(clean_top)}/")
        home = os.environ.get("HOME", "").rstrip("/")
        if home and clean_top == home:
            prefixes.append(r"~/")
        elif home and clean_top.startswith(home + "/"):
            prefixes.append(rf"~/{re.escape(clean_top.removeprefix(home + '/'))}/")
    prefix = f"(?:{'|'.join(prefixes)})?"
    target = rf"{re.escape(path.rstrip('/'))}/?" if path.endswith("/") else re.escape(path)
    end = r"(?![A-Za-z0-9_/-]|\.[A-Za-z0-9_-])"
    if top and (Path(top) / path / ".git").exists():
        target, end = re.escape(path.rstrip("/")), rf"(?:/|{end})"
    return bool(re.search(rf"(?<![A-Za-z0-9_./~-]){prefix}{target}{end}", message))


def nested_start(start: Json, name: str) -> Json | None:
    """A nested repository's state at round start; None when it was not recorded."""
    recorded = cast("dict[str, Json | None]", start.get("nested") or {})
    if name in cast("dict[str, str]", start["files"]):
        return recorded.get(name)
    # Staging an untracked repository drops the slash from its name.
    if f"{name}/" in recorded:
        return recorded[f"{name}/"]
    # A submodule clean at round start had its pinned commit checked out.
    top = Path(str(start["top"]))
    pinned = pins(top, name, str(start["head"]))[0]
    head = (pinned or "").strip()
    return {"top": str(repo_path(top, name)), "head": head, "files": {}, "pins": [pinned, pinned]}


def nested_changes(start: Json, name: str) -> tuple[list[str], list[str], bool]:
    """Files and commits that changed inside a submodule or nested repository this round.

    Also tells whether files are missing from the list, because there are too many.
    """
    repo = repo_path(Path(str(start["top"])), name)
    before = nested_start(start, name) if (repo / ".git").exists() else None
    if before is None:
        return [], [], False
    # A repository without a commit at round start got all of its commits this round.
    revisions = f"{before['head']}..HEAD" if before["head"] else "HEAD"
    commits = git(repo, "rev-list", f"--max-count={NESTED_COMMIT_CAP}", revisions)
    after = end_snapshot(before)
    partial = any(
        state.get("untracked_end")
        or any(
            entry.startswith("tree:") for entry in cast("dict[str, str]", state["files"]).values()
        )
        for state in (before, after)
        if state
    )
    return changed_files(before, after), (commits or "").split(), partial


def round_changes(directory: Path, start: Json) -> Changes:
    """Everything that changed since start, split by the session that has to account for it."""
    changed = set(changed_files(start, end_snapshot(start)))
    # git's status stays the same when a dirty file inside a nested repository changes
    # again, so those recorded at round start are compared file by file.
    recorded = cast("dict[str, Json | None]", start.get("nested") or {})
    nested = {
        name: inner
        for name in changed | recorded.keys()
        if any((inner := nested_changes(start, name))[:2])
    }
    changed |= nested.keys()
    elsewhere = edited_elsewhere(directory, sorted(changed), start)
    top = Path(str(start["top"]))
    for name, (files, _, partial) in nested.items():
        before = nested_start(start, name) or {}
        inside: Json = {"top": str(repo_path(top, name)), "time": start.get("time")}
        # No edit tool moves the submodule's own commit or the one its parent records.
        moved = (
            git(repo_path(top, name), "rev-parse", "-q", "--verify", "HEAD") or ""
        ).strip() != before.get("head") or pins(top, name, "HEAD") != before.get("pins")
        if not (moved or partial) and edited_elsewhere(directory, files, inside) == set(files):
            elsewhere.add(name)
    return Changes(sorted(changed - elsewhere), sorted(elsewhere), nested)


def nested_mentioned(start: Json, name: str, message: str, changes: Changes) -> bool:
    """Tell whether message names a file or commit that changed inside a nested repository.

    A file name that also changed in the outer or another nested repository could mean
    either, so it does not count.
    """
    changed, commits, _ = changes.nested.get(name, ([], [], False))
    taken = {*changes.files, *changes.elsewhere}
    # Staging an untracked repository lists it a second time, without the slash.
    taken.update(
        *(
            files
            for other, (files, *_) in changes.nested.items()
            if other.rstrip("/") != name.rstrip("/")
        )
    )
    files = [path for path in changed if path not in taken]
    repo = display_path(str(Path(str(start["top"])) / name))
    hashes = tuple(COMMIT_HASH.findall(message))
    return any(path_mentioned(display_path(path), message, repo) for path in files) or any(
        commit.startswith(hashes) for commit in commits
    )


def display_path(path: str) -> str:
    """Replace surrogate-escaped non-UTF-8 bytes so JSON output stays valid Unicode."""
    return path.encode("utf-8", "surrogateescape").decode("utf-8", "replace")


def round_output(
    payload: Json,
    changes: Changes,
    failures: list[Json],
    log_path: Path,
    *,
    start: Json | None = None,
) -> Json | None:
    """The round report, with a block when files or failures are unaccounted for."""
    files, elsewhere = changes.files, changes.elsewhere
    if not files and not elsewhere and not failures:
        return None

    display_files = [display_path(f) for f in files]
    elsewhere_files = [display_path(f) for f in elsewhere]
    display_top = display_path(str(start["top"])) if start else None
    failure_lines = [
        f"{e.get('agent')} {e.get('tool')}: {e.get('input')} -> {e.get('error') or 'failed'}"
        for e in failures
    ]
    shown: list[str] = []
    if display_files:
        shown.append(f"Files changed this round ({len(display_files)}):")
        shown += [f"  {f}" for f in capped(display_files)]
    if elsewhere_files:
        shown.append(f"Files another session edited this round ({len(elsewhere_files)}):")
        shown += [f"  {f}" for f in capped(elsewhere_files)]
    if failures:
        shown.append(
            f"Failed tool calls this round ({len(failures)}), log {display_path(str(log_path))}:",
        )
        shown += [f"  {f}" for f in capped(failure_lines)]
    output: Json = {"systemMessage": "Round report\n" + "\n".join(shown)}

    message = str(payload.get("last_assistant_message") or "")
    unmentioned = [
        shown_name
        for name, shown_name in zip(files, display_files, strict=True)
        if not path_mentioned(shown_name, message, display_top)
        and not (start and nested_mentioned(start, name, message, changes))
    ]
    if not payload.get("stop_hook_active") and (unmentioned or failures):
        output["decision"] = "block"
        output["reason"] = block_reason(unmentioned, failure_lines)
    return output


def last_response(transcript: object) -> str:
    """Text of the newest model response in an Antigravity transcript's current turn."""
    if not isinstance(transcript, str) or not transcript:
        message = "Stop payload has no transcriptPath"
        raise ValueError(message)
    with Path(transcript).open("rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        start = max(0, size - TRANSCRIPT_TAIL_BYTES)
        handle.seek(start)
        lines = handle.read().splitlines()
    # A tail read can start mid-record; any other unreadable record is an error.
    if start > 0 and lines:
        lines = lines[1:]
    for line in reversed(lines):
        if not line.strip():
            continue
        step = json.loads(line)
        if not isinstance(step, dict):
            continue
        fields = cast("Json", step)
        if fields.get("type") == "USER_INPUT":
            return ""
        if fields.get("type") == "PLANNER_RESPONSE":
            content = fields.get("content")
            return content if isinstance(content, str) else ""
    if start > 0:
        message = f"no model response in the last {TRANSCRIPT_TAIL_BYTES} bytes of {transcript}"
        raise ValueError(message)
    return ""


def agy_failure(call: Json, payload: Json) -> str | None:
    """The error of a failed Antigravity tool call in Claude Code's form, or None."""
    error = str(payload.get("error") or "")
    error_exit = (
        AGY_EXIT_ERROR.fullmatch(error.strip()) if call.get("name") == "run_command" else None
    )
    if error_exit:
        return f"Exit code {error_exit.group(1)}\n{error}"
    if error:
        return error
    header, _, output = str(payload.get("result") or "").partition(AGY_OUTPUT)
    exit_match = AGY_EXIT.search(header) if call.get("name") == "run_command" else None
    if not exit_match or exit_match.group(1) == "0":
        return None
    return f"Exit code {exit_match.group(1)}\n{output}"


def antigravity_stop(payload: Json) -> Json:
    """Claude Code's Stop fields for an Antigravity Stop payload."""
    # continuationActive stays false after a continuation in agy 1.5.23; executionNum counts it.
    continued = (
        bool(payload.get("continuationActive"))
        or int(cast("int", payload.get("executionNum") or 0)) > 0
    )
    finished = payload.get("terminationReason") == "NO_TOOL_CALL"
    # Only a stop that can send the agent back reads the reply.
    if continued or not finished:
        return {"stop_hook_active": True}
    return {"last_assistant_message": last_response(payload.get("transcriptPath"))}


def from_antigravity(command: str, payload: Json) -> Json | None:
    """Map an Antigravity payload onto Claude Code's fields; None for an event to skip."""
    conversation = payload.get("conversationId")
    root = payload.get("rootConversationId") or conversation
    mapped: Json = {"session_id": root, "cwd": payload.get("cwd")}
    if conversation != root:
        mapped |= {"agent_id": conversation, "agent_type": "subagent"}
    if command == "round-start":
        # invocationNum restarts at 0 for each user message, and a Stop continuation keeps counting.
        return mapped if payload.get("invocationNum", 0) == 0 else None
    if command == "round-end":
        return None if "agent_id" in mapped else mapped | antigravity_stop(payload)
    call = payload.get("toolCall")
    if not isinstance(call, dict):
        return None
    call_fields = cast("Json", call)
    error = agy_failure(call_fields, payload)
    # log-failure records failed calls, log-edit completed ones.
    if (error is None) == (command == "log-failure"):
        return None
    args = call_fields.get("args")
    tool_input = (
        {AGY_ARG_KEYS.get(key, key): value for key, value in cast("Json", args).items()}
        if isinstance(args, dict)
        else args
    )
    return mapped | {"tool_name": call_fields.get("name"), "tool_input": tool_input, "error": error}


def to_antigravity(output: Json | None) -> Json | None:
    """Antigravity's Stop reply: continue with the report when it blocks; nothing otherwise."""
    if not output or output.get("decision") != "block":
        return None
    return {"decision": "continue", "reason": f"{output['systemMessage']}\n\n{output['reason']}"}


HANDLERS = {
    "log-failure": log_failure,
    "log-edit": log_edit,
    "round-start": round_start,
    "round-end": round_end,
}


def main() -> None:
    """Dispatch the subcommand; a hook error is reported, never raised."""
    command = sys.argv[1]
    antigravity = False
    raw: object = None
    try:
        raw = cast("object", json.load(sys.stdin))
        antigravity = isinstance(raw, dict) and "conversationId" in raw
        payload = cast("Json", raw)
        if antigravity:
            mapped = from_antigravity(command, payload)
            output = to_antigravity(HANDLERS[command](mapped)) if mapped else None
        else:
            output = HANDLERS[command](payload)
    except Exception as error:  # noqa: BLE001 - surface the hook's failure without blocking
        message = f"round-report {command} hook failed: {error!r}"
        # Antigravity replies carry no display-only field, and an unparsed
        # payload may have come from Antigravity.
        if antigravity or raw is None:
            sys.stderr.write(message + "\n")
        if antigravity:
            sys.exit(1)
        output = {"systemMessage": message}
    if output:
        sys.stdout.write(json.dumps(output) + "\n")


if __name__ == "__main__":
    main()
