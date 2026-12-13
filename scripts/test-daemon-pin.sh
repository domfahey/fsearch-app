#!/bin/bash
# Exercise the real Make rules in a disposable checkout. A nonexistent local
# repo makes any rebuild fail before it can use the network or Rust.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cd "$T"
mkdir -p scripts Vendor bin Packages/FSearchKit
cp "$ROOT/Makefile" .
cp "$ROOT/scripts/build-daemon.sh" "$ROOT/scripts/test-kit.sh" scripts/
unset FSEARCH_REV FSEARCH_HOST_ONLY FSEARCH_DAEMON MAKEFLAGS
export FSEARCH_REPO="$T/unavailable" GIT_ALLOW_PROTOCOL=file
pin=$(grep -m1 '^REV=' scripts/build-daemon.sh | grep -o '[0-9a-f]\{40\}')
other=1111111111111111111111111111111111111111

# Only run the prerequisite. The surrounding recipes must stay inert.
for stub in bin/swift scripts/generate-project.sh scripts/coverage.sh scripts/bench.sh; do
  ln -s /usr/bin/true "$stub"
done
export PATH="$T/bin:$PATH" XCODEBUILD='printf "%s\n"'

fail() {
  echo "FAIL: $*" >&2
  if [ -f out ]; then cat out >&2; fi
  exit 1
}

