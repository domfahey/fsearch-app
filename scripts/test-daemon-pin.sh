#!/usr/bin/env bash
# Exercise the real Make prerequisite in a disposable checkout. A nonexistent
# local repo makes any rebuild fail before it can use the network or Rust.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
cd "$T"
mkdir -p scripts Vendor
cp "$ROOT/Makefile" .
cp "$ROOT/scripts/build-daemon.sh" scripts/
unset FSEARCH_REV FSEARCH_HOST_ONLY MAKEFLAGS
export FSEARCH_REPO="$T/unavailable" GIT_ALLOW_PROTOCOL=file
pin=$(grep -m1 '^REV=' scripts/build-daemon.sh | grep -o '[0-9a-f]\{40\}')
other=1111111111111111111111111111111111111111

expect_rebuild() {
  if make -s "${2:-Vendor/fsearch}" >out 2>&1 || ! grep -Fq "$FSEARCH_REPO" out; then
    echo "FAIL: $1 should attempt a rebuild and propagate its failure" >&2
    cat out >&2
    exit 1
  fi
  echo "ok   $1"
}

printf '#!/bin/sh\nexit 0\n' > helper
chmod +x helper
cp helper Vendor/fsearch
expect_rebuild "make build with a missing marker" build
printf '%s\n' "$other" > Vendor/fsearch.rev
expect_rebuild "make test with a stale revision" test
cmp helper Vendor/fsearch
test "$(cat Vendor/fsearch.rev)" = "$other"
echo "ok   failed fetch preserves the old helper and marker"
if bash scripts/build-daemon.sh --check >out 2>&1 || ! grep -q 'make daemon' out || grep -Fq "$FSEARCH_REPO" out; then
  echo "FAIL: the Xcode check should reject a stale helper without fetching" >&2
  exit 1
fi
echo "ok   read-only check rejects stale revision"
printf '%.7s\n' "$pin" > Vendor/fsearch.rev
expect_rebuild "abbreviated revision"
if FSEARCH_REV=${pin:0:7} bash scripts/build-daemon.sh --check >out 2>&1; then
  echo "FAIL: an abbreviated override should not validate an abbreviated marker" >&2
  exit 1
fi
echo "ok   override requires a full revision"
printf '%s\n' "$pin" > Vendor/fsearch.rev
make -s Vendor/fsearch
bash scripts/build-daemon.sh --check
echo "ok   exact pin reuses the helper"
expect_rebuild "explicit make daemon" daemon
FSEARCH_REV=$other expect_rebuild "different override"
printf '%s\n' "$other" > Vendor/fsearch.rev
FSEARCH_REV=$other make -s Vendor/fsearch
echo "ok   matching override reuses the helper"
printf '%s\n' "$pin" > Vendor/fsearch.rev
chmod -x Vendor/fsearch
expect_rebuild "non-executable helper"
chmod +x Vendor/fsearch
: > Vendor/fsearch
expect_rebuild "empty helper"
rm Vendor/fsearch
expect_rebuild "missing helper"
printf '%s\n' "$other" > Vendor/fsearch.rev
ln -s ../helper Vendor/fsearch
if make -s Vendor/fsearch >out 2>&1 || ! grep -q 'symlink' out || [ ! -L Vendor/fsearch ]; then
  echo "FAIL: a stale symlink should be left alone" >&2
  exit 1
fi
echo "ok   stale symlink is preserved"
