#!/bin/bash
# Exercise overlapping daemon builds in a disposable checkout with fake tools.
set -euo pipefail
unset CDPATH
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
cp "$bin" "$TEST_DIR/first-helper"
grep -q 'could not lock Vendor' "$TEST_DIR/second.log" || fail "competing publisher did not encounter the lock"
FSEARCH_REV=$SECOND_REV /bin/bash "$build" > "$TEST_DIR/retry.log" 2>&1 || fail "retry failed"
verify_pair "$SECOND_REV"
echo "ok   overlapping builds keep the daemon and revision marker paired"

# A checkout predating the lock can replace just the binary, then stop before
# updating the marker. Both binaries are valid executables for this host.
cp "$TEST_DIR/first-helper" "$bin"
if FSEARCH_REV=$SECOND_REV /bin/bash "$build" --check > "$TEST_DIR/mixed.log" 2>&1 ||
  FSEARCH_REV=$SECOND_REV /bin/bash "$build" --snapshot "$TEST_DIR/mixed-copy" >> "$TEST_DIR/mixed.log" 2>&1 ||
  [ -e "$TEST_DIR/mixed-copy" ]; then
  fail "accepted another revision's binary with the requested marker"
fi
FSEARCH_REV=$SECOND_REV /bin/bash "$build" --if-needed > "$TEST_DIR/rebuild.log" 2>&1 || fail "repair failed"
verify_pair "$SECOND_REV"
echo "ok   a binary replaced by an interrupted older build is rejected and rebuilt"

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

# A symlinked build/ makes the requested integration fixture receive an alias
# path that RealDaemon rejects. Ensure the wrapper fails before Swift can report
# a green run that skipped the explicitly selected suite.
mkdir -p "$TEST_DIR/build-target"
rmdir "$TEST_DIR/build"
ln -s build-target "$TEST_DIR/build"
swift() { : > "$TEST_DIR/swift-was-called"; return 0; }
export -f swift
if (cd "$TEST_DIR" && FSEARCH_REV=$FIRST_REV /bin/bash scripts/test-kit.sh --filter IntegrationTests) > "$TEST_DIR/symlink-build.log" 2>&1; then
  fail "Kit must reject a symlinked build directory before Swift can skip IntegrationTests"
fi
[ ! -e "$TEST_DIR/swift-was-called" ] || fail "Kit invoked Swift with a symlinked build directory"
grep -q 'refusing symlink.*build' "$TEST_DIR/symlink-build.log" ||
  fail "Kit did not explain the symlinked build directory refusal"
rm "$TEST_DIR/build"
echo "ok   Kit rejects symlinked build before a requested suite can be skipped"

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
cmp expected "$selected" && [ "$revision" = "${EXPECTED_REV:-$FIRST_REV}" ] || exit 1
printf '%s\n' "$selected" >> "$TEST_DIR/bench-selected"
SH
swift() {
  case "${4:-}" in
    --product) FSEARCH_REV=$SECOND_REV /bin/bash "$TEST_DIR/scripts/build-daemon.sh" --if-needed ;;
    --show-bin-path) echo "$TEST_DIR" ;;
  esac
}
xcodebuild() { echo stub; }
export -f swift xcodebuild
ln -s Vendor/fsearch cache-alias
for override in "" "$bin" cache-alias cache-hardlink; do
  FSEARCH_REV=$FIRST_REV /bin/bash "$build" --if-needed > bench-setup.log 2>&1 || fail "bench setup failed"
  if [ "$override" = cache-hardlink ]; then ln "$bin" cache-hardlink; fi
  cp "$bin" expected
  BENCH_MACHINE=stub FSEARCH_DAEMON=$override FSEARCH_REV=$FIRST_REV /bin/bash "$TEST_DIR/scripts/bench.sh" > bench.log 2>&1 ||
    fail "Bench lost the requested daemon or revision during the Swift build (override: $override)"
  verify_pair "$SECOND_REV"
done
echo "ok   Bench keeps its validated daemon and revision while Swift builds"

expect_inconsistent_override() (
  swift() { echo "unexpected Swift build" >&2; return 1; }
  export -f swift
  if BENCH_MACHINE=stub FSEARCH_DAEMON=$1 /bin/bash scripts/bench.sh > bench.log 2>&1 ||
    ! grep -q 'could not copy FSEARCH_DAEMON and its revision consistently' bench.log ||
    grep -q 'unexpected Swift build' bench.log; then
    fail "Bench should reject $2 before compiling"
  fi
  echo "ok   Bench rejects $2"
)

# Aliases to this checkout's own helper take the pinned snapshot path.
cp() {
  command cp "$@" || return 1
  ln -sfn expected "$TEST_DIR/cache-alias"
}
export -f cp
FSEARCH_REV=$SECOND_REV expect_inconsistent_override cache-alias "a local cache alias retargeted during the snapshot"
[ cache-alias -ef expected ] || fail "the local cache alias did not switch targets"
unset -f cp

