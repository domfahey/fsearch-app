# 0021. Daemon fork vs. upstream strategy after v0.2.2

Date: 2026-11-29
Status: Proposed

## Context

[ADR 0010](0010-pin-the-daemon-to-a-fork-commit.md) and [ADR 0013](0013-keep-the-daemon-on-the-fork-pin-after-upstream-closed-the-prs.md) pinned the bundled `fsearch` binary to `domfahey/fsearch` commit `d26cf78`, while upstream `noahdunnagan/fsearch` reached `v0.2.2` after closing PRs #12–#14 unmerged. On 2026-12-13 the pin moved to `d8c2ae6` (tagged `app-pin-2026-12-13`). Only `Cargo.lock` changed to address Serde advisories and yanked packages.

Now that the `v1` Launcher Panel and `v2` Search Window UI ([ADR 0020](0020-everything-style-search-window.md)) are complete on the app side, four daemon-side capabilities remain blocked on the pinned daemon protocol and binary:

1. **Server-side paging past 1,000 rows (`offset` / `sort` / `total_hits`):** `SearchWindowQuery.PageRequest` already carries `offset`, `limit`, and `sort`, but the pinned daemon returns only top-`k` relevance-sorted hits and cannot page or sort server-side across >1,000 matches.
2. **Bundled helper `--log-file` (`daemon.log`):** `SMAppService` agent plists inside a signed app bundle cannot expand `~` in `StandardErrorPath`, so the bundled helper writes no `daemon.log`. The daemon needs a flag or environment variable to open `daemon.log` in its own data folder.
3. **`status.version`:** Exposing the daemon version in `status` replies so the app can detect protocol or binary mismatches cleanly.
4. **Daemon-side socket peer code-signature verification:** Checking the connecting client's code signature on `fsearch.sock` so arbitrary same-user processes cannot query an FDA-privileged daemon directly (with a documented developer/test path for Debug and ad-hoc builds; tracked privately with upstream per [SECURITY.md](../../.github/SECURITY.md)).

## Considered options

- **Option A — Rebase and extend the `domfahey/fsearch` fork:** Rebase the fork's `ba100f4` stray-daemon yield and test support (`FSEARCH_ROOT`, integration tests) onto upstream `v0.2.2`+, implement the four capabilities above on the fork, update `REV` in `scripts/build-daemon.sh`, re-record `bench/baseline.json`, and update `THIRD_PARTY_NOTICES.md`.
  - *Pros:* Full control over schedule and wire compatibility; immediately unblocks >1,000-row Search Window paging, helper logging, `status.version`, and peer verification while keeping `ba100f4` and `v0.2.2` fixes.
  - *Cons:* Diverges further from upstream wire protocol (`offset`/`sort`/`total_hits`, `status.version`), increases fork maintenance burden across future upstream releases, and risks protocol drift if upstream later ships a different paging or status schema.
- **Option B — Wait for upstream `noahdunnagan/fsearch` after `#18`:** Keep the current fork pin for `v0.1.0`, coordinate on `noahdunnagan/fsearch#18` (and private security advisory for peer verification) until upstream ships those capabilities and satisfies [ADR 0013](0013-keep-the-daemon-on-the-fork-pin-after-upstream-closed-the-prs.md)'s re-pinning criteria (stray-daemon yield or equivalent, plus passing integration tests and benchmark gate), then re-pin to an upstream tag.
  - *Pros:* Zero permanent protocol fork; avoids diverging from CLI daemons users install separately (`fsearch install --login`), which FSearch reuses ([ADR 0003](0003-never-take-over-a-daemon-the-app-did-not-start.md)).
  - *Cons:* Timeline depends on upstream priorities; Search Window stays capped at 1,000 rows and the bundled helper remains without `daemon.log` until upstream acts (unless Option A is chosen later).

## Decision (Proposed)

Defer Option A vs. Option B until after `v0.1.0` ships and follow-up on `noahdunnagan/fsearch#18` settles:

- Ship `v0.1.0` on the fork with the Serde fixes ([ADR 0013](0013-keep-the-daemon-on-the-fork-pin-after-upstream-closed-the-prs.md)) so the release focuses on signing, notarization, and live macOS 15+ validation.
- Keep FSearch's client-side contracts forward-compatible with CLI daemons (`SearchWindowQuery.PageRequest`, optional `DaemonStatus` decoding, `PeerIdentity` fallback) so any daemon upgrade works gracefully with older CLI daemons.
- Revisit this record after `v0.1.0` and upstream follow-up: accept **Option B** if upstream schedules the protocol/peer changes on a compatible timeline, or accept **Option A** (with capability negotiation so CLI daemons without the new fields continue working) if upstream declines.

## Consequences

- `scripts/build-daemon.sh` pins `d8c2ae6` for `v0.1.0`.
- [To do](../todos.md) and [Roadmap](../roadmap.md) track the four daemon capabilities against this decision without blocking `v0.1.0`.
- Whichever option is accepted later must keep backward compatibility with older `fsearch` CLI daemons ([ADR 0003](0003-never-take-over-a-daemon-the-app-did-not-start.md)).
