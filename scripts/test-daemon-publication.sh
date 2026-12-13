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