# A hard link can diverge from the cache without changing its resolved path.
ln "$bin" detached-link
cp() {
  command cp "$@" || return 1
  ln -f "$TEST_DIR/expected" "$TEST_DIR/detached-link"
}
export -f cp
FSEARCH_REV=$SECOND_REV expect_inconsistent_override detached-link "a hard link detached from the local cache during the snapshot"
[ detached-link -ef expected ] || fail "the hard link did not detach from the cache"
unset -f cp

# A missing override must fail before Swift builds. Otherwise the path could
# appear during compilation and be measured with the old marker.
mv "$bin" replacement
if BENCH_MACHINE=stub FSEARCH_DAEMON="$bin" FSEARCH_REV=$SECOND_REV /bin/bash scripts/bench.sh > bench.log 2>&1 ||
  [ -e "$bin" ]; then
  fail "Bench accepted an absent helper or started Swift before checking it"
fi
echo "ok   Bench rejects a missing requested helper before compiling"

# An explicit override in a different checkout can also be republished during
# the Swift build. Exercise both the original path and a chain of symlinks.
other_vendor="$TEST_DIR/other checkout/Vendor"
mkdir -p "$other_vendor"
ln -s "other checkout/Vendor/fsearch" alias-helper
ln -s alias-helper "second link"
cat > compare <<'SH'
set -eu
while [ "$#" -gt 0 ]; do
  if [ "$1" = --regressed-out ] && [ "${2##*/}" = regressed.txt ]; then
    echo daemon.search > "$2"
    exit 1
  fi
  shift
done
SH
swift() {
  case "${4:-}" in
    --product)
      cp "$TEST_DIR/replacement" "$override_target.next" || return 1
      mv "$override_target.next" "$override_target" || return 1
      if [ -f "${override_target%/*}/fsearch.rev" ]; then
        echo "$SECOND_REV" > "${override_target%/*}/fsearch.rev"
      fi
      ;;
    --show-bin-path) echo "$TEST_DIR" ;;
  esac
}
export -f swift
mkdir -p "$TEST_DIR/custom tools"
pin=$(sed -nE 's/^REV=\$\{FSEARCH_REV:-([0-9a-f]+)\}.*/\1/p' "$build")
export override_target
for override in "$other_vendor/fsearch" "second link" "$TEST_DIR/custom tools/custom-fsearch"; do
  override_target="$other_vendor/fsearch"
  expected_rev=$FIRST_REV
  if [ "$override" = "$TEST_DIR/custom tools/custom-fsearch" ]; then
    override_target=$override
    expected_rev="pin:$pin"
  else
    echo "$FIRST_REV" > "$other_vendor/fsearch.rev"
    if [ "$override" = "second link" ]; then
      digest=$(shasum -a 256 < expected | awk '{print $1}')
      printf '%s %s\n' "$FIRST_REV" "$digest" > "$other_vendor/fsearch.sha256"
    fi
  fi
  cp expected "$override_target"
  : > bench-selected
  CDPATH=. BENCH_MACHINE=stub FSEARCH_DAEMON=$override EXPECTED_REV=$expected_rev \
    /bin/bash scripts/bench.sh > bench.log 2>&1 ||
    fail "Bench lost the custom daemon or revision during the Swift build (override: $override)"
  selected=$(head -1 bench-selected)
  [ -n "$selected" ] && [ "$selected" != "$override_target" ] && [ ! -e "$selected" ] &&
    [ "$(cat bench-selected)" = "$(printf '%s\n%s' "$selected" "$selected")" ] ||
    fail "Bench should reuse and remove its private daemon copy"
done
echo "ok   Bench keeps each custom daemon and revision while Swift builds and during retries"

# The second checkout now has the newer executable. Simulate an interrupted
# older publisher leaving both the original revision and checksum behind.
echo "$FIRST_REV" > "$other_vendor/fsearch.rev"
expect_inconsistent_override "second link" "a stale checksum in another checkout"

# A non-cooperating publisher can replace a custom executable during the copy.
# Verify the benchmark rejects that observation before Swift can build.
cp() {
  command cp "$@" || return 1
  if [ "$1" = "$override_target" ]; then
    mv "$TEST_DIR/replacement" "$override_target"
  fi
}
export -f cp
expect_inconsistent_override "$override_target" "a custom daemon replaced during the copy"
unset -f cp

