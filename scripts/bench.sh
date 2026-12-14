#!/usr/bin/env bash
# Performance benchmarks with a regression check against bench/baseline.json.
#
#   scripts/bench.sh                 build (release), run, compare to this machine's baseline
#   scripts/bench.sh --record        run and rewrite this machine's baseline entry
#   scripts/bench.sh --record --provisional   same, marked provisional (noisy machine)
#   scripts/bench.sh --report-only   run and compare, never fail
#   scripts/bench.sh --self-test     simulate a 2x slowdown; the check must fail (exit 1)
#   scripts/bench.sh --skip-daemon   in-process metrics only
#   scripts/bench.sh --filter a,b    metric prefixes (e.g. decode needs no daemon)
#
# A metric fails (exit 1) only if its median regresses beyond its tolerance on
# the run and again on a re-run of just the regressed metrics. If a CPU canary
# shows the machine itself is slower, it waits and retries, then exits 75
# (inconclusive) rather than 1. Baselines are
# keyed by machine (hw.model + chip, or $BENCH_MACHINE); with no entry for this
# machine the run is reported without failing. See bench/README.md.
#
# A daemon that is too slow to answer (a timed-out sample is retried once, the
# index wait is bounded) gives an "inconclusive (daemon slow)" result: the
# metrics measured so far are kept, the rest are skipped, and the run exits 75
# (0 with --report-only).
#
# Safety: the daemon only ever runs with a temp HOME/FSEARCH_ROOT under a fresh
# /tmp/fsb.* directory, which this script removes on exit (and kills the daemon
# if it is still running).
#
# Prerequisites: Xcode's Swift toolchain. Daemon and index metrics also need
# the pinned Vendor/fsearch or a custom $FSEARCH_DAEMON. It never touches
# the real index, ~/Library/Application Support/FSearch or the user's LaunchAgents.
#
# Exit codes: 0 pass (or report-only, or no baseline for this machine); 1 a
# metric regressed twice; 64 bad usage; 75 inconclusive (busy machine or slow
# daemon); anything else is passed through from the benchmark binary.
#
# (--help prints only lines 2-22 of this header, so keep new text below them.)
# -e and pipefail stop at the first failing step; the places that expect a
# non-zero status (compare, the benchmark run) capture it with `|| rc=$?`.
set -euo pipefail
unset CDPATH

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
PKG="$ROOT/Packages/FSearchKit"
BASELINE="$ROOT/bench/baseline.json"
RESULTS="$ROOT/bench/results"

# Flags for this script; everything in PASS is forwarded to the benchmark binary.
RECORD=0 PROVISIONAL=0 REPORT_ONLY=0 SELF_TEST=0 PARTIAL=0 SKIP_DAEMON=0
PASS=()
filter=
while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD=1 ;;
    --provisional) PROVISIONAL=1 ;;
    --report-only) REPORT_ONLY=1; PASS+=(--report-only) ;;
    --self-test) SELF_TEST=1 ;;
    --skip-daemon) PARTIAL=1; SKIP_DAEMON=1; PASS+=(--skip-daemon) ;;
    --filter|--samples)
      if [ $# -lt 2 ] || [[ "$2" = --* ]]; then
        echo "bench.sh: $1 needs a value" >&2
        exit 64
      fi
      # FSearchBench uses the last --filter value.
      if [ "$1" = --filter ]; then PARTIAL=1; filter=$2; fi
      PASS+=("$1" "$2"); shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "bench.sh: unknown option $1" >&2; exit 64 ;;
  esac
  shift
done

# Match FSearchBench's daemon selection. Empty comma-separated fields are ignored.
if [[ "$SKIP_DAEMON" = 0 && -n "${filter//,/}" ]]; then
  SKIP_DAEMON=1
  filters=$filter,
  while [[ -n "$filters" ]]; do
    prefix=${filters%%,*}
    filters=${filters#*,}
    [[ -n "$prefix" ]] || continue
    if [[ daemon. == "$prefix"* || index. == "$prefix"* || "$prefix" == daemon* || "$prefix" == index* ]]; then
      SKIP_DAEMON=0
      break
    fi
  done
fi

# Short path (Unix socket paths max out at 104 bytes), with /tmp resolved to
# /private/tmp: the daemon content-indexes only under HOME, compared by real path.
TMPW=$(mktemp -d /tmp/fsb.XXXXXX) || { echo "bench: cannot create a temp dir" >&2; exit 1; }
WORK=$(cd "$TMPW" && pwd -P) || exit 1
case "$WORK" in /private/tmp/fsb.*) ;; *) echo "bench: unexpected work dir: $WORK" >&2; exit 1 ;; esac
# Stops the daemon (TERM, then KILL after ~5 s) and deletes the work dir.
cleanup() {
  local pid
  if [ -f "$WORK/daemon.pid" ]; then
    pid=$(cat "$WORK/daemon.pid")
    if kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
      kill -KILL "$pid" 2>/dev/null || true
    fi
  fi
  # rm -rf only a directory that still looks like ours, never an empty or reassigned $WORK.
  case "$WORK" in /private/tmp/fsb.?*) rm -rf "$WORK" ;; esac
}
trap cleanup EXIT
# Turn Ctrl-C and TERM into a normal exit so the EXIT trap above still runs.
trap 'exit 130' INT TERM

