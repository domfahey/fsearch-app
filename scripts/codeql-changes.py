"""Select a CodeQL PR exemption. A failed command fails the job so both scans run."""

import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args])


def classify(event, base, head):
    if event != "pull_request":
        return "full"
    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, head)):
        return "full"
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        return "full"
    # A three-dot diff can silently choose one of several merge bases.
    if len(git("merge-base", "--all", base, head).splitlines()) != 1:
        return "full"

    raw = git(
        "diff", "--raw", "--no-renames", "--ignore-submodules=none",
        "-z", f"{base}...{head}", "--",
    )
    # With renames disabled every record is a header and one path, both NUL-terminated.
    fields = raw.split(b"\0")
    if not raw or fields.pop() != b"" or len(fields) % 2:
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