expect_rebuild() {
  local reason=$1
  shift
  if [ $# -eq 0 ]; then set -- Vendor/fsearch; fi
  if make -s "$@" >out 2>&1 || ! grep -Fq "$FSEARCH_REPO" out; then
    fail "$reason should attempt a rebuild and propagate its failure"
  fi
  echo "ok   $reason"
}

expect_invalid() {
  if /bin/bash scripts/build-daemon.sh --check >out 2>&1 ||
    FSEARCH_HOST_ONLY=1 /bin/bash scripts/build-daemon.sh --embed embedded >>out 2>&1 ||
    [ -e embedded ] || grep -Fq "$FSEARCH_REPO" out; then
    fail "$1 should fail validation without fetching or copying"
  fi
  echo "ok   check and embed reject $1"
}

# Both slices are real Mach-O executables. No fixture is ever launched.
printf 'int main(void) { return 0; }\n' > fixture.c
clang -arch arm64 -arch x86_64 fixture.c -o helper
cp helper Vendor/fsearch
expect_rebuild "make build with a missing marker" build
printf '%s\n' "$other" > Vendor/fsearch.rev
expect_rebuild "make test with a stale revision" test
cmp helper Vendor/fsearch
test "$(cat Vendor/fsearch.rev)" = "$other"
echo "ok   failed fetch preserves the old helper and marker"
expect_invalid "a stale revision"
grep -q 'make daemon' out || fail "a stale revision needs a recovery hint"
if /bin/bash scripts/build-daemon.sh --snapshot snapshot >out 2>&1 || [ -e snapshot ]; then
  fail "a stale pin must not reach a test or benchmark snapshot"
fi
echo "ok   snapshots reject a stale revision"
FSEARCH_DAEMON="$T/helper" make -s bench >out 2>&1 || fail "explicit bench helper should bypass Vendor"
echo "ok   benchmark override does not rebuild the default helper"
printf '%.7s\n' "$pin" > Vendor/fsearch.rev
expect_rebuild "abbreviated revision"
if FSEARCH_REV=${pin:0:7} /bin/bash scripts/build-daemon.sh --check >out 2>&1; then
  fail "an abbreviated override should not validate an abbreviated marker"
fi
echo "ok   override requires a full revision"
printf '%s\n' "$pin" > Vendor/fsearch.rev
make -s Vendor/fsearch
/bin/bash scripts/build-daemon.sh --check
echo "ok   exact pin reuses the helper"
expect_rebuild "explicit make daemon" daemon
FSEARCH_REV=$other expect_rebuild "different override"
printf '%s\n' "$other" > Vendor/fsearch.rev
FSEARCH_REV=$other make -s build type >out
grep -Fxq "FSEARCH_REV=$other" out && grep -Fxq "FSEARCH_REV=$other" build/type.log ||
  fail "build and type must pass the override to the Xcode embed phase"
(
  # Try to take the directory lock from a separate descriptor at the copy.
  cp() {
    local status=0
    /usr/bin/lockf -s -t 0 8 8<Vendor || status=$?
    [ "$status" -eq 75 ] || { echo "FAIL: embed copied without the lock" >&2; exit 1; }
    : > lock-observed
    command cp "$@"
  }
  export -f cp
  FSEARCH_REV=$other /bin/bash scripts/build-daemon.sh --embed embedded
)
test -f lock-observed || fail "did not observe the embed copy"
cmp helper embedded
echo "ok   matching override reaches Xcode and embeds the universal helper"
printf '%s\n' "$pin" > Vendor/fsearch.rev
chmod 0644 embedded
/bin/bash scripts/build-daemon.sh --embed embedded
[ -x embedded ] || fail "embedding over an existing file must restore execute permission"
rm embedded
echo "ok   embedding restores execute permission"
chmod -x Vendor/fsearch
expect_rebuild "non-executable helper"
chmod +x Vendor/fsearch
printf 'unreadable Mach-O\n' > Vendor/fsearch
expect_rebuild "invalid executable with a matching revision"
: > Vendor/fsearch
expect_rebuild "empty helper"
rm Vendor/fsearch
expect_rebuild "missing helper"

cp helper Vendor/fsearch
for path in Vendor/fsearch Vendor/fsearch.rev Vendor; do
  mv "$path" original
  ln -s "$T/original" "$path"
  expect_invalid "symlinked $path with an exact pin"
  if make -s Vendor/fsearch >out 2>&1 || ! grep -q 'symlink' out || [ ! -L "$path" ]; then
    fail "Make must leave symlinked $path alone"
  fi
  rm "$path"
  mv original "$path"
done
printf '%s\n' "$other" > Vendor/fsearch.rev
ln -sf ../helper Vendor/fsearch
if make -s Vendor/fsearch >out 2>&1 || ! grep -q 'symlink' out || [ ! -L Vendor/fsearch ]; then
  fail "a stale symlink should be left alone"
fi
echo "ok   stale symlink is preserved"
rm Vendor/fsearch
printf '%s\n' "$pin" > Vendor/fsearch.rev

lipo -thin "$(uname -m)" helper -output Vendor/fsearch
expect_invalid "a thin helper for a universal build"
expect_rebuild "thin helper with a matching revision"
FSEARCH_HOST_ONLY=1 expect_rebuild "make build with host-only environment" build
expect_rebuild "mixed Kit and app goals with a host-only override" FSEARCH_HOST_ONLY=1 test build
FSEARCH_HOST_ONLY=1 /bin/bash scripts/build-daemon.sh --check
rev=$(/bin/bash scripts/build-daemon.sh --snapshot snapshot)
[ "$rev" = "$pin" ] && [ -x snapshot ] && cmp Vendor/fsearch snapshot ||
  fail "snapshot must return the revision of the native helper it copied"
echo "ok   snapshot pairs a native executable and revision"
FSEARCH_HOST_ONLY=1 make -s test coverage-kit bench
echo "ok   Kit, coverage-kit and bench accept a deliberate host-only build"
if [ "$(uname -m)" = arm64 ]; then foreign=x86_64; else foreign=arm64; fi
lipo -thin "$foreign" helper -output Vendor/fsearch
FSEARCH_HOST_ONLY=1 expect_rebuild "host-only mode rejects a foreign architecture"

# A library can have both architectures and the executable bit set.
clang -arch arm64 -arch x86_64 -dynamiclib fixture.c -o Vendor/fsearch
chmod +x Vendor/fsearch
expect_invalid "an executable-marked dynamic library"
FSEARCH_HOST_ONLY=1 expect_rebuild "host-only mode rejects a library"
lipo -thin "$foreign" Vendor/fsearch -output library
lipo helper -replace "$foreign" library -output Vendor/fsearch
expect_invalid "a helper with a non-executable foreign slice"
FSEARCH_HOST_ONLY=1 /bin/bash scripts/build-daemon.sh --check

cp helper Vendor/fsearch
printf 'preserve me\n' > external
ln -s external embedded
if /bin/bash scripts/build-daemon.sh --embed embedded >out 2>&1 || [ "$(cat external)" != "preserve me" ]; then
  fail "embedding must not overwrite a symlink target"
fi
if /bin/bash scripts/build-daemon.sh --snapshot embedded >out 2>&1 || [ "$(cat external)" != "preserve me" ]; then
  fail "snapshotting must not overwrite a symlink target"
fi
echo "ok   symlinked embed destination is preserved"
