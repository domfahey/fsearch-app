# 0022. Validate the cached daemon and give each run its own copy

Date: 2026-12-13
Status: Accepted

## Context

`scripts/build-daemon.sh` builds the pinned daemon ([ADR 0010](0010-pin-the-daemon-to-a-fork-commit.md)) into `Vendor/fsearch`, a git-ignored cache that Make, Xcode, the tests and the benchmarks all reuse. Make used to treat any existing `Vendor/fsearch` as current. After #50 moved the pin, a checkout with an older helper and no revision marker kept that helper, and Xcode could copy it into the app.

Checking a revision marker alone is not enough either. The marker and the binary can be replaced on their own, by an older build or by an install that was cut short. A symlinked cache can point at a separately installed CLI. Overlapping builds can pair one build's binary with another's revision. A test or benchmark that reads `Vendor/fsearch` directly can find the binary replaced while it runs. App builds must contain both Mac architectures, while Kit tests and benchmarks need only the host's.

## Considered options

- Trust any existing `Vendor/fsearch`. Fast, but this is the bug that shipped a stale helper.
- Rebuild the daemon on every build. Always current, but slow, and it needs the network and Rust for every build and test.
- Compare only `Vendor/fsearch.rev` with the pin. Catches a moved pin, but not a binary and marker that no longer belong together, a missing architecture or a symlink.
- Bind the revision and the binary's digest in one record, check the binary itself, lock `Vendor/` while it changes, and give each consumer a checked private copy. This is the choice below.

## Decision

- The pin is a full 40-character commit (`REV`, overridable with `FSEARCH_REV`). Each build writes `Vendor/fsearch.rev` and `Vendor/fsearch.sha256`, which holds the revision and the binary's SHA-256 digest on one line.
- A cached helper counts as current only if the revision matches, the digest matches, and every required architecture is a single `MH_EXECUTE` slice (checked with `lipo` and `otool`). Otherwise Make rebuilds it (`--if-needed`), and `--check` (used by `make doctor` and CI's cache checks) fails. A matching helper works offline.
- `Vendor/`, the binary and both metadata files must not be symlinks or non-regular files.
- The script installs the helper and its metadata, and checks or copies it, while holding a `lockf` lock on `Vendor/`. It removes the old marker and checksum first, so an install that is cut short leaves no valid record. Fetching and compiling happen outside the lock, in a temporary directory.
- App builds and archives need arm64 and x86_64. The Xcode embed phase runs `build-daemon.sh --embed` and copies a checked helper into the bundle. Kit tests and benchmarks may use the host architecture alone (`FSEARCH_HOST_ONLY=1`, `--snapshot`).
- Each Kit test run, UI test run and benchmark run gets its own checked copy (`scripts/test-kit.sh` passes it as `FSEARCH_KIT_DAEMON`), so another build can replace the cache without changing the daemon under test.

## Consequences

- A moved pin, a damaged binary, a missing architecture or a symlinked cache is rebuilt or rejected before it reaches the app or a test.
- Caches made before this change have no checksum file, so they are rebuilt once.
- The checksum is computed locally after the build. It ties the binary to its revision and catches damage or mixed-up files. It does not prove where the source came from: that still rests on fetching the exact pinned commit with `cargo build --locked` ([ADR 0010](0010-pin-the-daemon-to-a-fork-commit.md)).
- `scripts/test-daemon-pin.sh` and `scripts/test-daemon-publication.sh` test these rules with temporary fixtures in `make lint` and CI, without running a daemon.
- A plain `swift test` in the package still uses `Vendor/fsearch` without checking it. Use `make test` or `scripts/test-kit.sh`.
- See [CONTRIBUTING.md](../../CONTRIBUTING.md) for the commands.
