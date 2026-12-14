#!/bin/bash
# Keep one validated helper for every fixture in this Swift test run, even if
# a concurrent build publishes a different revision to Vendor/fsearch.
set -euo pipefail
unset CDPATH
cd -P "$(dirname "$0")/.."
if [ -L "$PWD/build" ]; then
  echo "test-kit: refusing symlink at build/ (use a real build directory)" >&2
  exit 1
fi
mkdir -p build
run=$(mktemp -d "$PWD/build/kit-daemon.XXXXXX")
trap 'rm -rf "$run"' EXIT
/bin/bash scripts/build-daemon.sh --snapshot "$run/fsearch" >/dev/null
cd Packages/FSearchKit
FSEARCH_KIT_DAEMON="$run/fsearch" swift test "$@"
