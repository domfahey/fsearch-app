#!/usr/bin/env bash
# Build the pinned fsearch daemon into Vendor/fsearch, and record the revision
# in Vendor/fsearch.rev. Universal (arm64 + x86_64) by default; pass --host-only
# (or FSEARCH_HOST_ONLY=1) to compile only the current Mac's architecture.
#
# Usage: scripts/build-daemon.sh [--host-only | --if-needed | --check]
# FSEARCH_REPO / FSEARCH_REV override the pin. --check never fetches or builds.
# Prerequisites: git, rustup and cargo, lipo (Xcode, for universal). Needs network access to clone.
#
# It builds in a temp directory and writes only to Vendor/. It never touches the
# real index (~/Library/Application Support/FSearch), LaunchAgents or ~/.local/bin.
# Exit codes: 0 on success; non-zero (from set -e) if any step fails.
set -euo pipefail
HOST_ONLY=${FSEARCH_HOST_ONLY:-0}
MODE=build
case "${1:-}" in
  --host-only) HOST_ONLY=1; shift ;;
  --if-needed|--check) MODE=$1; shift ;;
  "") ;;
  *) echo "build-daemon: unknown option $1 (usage: scripts/build-daemon.sh [--host-only | --if-needed | --check])" >&2; exit 2 ;;
esac
[ $# -eq 0 ] || { echo "build-daemon: unexpected arguments: $*" >&2; exit 2; }
REPO=${FSEARCH_REPO:-https://github.com/domfahey/fsearch.git}
REV=${FSEARCH_REV:-d8c2ae6a321f7f776157ce5de35cfb9fe1773300}   # domfahey/fsearch fork with ba100f4, integration tests and the Serde fixes (ADR 0013)
[[ "$REV" =~ ^[0-9a-f]{40}$ ]] || { echo "build-daemon: expected a full commit SHA" >&2; exit 1; }
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BIN="$ROOT/Vendor/fsearch"
if [ "$MODE" != build ]; then
  if [ -f "$BIN" ] && [ -s "$BIN" ] && [ -x "$BIN" ] &&
    [ -f "$BIN.rev" ] && [ "$(cat "$BIN.rev")" = "$REV" ]; then
    exit 0
  fi
  if [ "$MODE" = --check ]; then
    echo "error: Vendor/fsearch is missing, unusable or does not match $REV (run make daemon)" >&2
    exit 1
  fi
  echo "Building Vendor/fsearch for $REV"
fi
# A local override may point at a separately installed CLI. Never write through it.
if [ -L "$ROOT/Vendor" ] || [ -L "$BIN" ] || [ -L "$BIN.rev" ] || [ -d "$BIN" ]; then
  echo "build-daemon: refusing to overwrite a symlink or directory in Vendor/" >&2
  exit 1
fi
# The physical path (/private/var/..., not the /var/... symlink mktemp returns): cargo sees
# the physical one, and --remap-path-prefix below must match it to keep it out of the binary.
WORK=$(cd "$(mktemp -d)" && pwd -P)
# The clone and target builds are large; remove them however the script ends.
trap 'rm -rf "$WORK"' EXIT
# Fetch the exact commit retained by the fork's app-pin-2026-12-13 tag.
git init -q "$WORK/fsearch"
git -C "$WORK/fsearch" fetch --quiet --depth 1 "$REPO" "$REV"
git -C "$WORK/fsearch" checkout --quiet FETCH_HEAD
[ "$(git -C "$WORK/fsearch" rev-parse HEAD)" = "$REV" ] || { echo "build-daemon: fetched commit is not $REV" >&2; exit 1; }
if [ "$HOST_ONLY" = 1 ]; then
  case "$(uname -m)" in
    arm64) TARGETS=(aarch64-apple-darwin) ;;
    x86_64) TARGETS=(x86_64-apple-darwin) ;;
    *) echo "build-daemon: unsupported host arch $(uname -m)" >&2; exit 1 ;;
  esac
else
  TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
fi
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
lipo -info "$built"
mkdir -p "$ROOT/Vendor"
# A failed or interrupted replacement must not leave a valid-looking old marker.
rm -f "$BIN.rev"
mv -f "$built" "$BIN"
echo "$REV" > "$BIN.rev"
