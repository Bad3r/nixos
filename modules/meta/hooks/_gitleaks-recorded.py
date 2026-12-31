# Copyright (c) 2026 Bad3r
"""Exit 0 when a baseline records every finding of a file scan, and 1 otherwise.

gitleaks compares a baseline by commit, which a scan of plain files lacks. Git
blame finds the commit and line that added the text, and with them the
fingerprint that a scan of the history gives the same finding.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path
from typing import Any

_, repo, baseline, report, scanned = sys.argv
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


def origin(finding: dict[str, Any]) -> tuple[str, str, str, int] | None:
    """Return the finding as commit, file, rule and line of the history."""
    # The first folder is a commit, or index or worktree for text that is not
    # committed yet, which blame gives a commit of zeros. It follows a rename
    # that is only staged.
    found = Path(finding["File"])
    version, *parts = found.relative_to(scanned).parts
    path = str(Path(*parts))
    source = [version]
    if version in ("index", "worktree"):
        source = ["--contents", str(found.resolve()), "HEAD"]
    first, last = finding["StartLine"], finding["EndLine"]
    if finding["EndColumn"] == 0:
        # gitleaks sets no end for a match over several lines that reaches the
        # end of a file without a final newline, and repeats the first line.
        last = found.read_bytes().count(b"\n") + 1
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
    names = {line.removeprefix("filename ") for line in lines if line.startswith("filename ")}
    added = [match.groups() for line in lines if (match := HEADER.match(line))]
    commit, start = added[0][0], int(added[0][1])
    # A match over several lines is the recorded one only if one commit added
    # all of them, in this order.
    expected = [(commit, str(start + offset)) for offset in range(last - first + 1)]
    if added != expected or len(names) != 1:
        return None
    return commit, names.pop(), finding["RuleID"], start


recorded = Counter(
    (entry["Commit"], entry["File"], entry["RuleID"], entry["StartLine"])
    for entry in json.loads(Path(baseline).read_text(encoding="utf-8"))
)
findings = json.loads(Path(report).read_text(encoding="utf-8"))
# A line can hold several credentials of one rule, so each scanned file may
# have as many findings of a kind as the baseline records, and no more.
found = Counter((finding["File"], origin(finding)) for finding in findings)
known = sum(count for (_file, key), count in found.items() if key and count <= recorded[key])
print(
    f"hook-gitleaks: {baseline} records {known} of the {len(findings)} leaks found above",
    file=sys.stderr,
)
sys.exit(0 if known == len(findings) else 1)
