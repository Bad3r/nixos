# Copyright (c) 2026 Bad3r
"""Exit 0 when a baseline records every finding of a file scan, and 1 otherwise.

gitleaks compares a baseline by commit, which a scan of plain files lacks. Git
blame finds the commit and line that added the text, and with them the
fingerprint that a scan of the history gives the same finding.

Descriptor 3 is the baseline and 4 the report of the file scan.
"""

from __future__ import annotations

import ast
import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

_, repo, baseline, scanned = sys.argv
HEADER = re.compile(r"([0-9a-f]{40,64}) (\d+) \d+")
env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}


def git(*args: str) -> subprocess.CompletedProcess[str]:
    """Run git in the scanned repository. Lines of a file can hold any bytes."""
    return subprocess.run(
        ["git", "-C", repo, "-c", "core.quotePath=false", *args],
        capture_output=True,
        check=False,
        encoding="utf-8",
        env=env,
        errors="replace",
    )


def unquote(name: str) -> str:
    """Undo the C quoting that git keeps for names with quotes, backslashes or controls."""
    return ast.literal_eval(name) if name.startswith('"') else name


def origin(finding: dict[str, Any]) -> tuple[str, str, str, int] | None:
    """Return the finding as commit, file, rule and line of the history."""
    # The first folder is a commit, or index or worktree for text that is not
    # committed yet, which blame gives a commit of zeros. It follows a rename
    # that is only staged.
    version, *parts = Path(finding["File"]).relative_to(scanned).parts
    path = str(Path(*parts))
    source = [version]
    if version in ("index", "worktree"):
        source = ["--contents", finding["File"], "HEAD"]
    first, last = finding["StartLine"], finding["EndLine"]
    if finding["EndColumn"] == 0:
        # gitleaks sets no end for a match over several lines that reaches the
        # end of a file without a final newline, and repeats the first line.
        # Without an end, blame reads through the last line too.
        last = ""
    elif finding["EndColumn"] == 1 and last > first:
        # A match in decoded text keeps its final newline, which gitleaks
        # counts as the first column of the next line.
        last -= 1
    blame = git(
        "blame",
        # The user's blame.ignoreRevsFile would name an older commit.
        "--ignore-revs-file=",
        "--no-textconv",
        "--line-porcelain",
        f"-L{first},{last}",
        *source,
        "--",
        path,
    )
    if blame.returncode != 0:
        # A file that no commit has, so no baseline can record it either.
        return None
    lines = blame.stdout.split("\n")
    names = {
        unquote(line.removeprefix("filename ")) for line in lines if line.startswith("filename ")
    }
    added = [match.groups() for line in lines if (match := HEADER.match(line))]
    commit, start = added[0][0], int(added[0][1])
    # A match over several lines is the recorded one only if one commit added
    # all of them, in this order.
    expected = [(commit, str(start + offset)) for offset in range(len(added))]
    if added != expected or len(names) != 1:
        return None
    return commit, names.pop(), finding["RuleID"], start


with open(3, encoding="utf-8") as file:
    recorded = Counter(
        (entry["Commit"], entry["File"], entry["RuleID"], entry["StartLine"])
        for entry in json.load(file)
    )
with open(4, encoding="utf-8") as file:
    findings = json.load(file)
# A line can hold several credentials of one rule, so each scanned file may
# have as many findings of a kind as the baseline records, and no more.
keys = [(finding["File"], origin(finding)) for finding in findings]
found = Counter(keys)
known = 0
for finding, key in zip(findings, keys, strict=True):
    if key[1] and found[key] <= recorded[key[1]]:
        known += 1
        continue
    name = Path(finding["File"]).relative_to(scanned)
    print(
        f"hook-gitleaks: not recorded: {finding['RuleID']} in {name}, line {finding['StartLine']}",
        file=sys.stderr,
    )
print(
    f"hook-gitleaks: {baseline} records {known} of the {len(findings)} leaks found above",
    file=sys.stderr,
)
sys.exit(0 if known == len(findings) else 1)
