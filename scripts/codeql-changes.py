"""Select a CodeQL PR exemption. Git errors and uncertain inputs retain both scans."""

import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args])


# --no-abbrev gives full SHA-1 IDs. Without rename detection, only these
# single-path records are expected for a comparison between two commits.
HEADER = re.compile(rb":([0-7]{6}) ([0-7]{6}) ([0-9a-f]{40}) ([0-9a-f]{40}) ([ADMT])")
MODES = {b"000000", b"100644", b"100755", b"120000", b"160000"}


def valid_header(header):
    match = HEADER.fullmatch(header)
    if not match:
        return False
    old, new, before, after, status = match.groups()
    for mode, oid in ((old, before), (new, after)):
        if mode not in MODES or (mode == b"000000") != (oid == b"0" * 40):
            return False
    if old == new and before == after:
        return False
    if old == b"000000":
        return status == b"A"
    if new == b"000000":
        return status == b"D"
    return status == (b"M" if old[:3] == new[:3] else b"T")


def classify(event, base, head):
    if event != "pull_request":
        return "full"
    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, head)):
        return "full"
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        return "full"
    # A three-dot diff can silently choose one of several merge bases.
    try:
        bases = git("merge-base", "--all", base, head)
    except subprocess.CalledProcessError:
        return "full"
    if not re.fullmatch(rb"[0-9a-f]{40}\n", bases):
        return "full"

    raw = git(
        "diff", "--raw", "--no-abbrev", "--no-renames", "--ignore-submodules=none",
        "-z", f"{base}...{head}", "--",
    )
    # Every record is a header and one path, both NUL-terminated.
    fields = raw.split(b"\0")
    if not raw or fields.pop() != b"" or len(fields) % 2:
        return "full"
    if not all(valid_header(header) for header in fields[::2]):
        return "full"
    paths = fields[1::2]
    if all(path.startswith(b"docs/") and path.endswith(b".md") for path in paths):
        return "docs"
    if paths == [b".github/workflows/scorecard.yml"]:
        old, new, _, _, status = fields[0][1:].split()
        if status == b"M" and old == new and old in (b"100644", b"100755"):
            return "scorecard"
    return "full"


if __name__ == "__main__":
    print("scope=" + classify(*sys.argv[1:]))