# Prefer the marker at the resolved binary, with the override's directory as fallback.
override_rev() {
  local rev="" marker
  for marker in "$(dirname "$1")/fsearch.rev" "$(dirname "$2")/fsearch.rev"; do
    if [ -f "$marker" ]; then
      rev=$(cat "$marker") || return 1
      [ -z "$rev" ] || break
    fi
  done
  if [ -z "$rev" ]; then
    rev="pin:$(sed -nE 's/^REV=\$\{FSEARCH_REV:-([0-9a-f]+)\}.*/\1/p' "$ROOT/scripts/build-daemon.sh")"
  fi
  printf '%s\n' "$rev"
}

# A different path can carry a different marker even for the same inode.
same_target() {
  local resolved
  resolved=$(/bin/realpath "$2") && [ "$resolved" = "$1" ]
}

copy_override() {
  local source=$1 original=$2 before after rev after_rev
  # Include inode and subsecond timestamps to detect replacement and in-place writes.
  local stat_format='%d:%i:%p:%z:%.9Fm:%.9Fc'
  [ ! -L "$source" ] && [ -f "$source" ] && [ -x "$source" ] || return 1
  # The alias may have moved while we waited for the other checkout's lock.
  same_target "$source" "$original" || return 1
  before=$(/usr/bin/stat -L -f "$stat_format" "$source") || return 1
  rev=$(override_rev "$source" "$original") || return 1
  cp "$source" "$WORK/fsearch" || return 1
  after_rev=$(override_rev "$source" "$original") || return 1
  after=$(/usr/bin/stat -L -f "$stat_format" "$source") || return 1
  [ ! -L "$source" ] && [ "$before" = "$after" ] && [ "$rev" = "$after_rev" ] || return 1
  chmod 500 "$WORK/fsearch" || return 1
  printf '%s\n' "$rev"
}

snapshot_pinned() {
  /bin/bash "$ROOT/scripts/build-daemon.sh" --snapshot "$WORK/fsearch"
}

snapshot_override() {
  local rev digest
  if [ "$1" = "$ROOT/Vendor/fsearch" ]; then
    snapshot_pinned
    return
  elif [ "$1" -ef "$ROOT/Vendor/fsearch" ]; then
    # Publishing a new cache entry can detach a hard link while we wait.
    snapshot_pinned || return 1
    [ -f "$1" ] && [ -x "$1" ] && cmp -s "$1" "$WORK/fsearch"
    return
  fi
  case "$1" in
    */Vendor/fsearch)
      # Share the publisher's directory lock, even in a different checkout.
      {
        /usr/bin/lockf -s -t 5 9 || return 1
        rev=$(copy_override "$@") || return 1
        # Older checkouts have no checksum. When present, it must match
        # both the adjacent revision and the private copy we will run.
        if [ -e "$1.sha256" ] || [ -L "$1.sha256" ]; then
          [ -f "$1.rev" ] && [ ! -L "$1.rev" ] && [ -f "$1.sha256" ] && [ ! -L "$1.sha256" ] || return 1
          [[ "$rev" =~ ^[0-9a-f]{40}$ ]] && printf '%s\n' "$rev" | cmp -s - "$1.rev" || return 1
          digest=$(/usr/bin/shasum -a 256 < "$WORK/fsearch") || return 1
          printf '%s %s\n' "$rev" "${digest%% *}" | cmp -s - "$1.sha256" || return 1
        fi
        printf '%s\n' "$rev"
      } 9<"${1%/*}"
      ;;
    *) copy_override "$@" ;;
  esac
}

if [ "$SKIP_DAEMON" = 1 ]; then
  DAEMON=
  REV=skipped
