#!/bin/bash
# Exercise overlapping daemon builds in a disposable checkout with fake tools.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TEST_DIR=$(mktemp -d)
TEST_DIR=$(cd "$TEST_DIR" && pwd -P)
FIRST_REV=1111111111111111111111111111111111111111
SECOND_REV=2222222222222222222222222222222222222222
trap 'rm -rf "$TEST_DIR"' EXIT
mkdir -p "$TEST_DIR/scripts" "$TEST_DIR/work"
cp "$ROOT/scripts/build-daemon.sh" "$TEST_DIR/scripts/build-daemon.sh"
build="$TEST_DIR/scripts/build-daemon.sh"
bin="$TEST_DIR/Vendor/fsearch"
export TEST_DIR FIRST_REV SECOND_REV
export TMPDIR="$TEST_DIR/work" PATH=/usr/bin:/bin
export FSEARCH_HOST_ONLY=1 FSEARCH_REPO="$TEST_DIR/unavailable" GIT_ALLOW_PROTOCOL=file
unset BASH_ENV

git() {
  case "${1:-}:${3:-}" in
    init:*) mkdir -p "$3" ;;
    -C:fetch) printf '%s\n' "${!#}" > "$2/revision" ;;
    -C:checkout) ;;
    -C:rev-parse) cat "$2/revision" ;;
    -C:show) echo 1 ;;
    *) echo "Unexpected git call: $*" >&2; return 1 ;;
  esac
}
rustup() { return 0; }
rustc() { printf '%s\n' "$TEST_DIR/sysroot"; }
cargo() {
  local output="target/${!#}/release/fsearch" revision
  revision=$(cat revision)
  mkdir -p "$(dirname "$output")"
  printf 'const char revision[] = "%s";\nint main(void) { return revision[0]; }\n' "$revision" |
    /usr/bin/clang -x c -o "$output" -
}
mv() {
  command mv "$@" || return
  if [ "$FSEARCH_REV" = "$FIRST_REV" ] && [ "${!#}" = "$TEST_DIR/Vendor/fsearch" ]; then
    # Start a competing publisher at the exact point where the first helper
    # has moved into place but its marker hasn't been written. Hold this
    # writer here until the contender publishes or hits the lock timeout.
    FSEARCH_REV=$SECOND_REV /bin/bash "$TEST_DIR/scripts/build-daemon.sh" > "$TEST_DIR/second.log" 2>&1 || return 0
  fi
}
export -f git rustup rustc cargo mv