# A stable symlink reads its revision marker from beside the supplied alias.
swift() {
  if [ "${4:-}" = --show-bin-path ]; then echo "$TEST_DIR"; fi
}
export -f swift
mkdir -p "$TEST_DIR/alias-input" "$TEST_DIR/alias-targets"
cp expected "$TEST_DIR/alias-targets/old"
ln "$TEST_DIR/alias-targets/old" "$TEST_DIR/alias-targets/new"
chmod +x "$TEST_DIR/alias-targets/old"
ln -s "$TEST_DIR/alias-targets/old" "$TEST_DIR/alias-input/daemon"
echo "$FIRST_REV" > "$TEST_DIR/alias-input/fsearch.rev"
BENCH_MACHINE=stub FSEARCH_DAEMON="$TEST_DIR/alias-input/daemon" EXPECTED_REV=$FIRST_REV \
  /bin/bash scripts/bench.sh > bench.log 2>&1 || fail "Bench rejected a stable symlink with a fallback revision marker"
echo "ok   Bench accepts a stable symlink with a fallback revision marker"

# Retarget a symlink inside cp to a different path hardlinked to the same bytes.
# The unchanged marker and inode make realpath identity the distinguishing check.
alias_path="$TEST_DIR/alias-input/daemon"
cp() {
  command cp "$@" || return 1
  if [ "$1" = "$TEST_DIR/alias-targets/old" ]; then
    rm "$alias_path"
    ln -s "$TEST_DIR/alias-targets/new" "$alias_path"
  fi
}
export alias_path
export -f cp
expect_inconsistent_override "$alias_path" "an alias retargeted during the copy"
[ -L "$alias_path" ] && [ "$(/bin/realpath "$alias_path")" = "$TEST_DIR/alias-targets/new" ] ||
  fail "alias retarget fixture did not switch to the replacement helper"
unset -f cp

: > compare
cat > run <<'SH'
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in --daemon-rev) revision=$2 ;; --skip-daemon) skipped=1 ;; esac
  shift
done
[ "$revision" = skipped ] && [ "$skipped" = 1 ]
SH
BENCH_MACHINE=stub FSEARCH_DAEMON="$TEST_DIR/absent" /bin/bash scripts/bench.sh --skip-daemon > bench.log 2>&1 ||
  fail "Bench checked the daemon override despite --skip-daemon"
echo "ok   Bench bypasses daemon selection with --skip-daemon"

# Match FSearchBench's last-filter-wins selection and omitted empty components.
cat > run <<'SH'
set -eu
filter=
while [ "$#" -gt 0 ]; do
  case "$1" in --daemon) daemon=$2 ;; --daemon-rev) revision=$2 ;; --filter) filter=$2 ;; esac
  shift
done
[ "$revision" = skipped ] && [ -z "$daemon" ] && [ "$filter" = "$EXPECTED_FILTER" ]
SH
expect_bench_without_daemon() {
  local override=$1 expected_filter=$2
  shift 2
  BENCH_MACHINE=stub FSEARCH_DAEMON=$override EXPECTED_FILTER=$expected_filter \
    /bin/bash scripts/bench.sh "$@" > bench.log 2>&1 ||
    fail "Bench should skip daemon selection with $*"
}
expect_bench_without_daemon "" decode --filter decode
expect_bench_without_daemon "$TEST_DIR/absent" ',,decode,,window,,' --filter ',,decode,,window,,'
expect_bench_without_daemon "$TEST_DIR/absent" '*' --filter '*'
expect_bench_without_daemon "$TEST_DIR/absent" decode --filter daemon.search --filter decode
expect_bench_without_daemon "$TEST_DIR/absent" daemon.search --filter daemon.search --skip-daemon
echo "ok   Bench bypasses daemon selection for in-process filters and explicit skips"

expect_bench_with_daemon() {
  if BENCH_MACHINE=stub FSEARCH_DAEMON="$TEST_DIR/absent" /bin/bash scripts/bench.sh "$@" > bench.log 2>&1 ||
    ! grep -q 'FSEARCH_DAEMON is missing or not executable' bench.log; then
    fail "Bench should require a valid daemon with ${*:-no filter}"
  fi
}
expect_bench_with_daemon
expect_bench_with_daemon --filter ''
expect_bench_with_daemon --filter ',,,'
expect_bench_with_daemon --filter d
expect_bench_with_daemon --filter i
expect_bench_with_daemon --filter daemon.search
expect_bench_with_daemon --filter index.build
expect_bench_with_daemon --filter ',decode,,ind,'
expect_bench_with_daemon --filter $'decode\n,daemon.search'
expect_bench_with_daemon --filter decode --filter daemon.search
echo "ok   Bench requires a valid daemon for default, empty, daemon, index, and mixed filters"

for flag in --filter --samples; do
  rc=0
  FSEARCH_DAEMON="$TEST_DIR/absent" /bin/bash scripts/bench.sh "$flag" --skip-daemon > bench.log 2>&1 || rc=$?
  [ "$rc" = 64 ] && grep -Fq -- "$flag needs a value" bench.log ||
    fail "Bench should reject a missing $flag value before daemon selection"
done
echo "ok   Bench doesn't consume a flag as a filter or sample count"