else
  DAEMON=${FSEARCH_DAEMON:-}
  if [ -z "$DAEMON" ]; then
    REV=$(snapshot_pinned)
  else
    case "$DAEMON" in /*) ;; *) DAEMON="$PWD/$DAEMON" ;; esac
    if [ ! -f "$DAEMON" ] || [ ! -x "$DAEMON" ] || ! SOURCE=$(/bin/realpath "$DAEMON"); then
      echo "bench: FSEARCH_DAEMON is missing or not executable: $DAEMON" >&2
      exit 1
    fi
    if ! REV=$(snapshot_override "$SOURCE" "$DAEMON") || ! same_target "$SOURCE" "$DAEMON"; then
      echo "bench: could not copy FSEARCH_DAEMON and its revision consistently: $DAEMON" >&2
      exit 1
    fi
  fi
  DAEMON="$WORK/fsearch"
fi

echo "==> building FSearchBench (release)"
BUILD_LOG="$WORK/build.log"
if ! (cd "$PKG" && swift build -c release --product FSearchBench > "$BUILD_LOG" 2>&1); then
  cat "$BUILD_LOG" >&2
  echo "bench.sh: build failed" >&2
  exit 1
fi
grep -vE '^\[[0-9]+/[0-9]+\]' "$BUILD_LOG" || true
BIN="$(cd "$PKG" && swift build -c release --show-bin-path)/FSearchBench"
[ -x "$BIN" ] || { echo "bench.sh: build failed" >&2; exit 1; }

MACHINE=${BENCH_MACHINE:-$("$BIN" machine-key)}
XCODE=$(xcodebuild -version 2>/dev/null | paste -sd ' ' - || echo unknown)
SWIFTV=$(swift --version 2>&1 | head -1 || echo unknown)

mkdir -p "$RESULTS"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
[ "$SELF_TEST" = 1 ] && PASS+=(--self-test) && STAMP="$STAMP-selftest"

# run_bench OUT [ARGS...]: one benchmark run writing OUT. The ${PASS[@]+...} form
# expands an empty array safely under `set -u` on macOS's bash 3.2.
run_bench() {  # out-file, extra args...
  local out=$1; shift
  "$BIN" run --out "$out" --machine "$MACHINE" --daemon "$DAEMON" --daemon-rev "$REV" \
    --xcode "$XCODE" --swift "$SWIFTV" --work "$WORK" ${PASS[@]+"${PASS[@]}"} "$@"
}

OUT="$RESULTS/$STAMP-$MACHINE.json"
echo "==> running ($MACHINE)"
rc=0
run_bench "$OUT" || rc=$?
if [ "$rc" != 0 ]; then
  # Report-only never fails: keep whatever results were written and compare those.
  [ "$REPORT_ONLY" = 1 ] || exit "$rc"
  echo "==> report-only: the run ended early (exit $rc); not failing"
  [ -f "$OUT" ] || exit 0
fi

if [ "$RECORD" = 1 ]; then
  [ "$SELF_TEST" = 1 ] && { echo "bench.sh: refusing to record a self-test run" >&2; exit 64; }
  [ "$PARTIAL" = 1 ] && { echo "bench.sh: refusing to record a partial run (--filter / --skip-daemon)" >&2; exit 64; }
  args=(record --baseline "$BASELINE" --current "$OUT" --machine "$MACHINE")
  [ "$PROVISIONAL" = 1 ] && args+=(--provisional)
  "$BIN" "${args[@]}"
  exit 0
fi

echo "==> comparing with bench/baseline.json"
rc=0
"$BIN" compare --baseline "$BASELINE" --current "$OUT" --machine "$MACHINE" --regressed-out "$WORK/regressed.txt" || rc=$?
case $rc in
  0) echo "==> PASS: no metric regressed beyond its tolerance"; exit 0 ;;
  2) echo "==> no baseline for $MACHINE: report only (record one with scripts/bench.sh --record)"; exit 0 ;;
  1) ;;
  *) echo "bench.sh: compare failed ($rc)" >&2; exit "$rc" ;;
esac

# Noise check: re-run only the regressed metrics. A metric fails only if it
# regresses again. If the CPU canary says the machine itself is slower than at
# baseline time, wait and retry (up to 3 re-runs) instead of blaming the code.
FILTER=$(paste -sd , "$WORK/regressed.txt")
for attempt in 1 2 3; do
  echo "==> regressed: $FILTER; re-running those to rule out noise (attempt $attempt)"
  OUT2="$RESULTS/$STAMP-$MACHINE-rerun$attempt.json"
  run_rc=0
  run_bench "$OUT2" --filter "$FILTER" || run_rc=$?
  if [ "$run_rc" != 0 ]; then
    [ "$REPORT_ONLY" = 1 ] && { echo "==> report-only: re-run ended early (exit $run_rc); not failing"; exit 0; }
    exit "$run_rc"
  fi
  rc=0
  "$BIN" compare --baseline "$BASELINE" --current "$OUT2" --machine "$MACHINE" \
    --regressed-out "$WORK/regressed2.txt" --busy-out "$WORK/busy.txt" || rc=$?
  case $rc in
    0) echo "==> PASS: the first-run regressions did not reproduce (noise)"; exit 0 ;;
    1) ;;
    *) echo "bench.sh: compare failed ($rc)" >&2; exit "$rc" ;;
  esac
  FILTER=$(paste -sd , "$WORK/regressed2.txt")
  [ -s "$WORK/busy.txt" ] || break
  if [ "$attempt" -lt 3 ]; then echo "==> machine busy (canary.cpu slower than at baseline); waiting 30 s"; sleep 30; fi
done
if [ -s "$WORK/busy.txt" ]; then
  echo "==> INCONCLUSIVE: still regressed ($FILTER), but the machine stayed busy (canary.cpu); rerun when it's quiet"
  [ "$REPORT_ONLY" = 1 ] && exit 0
  exit 75
fi
echo "==> FAIL: regressed on every run: $FILTER"
[ "$REPORT_ONLY" = 1 ] && { echo "==> report-only: not failing"; exit 0; }
exit 1
