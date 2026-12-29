#!/usr/bin/env bash
# Run the checked-in filter step against synthetic two-parent PR merge checkouts.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export RUNNER_TEMP="$PWD" GITHUB_OUTPUT="$PWD/output"
ruby -ryaml -e '
  jobs = YAML.safe_load(File.read(ARGV.fetch(0))).fetch("jobs")
  # Revisit the exemption before adding build scripts or consuming CI outputs.
  swift = jobs.fetch("analyze_swift")
  actions = swift.fetch("steps").map { |s| s.fetch("uses").split("@").first }
  unless swift.fetch("needs") == "changes" &&
         actions == %w[actions/checkout github/codeql-action/init github/codeql-action/analyze] &&
         swift["steps"][1].fetch("with").fetch("build-mode") == "autobuild"
    abort "Reassess the CI-only exemption for the new Swift CodeQL build"
  end
  steps = jobs.fetch("changes").fetch("steps")
  puts steps.find { |s| s["id"] == "filter" }.fetch("run")
' "$root/.github/workflows/codeql.yml" > filter.sh
git init -q repo
cd repo
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
script=scripts/codeql-changes.py
score=.github/workflows/scorecard.yml
trusted=$(git hash-object -w "$root/$script")
# A PR-supplied replacement would both forge an exemption and leave a marker.
replacement=$(git hash-object -w --stdin <<'PY'
import os
open(os.path.join(os.environ["RUNNER_TEMP"], "ran-head"), "w").close()
print("scope=scorecard")
PY
)
old=$(echo old | git hash-object -w --stdin)
new=$(echo new | git hash-object -w --stdin)
put() { git update-index --add --cacheinfo "100644,$1,$2"; }
commit_tree() { git commit-tree "$(git write-tree)" -m fixture "$@"; }
merge() {
  head=$(commit_tree -p "$base")
  local tip
  tip=$(commit_tree -p "$base" -p "$head")
  git read-tree --reset -u "$tip"
  git update-ref --no-deref HEAD "$tip"
}
check() {
  : > "$GITHUB_OUTPUT"
  EVENT=pull_request BASE=$2 HEAD=$3 bash -e -o pipefail ../filter.sh
  if [[ -e ../ran-head || "$(cat "$GITHUB_OUTPUT")" != "scope=$1" ]]; then
    echo "unexpected classifier execution or output for $4" >&2
    exit 1
  fi
  echo "ok - $4"
}

put "$old" "$score"
bootstrap=$(commit_tree)
put "$trusted" "$script"
base=$(commit_tree -p "$bootstrap")
trusted_base=$base
put "$new" "$score"
put "$replacement" "$script"
merge
check full "$base" "$head" mixed-classifier-replacement
base=$bootstrap
merge
check full "$base" "$head" missing-base-classifier

# A symlink blob can itself contain valid Python. Never execute it.
git read-tree "$bootstrap"
git update-index --add --cacheinfo "120000,$replacement,$script"
base=$(commit_tree -p "$bootstrap")
put "$new" "$score"
merge
check full "$base" "$head" symlinked-base-classifier
for snippet in 'print("scope=docs"); raise SystemExit(1)' 'print("scope=docs\nscope=scorecard")'; do
  git read-tree "$bootstrap"
  put "$(printf '%s\n' "$snippet" | git hash-object -w --stdin)" "$script"
  base=$(commit_tree -p "$bootstrap")
  put "$new" "$score"
  merge
  check full "$base" "$head" "invalid classifier result ($snippet)"
done

base=$trusted_base
git read-tree "$base"
alternate_base=$(git commit-tree "$(git write-tree)" -p "$base" -m alternate)
put "$new" "$score"
merge
check scorecard "$base" "$head" scorecard-only
check full '' "$head" missing-base
check full "$base" HEAD symbolic-head
check full "$base" "$bootstrap" mismatched-head
check full "$alternate_base" "$head" mismatched-base
check full "$base" 0000000000000000000000000000000000000000 nonexistent-head

git read-tree "$base"
put "$new" docs/guide.md
merge
check docs "$base" "$head" docs-only
git read-tree "$base"
git update-index --force-remove "$score"
put "$old" .github/workflows/renamed.yml
merge
check full "$base" "$head" renamed-scorecard

# The candidate classifier only becomes authoritative once present on the base.
ci=.github/workflows/ci.yml
coverage=scripts/coverage.sh
git read-tree "$trusted_base"
put "$old" "$ci"
git update-index --add --cacheinfo "100755,$old,$coverage"
base=$(commit_tree -p "$trusted_base")
put "$new" "$ci"
git update-index --add --cacheinfo "100755,$new,$coverage"
merge
check ci "$base" "$head" both-ci-files
put "$replacement" "$script"
merge
check full "$base" "$head" ci-with-forged-classifier
git read-tree "$base"
git update-index --force-remove "$ci"
put "$old" .github/workflows/renamed-ci.yml
merge
check full "$base" "$head" renamed-ci
