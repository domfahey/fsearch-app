#!/usr/bin/env bash
# Build the pinned daemon into Vendor/fsearch and record its revision and checksum.
# Universal (arm64 + x86_64) by default; pass --host-only
# (or FSEARCH_HOST_ONLY=1) to compile only the current Mac's architecture.
#
# Usage: scripts/build-daemon.sh [--host-only | --if-needed | --check | --embed FILE | --snapshot FILE]
# --embed requires both slices. --snapshot needs only the host slice and prints its revision.
# FSEARCH_REPO / FSEARCH_REV override the pin. Only the build modes and --if-needed fetch.
# Prerequisites: git, rustup and cargo, lipo and otool (Xcode), lockf and shasum (macOS).
#
# It builds in a temp directory and writes to Vendor/ or the requested copy destination.
# It never touches the real index, LaunchAgents or ~/.local/bin.
# Exit codes: 0 on success; non-zero (from set -e) if any step fails.
set -euo pipefail
unset CDPATH
HOST_ONLY=${FSEARCH_HOST_ONLY:-0}
MODE=build
case "${1:-}" in
  --host-only) HOST_ONLY=1; shift ;;
  --if-needed|--check) MODE=$1; shift ;;
  --embed) MODE=$1; DEST=${2:?--embed needs a destination}; HOST_ONLY=0; shift 2 ;;
  --snapshot) MODE=$1; DEST=${2:?--snapshot needs a destination}; HOST_ONLY=1; shift 2 ;;
  "") ;;
  *) echo "build-daemon: unknown option $1" >&2; exit 2 ;;
esac
[ $# -eq 0 ] || { echo "build-daemon: unexpected arguments: $*" >&2; exit 2; }
REPO=${FSEARCH_REPO:-https://github.com/domfahey/fsearch.git}
REV=${FSEARCH_REV:-d8c2ae6a321f7f776157ce5de35cfb9fe1773300}   # domfahey/fsearch fork with ba100f4, integration tests and the Serde fixes (ADR 0013)
[[ "$REV" =~ ^[0-9a-f]{40}$ ]] || { echo "build-daemon: expected a full commit SHA" >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="$ROOT/Vendor/fsearch"

ARCHS=(arm64 x86_64)
if [ "$HOST_ONLY" = 1 ]; then ARCHS=("$(uname -m)"); fi

# A symlink may point at a separately installed CLI. Never reuse or write through it.
check_file() {
  if [ -L "$1" ] || { [ -e "$1" ] && [ ! -f "$1" ]; }; then
    echo "build-daemon: refusing symlink or non-regular file at $1" >&2
    exit 1
  fi
}

check_paths() {
  if [ -L "$ROOT/Vendor" ]; then
    echo "build-daemon: refusing symlink at Vendor/" >&2
    exit 1
  fi
  check_file "$BIN"
  check_file "$BIN.rev"
  check_file "$BIN.sha256"
}

# The shell keeps fd 9 open on the Vendor directory until the protected block ends.
# The kernel releases the lock even if the process is interrupted.
lock_vendor() {
  /usr/bin/lockf -s -t 5 9 || { echo "build-daemon: could not lock Vendor/ (retry the build)" >&2; exit 1; }
  check_paths
}

usable_binary() {
  local arch
  [ -f "$1" ] && [ -s "$1" ] && [ -x "$1" ] && lipo "$1" -verify_arch "${ARCHS[@]}" 2>/dev/null || return 1
  # lipo also accepts object files and libraries. Each required slice must be MH_EXECUTE.
  for arch in "${ARCHS[@]}"; do
    otool -arch "$arch" -hv "$1" 2>/dev/null |
      awk '$1 == "MH_MAGIC_64" { count++; type = $5 } END { exit (count != 1 || type != "EXECUTE") }' || return 1
  done
}

# Older builds may have replaced the binary or the revision independently.
# Bind both in one record. Hash stdin so checkout paths never enter the record.
checksum_record() {
  local digest
  digest=$(/usr/bin/shasum -a 256 < "$1") || return 1
  printf '%s %s\n' "$REV" "${digest%% *}"
}

check_paths
if [ "$MODE" != build ]; then
  if [ -d "$ROOT/Vendor" ]; then
    {
      lock_vendor
      if [ -f "$BIN" ] && [ -f "$BIN.rev" ] && [ -f "$BIN.sha256" ] &&
        printf '%s\n' "$REV" | cmp -s - "$BIN.rev"; then
        # A legacy publisher may ignore the lock. Verify the actual copy
        # before replacing an existing helper in the bundle.
        candidate=$BIN
        if [ "$MODE" = --embed ] || [ "$MODE" = --snapshot ]; then
          check_file "$DEST"
          candidate=$(mktemp "$DEST.XXXXXX")
          trap 'rm -f "$candidate"' EXIT
          cp -p "$BIN" "$candidate"
        fi
        if usable_binary "$candidate" && checksum_record "$candidate" | cmp -s - "$BIN.sha256"; then
          if [ "$candidate" != "$BIN" ]; then
            mv -f "$candidate" "$DEST"
            trap - EXIT
          fi
          if [ "$MODE" = --snapshot ]; then printf '%s\n' "$REV"; fi
          exit 0
        fi
      fi
    } 9<"$ROOT/Vendor"
  fi
  if [ "$MODE" != --if-needed ]; then
    echo "error: expected Vendor/fsearch at $REV for ${ARCHS[*]} (run make daemon)" >&2
    exit 1
  fi
  echo "Building Vendor/fsearch for $REV"
fi
# Check mktemp separately. Bash accepts cd "", which would arm cleanup on the checkout.
WORK=$(mktemp -d) || exit 1
# Cargo sees the physical path, so --remap-path-prefix must use it too.
WORK=$(cd -- "${WORK:?mktemp returned no directory}" && pwd -P)
# The clone and target builds are large; remove them however the script ends.
trap 'rm -rf "$WORK"' EXIT
# Fetch the exact commit retained by the fork's app-pin-2026-12-13 tag.
git init -q "$WORK/fsearch"
git -C "$WORK/fsearch" fetch --quiet --depth 1 "$REPO" "$REV"
git -C "$WORK/fsearch" checkout --quiet FETCH_HEAD
[ "$(git -C "$WORK/fsearch" rev-parse HEAD)" = "$REV" ] || { echo "build-daemon: fetched commit is not $REV" >&2; exit 1; }
TARGETS=()
for arch in "${ARCHS[@]}"; do
  case "$arch" in
    arm64) TARGETS+=(aarch64-apple-darwin) ;;
    x86_64) TARGETS+=(x86_64-apple-darwin) ;;
    *) echo "build-daemon: unsupported host arch $arch" >&2; exit 1 ;;
  esac