fail() {
  echo "FAIL: $*" >&2
  for log in "$TEST_DIR"/*.log; do
    if [ -f "$log" ]; then cat "$log" >&2; fi
  done
  exit 1
}

(
  # Bash accepts cd "". Intercept cleanup even in this disposable checkout.
  cd "$TEST_DIR"
  mktemp() { echo "failed mktemp" >&2; return 1; }
  git() { echo "unexpected git $*" >&2; return 1; }
  rm() { echo "unexpected rm $*" >&2; return 1; }
  export -f mktemp git rm
  if FSEARCH_REV=$FIRST_REV /bin/bash "$build" --if-needed > temp.log 2>&1 ||
    ! grep -q 'failed mktemp' temp.log || grep -q 'unexpected' temp.log; then
    fail "failed temp directory creation must stop before git or cleanup"
  fi
)
echo "ok   failed temp directory creation leaves the checkout alone"

verify_pair() {
  local helper marker
  [ -x "$bin" ] && [ -f "$bin.rev" ] || fail "published helper or revision marker missing"
  helper=$(/usr/bin/strings "$bin" | grep -E '^[0-9a-f]{40}$') || fail "missing revision in helper"
  marker=$(cat "$bin.rev")
  FSEARCH_REV=$marker /bin/bash "$build" --check > "$TEST_DIR/check.log" 2>&1 ||
    fail "published marker $marker did not pass --check"
  [ "$helper" = "$marker" ] || fail "--check accepted marker $marker for helper built from $helper"
  [ "$marker" = "$1" ] || fail "expected revision $1, found $marker"
}

FSEARCH_REV=$FIRST_REV /bin/bash "$build" > "$TEST_DIR/first.log" 2>&1 || fail "first build failed"
verify_pair "$FIRST_REV"
grep -q 'could not lock Vendor' "$TEST_DIR/second.log" || fail "competing publisher did not encounter the lock"
FSEARCH_REV=$SECOND_REV /bin/bash "$build" > "$TEST_DIR/retry.log" 2>&1 || fail "retry failed"
verify_pair "$SECOND_REV"
echo "ok   overlapping builds keep the daemon and revision marker paired"

# Publish another pin after Make's check but before a Swift fixture opens the helper.
# Never start the binary. The embedded revision identifies what it would have run.
unset -f mv
unset MAKEFLAGS FSEARCH_KIT_DAEMON
mkdir -p "$TEST_DIR/Packages/FSearchKit"
cp "$ROOT/Makefile" "$TEST_DIR/"
cp "$ROOT/scripts/test-kit.sh" "$TEST_DIR/scripts/"
swift() {
  local selected=${FSEARCH_KIT_DAEMON:-$TEST_DIR/Vendor/fsearch}
  [ "$1" = test ] || return 1
  printf '%s\n' "$selected" > "$TEST_DIR/selected"
  FSEARCH_REV=$FIRST_REV /bin/bash "$TEST_DIR/scripts/build-daemon.sh" --if-needed || return 1
  [ -x "$selected" ] && /usr/bin/strings "$selected" | grep -Fx "$SECOND_REV"
}
export -f swift
FSEARCH_REV=$SECOND_REV make -s -C "$TEST_DIR" test > "$TEST_DIR/kit.log" 2>&1 ||
  fail "Kit lost the requested daemon when another build published"
verify_pair "$FIRST_REV"
[ -f "$TEST_DIR/selected" ] && [ ! -e "$(cat "$TEST_DIR/selected")" ] ||
  fail "Kit should remove its private copy after the test run"
echo "ok   Kit keeps its validated daemon while another revision publishes"

# Swap the cache during compilation. Bash reads "run" and "compare" as scripts,
# so the fixture checks the benchmark arguments without launching a helper.
cd "$TEST_DIR"
cp "$ROOT/scripts/bench.sh" scripts/
ln -s /bin/bash FSearchBench
: > compare
cat > run <<'SH'
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in --daemon) selected=$2 ;; --daemon-rev) revision=$2 ;; esac
  shift
done
cmp expected "$selected" && [ "$revision" = "$FIRST_REV" ]
SH
swift() {
  case "${4:-}" in
    --product) FSEARCH_REV=$SECOND_REV /bin/bash "$TEST_DIR/scripts/build-daemon.sh" --if-needed ;;
    --show-bin-path) echo "$TEST_DIR" ;;
  esac
}
xcodebuild() { echo stub; }
export -f swift xcodebuild
for override in "" "$bin"; do
  FSEARCH_REV=$FIRST_REV /bin/bash "$build" --if-needed > bench-setup.log 2>&1 || fail "bench setup failed"
  cp "$bin" expected
  BENCH_MACHINE=stub FSEARCH_DAEMON=$override FSEARCH_REV=$FIRST_REV /bin/bash "$TEST_DIR/scripts/bench.sh" > bench.log 2>&1 ||
    fail "Bench lost the requested daemon or revision during the Swift build (override: $override)"
  verify_pair "$SECOND_REV"
done
echo "ok   Bench keeps its validated daemon and revision while Swift builds"

# A missing override must fail before Swift builds. Otherwise the path could
# appear during compilation and be measured with the old marker.
mv "$bin" saved-helper
if BENCH_MACHINE=stub FSEARCH_DAEMON="$bin" FSEARCH_REV=$SECOND_REV /bin/bash scripts/bench.sh > bench.log 2>&1 ||
  [ -e "$bin" ]; then
  fail "Bench accepted an absent helper or started Swift before checking it"
fi
echo "ok   Bench rejects a missing requested helper before compiling"
