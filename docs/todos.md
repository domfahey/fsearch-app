# To do

Open work, by priority. "You" items need the maintainer: a decision, credentials, design work or a public action. Finished work lives in [CHANGELOG.md](../CHANGELOG.md) and the git history, not here.

## Docs follow-ups

- [ ] Switch the Help menu links (`HelpLinks.base`, `blob/main`) to tag-pinned links after 0.1.0.

## P2: features

- [ ] Server-side paging beyond 1,000 rows in the Everything-style search window once the daemon adds `offset`/`sort`/`total_hits` (the multi-window v2 UI and `SearchWindowQuery.PageRequest` contract are already in place; see [ADR 0020](adr/0020-everything-style-search-window.md), [ADR 0021](adr/0021-daemon-fork-vs-upstream-strategy.md), and [roadmap](roadmap.md)).

## Upstream (fsearch)

- [ ] Upstream closed PRs #12 to #14 unmerged (2026-10-12) and shipped its own fixes in v0.2.1 and v0.2.2. We stay on the fork pin `d8c2ae6` (tagged `app-pin-2026-12-13`) per [ADR 0013](adr/0013-keep-the-daemon-on-the-fork-pin-after-upstream-closed-the-prs.md). Re-pin to an upstream tag when a release has the stray-daemon yield (`ba100f4`) and passes the integration tests and benchmark gate. Then update THIRD_PARTY_NOTICES.md. Keep the fork's `tests-daemon` branch until then.
- [ ] Daemon changes the app wants (the socket peer check is a security issue: report it privately, through a security advisory on noahdunnagan/fsearch, not a public issue):
  - version in `status`;
  - agent ownership for the app's LaunchAgent;
  - a daemon-wide query log;
  - **check the connecting client's code signature** on the socket;
    once the daemon checks peers, Debug and ad-hoc builds of this app will be refused; give developers a path (an `allowed-clients` entry written by `make daemon`, or the opt-out in test mode) and document it in CONTRIBUTING;
  - Unicode normalization and case folding for names and queries;
  - apply the query's `limit:` over the JSON limit;
  - a daemon.log path option for the bundled helper: let the daemon open its own `daemon.log` via a flag or env var (SMAppService plists can't set a per-user `StandardErrorPath`).

## You

**Signing and releases**
- [ ] Back up the `Developer ID Application: Dominic Fahey (MR3WJZ83MR)` certificate as a `.p12` (Keychain Access → Export). CI's signing secret needs it too.
- [ ] `xcrun notarytool store-credentials fsearch-notary --apple-id … --team-id MR3WJZ83MR`. For CI, also create an App Store Connect API key.
- [ ] Sparkle: run `generate_keys`, back up the private key with `generate_keys -x`, and put the public key into `SUPublicEDKey`.
- [ ] Task 0: the Full Disk Access attribution experiment (which binary macOS lists) and live macOS 15+ verification of `[IntentFile]` behavior for `SearchFilesIntent` / `RunSavedSearchIntent` in File Names mode ([ADR 0015](adr/0015-app-intents-search-files-action.md)).
- [ ] Add the CI secrets listed in [docs/release-checklist.md](release-checklist.md) (GitHub Pages is already created and enabled on `gh-pages` at `https://domfahey.github.io/fsearch-app/`; only publishing the first signed `appcast.xml` remains at release time).
- [ ] Test an update: install a build with a lowered `CFBundleVersion`, run `defaults delete com.domfahey.fsearch SULastCheckTime`, and confirm the update is offered.
- [ ] Do a [release dry run](release-checklist.md#release-dry-run) on `main`, then tag `v0.1.0` on `main` (CI's `release-build` job builds the unsigned archive; `release-sign` signs it and puts the DMG, `.sha256`, DMG `.intoto.jsonl` provenance attestation, and daemon CycloneDX SBOM with its `.intoto.jsonl` attestation into a draft GitHub release; local fallback: `scripts/release.sh 0.1.0`), run `scripts/appcast.sh`, publish the release and `gh-pages` appcast, then add a Homebrew cask (with `zap`).

**By hand**
- [ ] Manual checks:
  - the ⌥Space hotkey and the Raycast warning;
  - Japanese and Chinese input in the panel;
  - ⌥⌘D with the menu closed;
  - `defaults delete com.domfahey.fsearch` clears settings;
  - the panel frame on the built-in display, held ↵ replay, scrolling to the selection;
  - editor URL schemes for VS Code and Cursor (and Zed, Sublime Text and BBEdit if installed);
  - switching between Classic Panel and Search Window in **Settings → Search interface**;
  - Search Window actions: `⌘C` Copy Path (table-focused vs search field), `⌘Y` Quick Look selection follow, Saved Search **Rename…**, **Copy Search Link** (`fsearch://search?...&ui=window`), and the **Run Saved Search** Shortcut.

**Design and outreach**
- [ ] README screenshots or a demo GIF.
- [ ] Follow up on noahdunnagan/fsearch#18.
