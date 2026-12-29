#!/usr/bin/env bash
# Exercise the CodeQL classifier with real Git trees, independent of filesystem case and modes.
set -euo pipefail
classifier="$(cd "$(dirname "$0")" && pwd)/codeql-changes.py"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
git init -q
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
old=$(echo old | git hash-object -w --stdin)
new=$(echo new | git hash-object -w --stdin)
score=.github/workflows/scorecard.yml
put() { git update-index --add --cacheinfo "$1,$2,$3"; }
commit_tree() { git commit-tree "$(git write-tree)" -m fixture "$@"; }
put 100644 "$old" "$score"
base=$(commit_tree)
check() {
  local expected=$1 actual
  actual=$(python3 -I "$classifier" "$2" "$3" "$4")
  if [[ "$actual" != "scope=$expected" ]]; then
    echo "$5: expected $expected, got $actual" >&2
    exit 1
  fi
  echo "ok - $5"
}
pr() { check "$1" pull_request "$base" "$(commit_tree -p "$base")" "$2"; }
pr full empty
put 100644 "$new" "$score"
head=$(commit_tree -p "$base")
pr scorecard content
for event in schedule workflow_dispatch ''; do
  check full "$event" "$base" "$head" "non-PR ($event)"
done
check full pull_request '' "$head" missing-base
check full pull_request "$base" '' missing-head
check full pull_request "$base" HEAD symbolic-head
for extra in docs/a.md App/a.swift .github/workflows/codeql.yml $'odd\nname'; do
  git read-tree "$head"
  put 100644 "$old" "$extra"
  pr full "mixed $extra"
done
git read-tree "$head"
put 160000 "$base" vendor
pr full mixed-gitlink
git read-tree "$base"
put 100644 "$new" docs/nested/a.md
put 100644 "$new" $'docs/a\nb.md'
pr docs nested-and-newline-docs
advanced=$(commit_tree -p "$base")
check scorecard pull_request "$advanced" "$head" advanced-base
git read-tree "$base"
put 100755 "$old" "$score"
pr full mode-only
put 100755 "$new" "$score"
pr full changed-mode
executable=$(commit_tree -p "$base")
put 100755 "$old" "$score"
check scorecard pull_request "$executable" "$(commit_tree -p "$executable")" unchanged-executable
put 120000 "$old" "$score"
pr full type-change
link=$(commit_tree -p "$base")
put 120000 "$new" "$score"
check full pull_request "$link" "$(commit_tree -p "$link")" modified-symlink
git read-tree --empty
pr full deletion
empty=$(commit_tree -p "$base")
git read-tree "$head"
check full pull_request "$empty" "$(commit_tree -p "$empty")" addition
git read-tree --empty
put 100644 "$old" .github/workflows/Scorecard.yml
pr full case-rename
other=$(commit_tree -p "$base")
put 100644 "$new" .github/workflows/Scorecard.yml
check full pull_request "$other" "$(commit_tree -p "$other")" wrong-case

# Refuse incomplete history even when both endpoints are present.
echo "$base" > .git/shallow
check full pull_request "$base" "$head" shallow
rm .git/shallow

# A partial diff followed by a Git failure must never publish an exemption.
export REAL_GIT
REAL_GIT=$(command -v git)
cat > git <<'SH'
#!/bin/sh
"$REAL_GIT" "$@" || exit 1
if [ "$1" = diff ]; then exit 1; fi
SH
chmod +x git
if output=$(PATH="$tmp:$PATH" python3 -I "$classifier" pull_request "$base" "$head" 2>error) ||
   [[ -n "$output" ]] || ! grep -q CalledProcessError error; then
  echo "expected a failed diff with no output" >&2
  exit 1
fi
echo "ok - failed diff"