done
# Quiet on success: the targets are usually installed already; print stderr if rustup fails.
if ! RUSTUP_OUT=$(rustup target add "${TARGETS[@]}" 2>&1); then
  printf '%s\n' "$RUSTUP_OUT" >&2
  exit 1
fi
# Reproducibility: keep the builder's paths out of the binary (panic locations and debug
# info embed them) and pin build timestamps to the pinned commit's time. Later
# --remap-path-prefix flags win, so the broad $HOME rule comes first.
SYSROOT=$(rustc --print sysroot)
CARGO_DIR=${CARGO_HOME:-$HOME/.cargo}
US=$'\037'   # CARGO_ENCODED_RUSTFLAGS separates flags with 0x1f and overrides any ambient RUSTFLAGS
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=/home${US}--remap-path-prefix=$SYSROOT=/rustc${US}--remap-path-prefix=$CARGO_DIR=/cargo${US}--remap-path-prefix=$WORK/fsearch=/build"
SOURCE_DATE_EPOCH=$(git -C "$WORK/fsearch" show -s --format=%ct HEAD)
export SOURCE_DATE_EPOCH
for t in "${TARGETS[@]}"; do
  (cd "$WORK/fsearch" && cargo build --release --locked --quiet --target "$t")
done
if [ "${#TARGETS[@]}" -eq 1 ]; then
  built="$WORK/fsearch/target/${TARGETS[0]}/release/fsearch"
else
  built="$WORK/fsearch-universal"
  lipo -create -output "$built" \
    "$WORK/fsearch/target/aarch64-apple-darwin/release/fsearch" \
    "$WORK/fsearch/target/x86_64-apple-darwin/release/fsearch"
fi
check_file "$built"
lipo -info "$built"
usable_binary "$built" || { echo "build-daemon: expected executable for ${ARCHS[*]}" >&2; exit 1; }
checksum_record "$built" > "$WORK/fsearch.sha256"
mkdir -p "$ROOT/Vendor"
{
  lock_vendor
  # Invalidate the old marker first so an interrupted install fails closed.
  rm -f "$BIN.rev" "$BIN.sha256"
  mv -f "$built" "$BIN"
  mv -f "$WORK/fsearch.sha256" "$BIN.sha256"
  echo "$REV" > "$BIN.rev"
} 9<"$ROOT/Vendor"
