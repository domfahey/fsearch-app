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

# Only content edits of these existing CI files may share the exemption.
ci=.github/workflows/ci.yml
coverage=scripts/coverage.sh
git read-tree "$base"
put 100644 "$old" "$ci"
put 100755 "$old" "$coverage"
ci_base=$(commit_tree -p "$base")
check full pull_request "$base" "$ci_base" added-ci-files
ci_pr() { check "$1" pull_request "$ci_base" "$(commit_tree -p "$ci_base")" "$2"; }
put 100644 "$new" "$ci"
ci_pr ci ci-only
git read-tree "$ci_base"
put 100755 "$new" "$coverage"
ci_pr ci coverage-only
put 100644 "$new" "$ci"
ci_pr ci both-ci-files
both=$(commit_tree -p "$ci_base")
for event in schedule workflow_dispatch; do
  check full "$event" "$ci_base" "$both" "ci-files-$event"
done
for extra in "$score" docs/guide.md .github/workflows/codeql.yml scripts/codeql-changes.py \
             scripts/test-kit.sh Makefile project.yml Packages/FSearchKit/Package.swift \
             App/Generated.swift scripts/coverage.sh.bak $'scripts/coverage.sh\n'; do
  git read-tree "$both"
  put 100644 "$new" "$extra"
  ci_pr full "mixed-ci $extra"
done
git read-tree "$both"
put 160000 "$base" Vendor/helper
ci_pr full mixed-ci-gitlink
git read-tree "$both"
put 100644 "$new" "$coverage"
ci_pr full mixed-ci-mode-change
put 120000 "$new" "$coverage"
ci_pr full mixed-ci-symlink
link_base=$(commit_tree -p "$ci_base")
put 120000 "$old" "$coverage"
check full pull_request "$link_base" "$(commit_tree -p "$link_base")" modified-coverage-link
git read-tree "$ci_base"
git update-index --force-remove "$coverage"
ci_pr full deleted-coverage
put 100755 "$old" scripts/renamed.sh
ci_pr full renamed-coverage
renamed=$(commit_tree -p "$ci_base")
git read-tree "$ci_base"
check full pull_request "$renamed" "$(commit_tree -p "$renamed")" renamed-into-coverage

# Neither side of a criss-cross history is an authoritative merge base.
git read-tree "$head"
left=$(commit_tree -p "$head" -p "$advanced")
git read-tree "$advanced"
right=$(commit_tree -p "$advanced" -p "$head")
check full pull_request "$left" "$right" multiple-merge-bases
check full pull_request "$base" "$(commit_tree)" unrelated-histories
missing=1111111111111111111111111111111111111111
check full pull_request "$base" "$missing" missing-head-object 2>missing-head.log
check full pull_request "$missing" "$head" missing-base-object 2>missing-base.log

# Refuse incomplete history even when both endpoints are present.
echo "$base" > .git/shallow
check full pull_request "$base" "$head" shallow
rm .git/shallow

# A partial diff followed by a Git failure must never publish an exemption.
export REAL_GIT
REAL_GIT=$(command -v git)
cat > git <<'SH'
#!/bin/sh
if [ "$1" = diff ] && [ -f raw ]; then
  cat raw
  exit 0
fi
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

# Even a successful diff process must return complete, consistent raw records.
export PATH="$tmp:$PATH"
valid=":100644 100644 $old $new M"
zero=0000000000000000000000000000000000000000
printf '%s\0%s\0' "$valid" "$score" > raw
check scorecard pull_request "$base" "$head" valid-raw-control
printf '%s\0%s\0' ":100644 000000 $old $zero D" docs/a.md "$valid" docs/b.md > raw
check docs pull_request "$base" "$head" valid-docs-deletion
# Keep coverage.sh executable so only the malformed second header rejects the pair.
printf '%s\0%s\0' "$valid" "$ci" ":100755 100755 $old $new M" "$coverage" > raw
check ci pull_request "$ci_base" "$both" valid-second-ci-header
printf '%s\0%s\0' "$valid" "$ci" "X100755 100755 $old $new M" "$coverage" > raw
check full pull_request "$ci_base" "$both" invalid-second-ci-prefix
for header in "X100644 100644 $old $new M" ":100644 100644 bad bad M" \
              ":100644 100644 $old $new R" ":100644 100644 $old $new A" \
              ":100644 100644 $old $old M" ":100644 100644 $old $new T" \
              ":100600 100600 $old $new M" ":100644 100644 $zero $new M" \
              ":000000 100644 $old $new A" "$valid extra" ""; do
  printf '%s\0%s\0' "$header" "$score" > raw
  check full pull_request "$base" "$head" malformed-scorecard-header
  printf '%s\0%s\0' "$valid" docs/a.md "$header" docs/b.md > raw
  check full pull_request "$base" "$head" malformed-second-docs-header
  printf '%s\0%s\0' "$valid" "$ci" "${header//100644/100755}" "$coverage" > raw
  check full pull_request "$ci_base" "$both" malformed-second-ci-header
done
printf '%s\0%s' "$valid" "$score" > raw
check full pull_request "$base" "$head" missing-terminator
printf '%s\0%s\0%s\0' "$valid" docs/a.md "$valid" > raw
check full pull_request "$base" "$head" missing-path
printf '%s\0%s\0' "$valid" "$ci" "$valid" "$ci" > raw
check full pull_request "$ci_base" "$both" duplicate-ci-path
printf '%s\0%s\0' "$valid" "$coverage" > raw
check full pull_request "$ci_base" "$both" unexpected-coverage-mode
printf '%s\0%s\0' "$valid" .github/workflows/CI.yml > raw
check full pull_request "$ci_base" "$both" wrong-ci-case
