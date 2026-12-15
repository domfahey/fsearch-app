# Release runbook

This runbook is for maintainers cutting a release of FSearch for Mac. Nothing has been released yet. Version 0.1.0 is next.

Follow the sections in order. Do the setup once, then repeat "Cut a release" for each version.

## Set up once

- [ ] Generate the Sparkle EdDSA key pair with Sparkle's `generate_keys` (in `build/SourcePackages/artifacts/sparkle/Sparkle/bin/` after a build). The private key goes in your Keychain. Put the printed public key in `SUPublicEDKey` in `App/Resources/Info.plist`. Until you do, the key reads `REPLACE_WITH_SPARKLE_PUBLIC_KEY`, the updater does not start, **Check for Updates…** is hidden and `scripts/release.sh` refuses to run.
- [ ] Back up the private key: `generate_keys -x fsearch-sparkle-private.key` exports it from the Keychain. Keep the file in a password manager, never in the repo. If you lose it, existing installs cannot update. Restore it on another Mac with `generate_keys -f fsearch-sparkle-private.key`.
- [ ] Install a Developer ID Application certificate, then `export DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"`.
- [ ] Store notary credentials: `xcrun notarytool store-credentials fsearch-notary`.
- [ ] GitHub Pages is set up behind `SUFeedURL` (`https://domfahey.github.io/fsearch-app/appcast.xml`, served from the root of `gh-pages`; only `appcast.xml` remains to be published on the first release).
- [ ] For tag builds in CI, add these secrets to the `release` environment: `DEVELOPER_ID`, `DEVELOPER_ID_CERT_P12_BASE64`, `DEVELOPER_ID_CERT_PASSWORD`, `KEYCHAIN_PASSWORD`, `NOTARY_API_KEY_P8_BASE64` (the `.p8` file, base64), `NOTARY_API_KEY_ID` and `NOTARY_API_ISSUER_ID`.

## Cut a release

### 1. Prepare the version

- [ ] Make sure `main` is green in CI and that `make ci` passes locally.
- [ ] Update `MARKETING_VERSION` in `project.yml` to the new version. Release builds take their version from the tag, but Debug builds show this value.
- [ ] In [CHANGELOG.md](../CHANGELOG.md), rename the Unreleased section to `## [X.Y.Z] - YYYY-MM-DD`. Add a new empty `## [Unreleased]` above it. Update the compare links at the bottom: `[Unreleased]` compares `vX.Y.Z...main`, and `[X.Y.Z]` compares the previous tag to `vX.Y.Z` (for the first release, link to the tag itself).
- [ ] Commit these changes on `main`.
- [ ] Check the build number. `scripts/release.sh` sets `CFBundleShortVersionString` from the version and `CFBundleVersion` from `git rev-list --count HEAD`, so it needs a full clone. The number must be greater than the `sparkle:version` of the last appcast entry, or Sparkle will not offer the update. Tag releases only on commits of `main`, whose commit count only grows. The script refuses a build number that is not greater than the last release's: the highest `git rev-list --count` among the `v[0-9]*` tags other than this release's own tag on `HEAD`, and `release/last-build` if that file exists. A second tag on an already released commit fails the check. CI's release jobs fetch the full history and the tags for this, and fail if they find no `v[0-9]*` tag.
- [ ] Do a release dry run on `main` after the commit above: `gh workflow run ci.yml --ref main -f dry_run_version=X.Y.Z-dryrun`, then `gh run watch`. It runs the release build and the handoff checks without signing (see [Release dry run](#release-dry-run)). The order is: set the real `SUPublicEDKey` on `main` (see [Set up once](#set-up-once)), run the dry run, then tag. With the placeholder key, the dry run (like a tag build) fails at the first step of `release-build`, which still waits for `kit`, `app` and `lint` (about 45 minutes).

### 2. Tag

- [ ] Create the tag. Sign it if you have signing configured: `git tag -s vX.Y.Z -m "FSearch X.Y.Z"`. Otherwise use `git tag -a vX.Y.Z -m "FSearch X.Y.Z"`.
- [ ] Push the tag: `git push origin vX.Y.Z`.

### 3. Build the release

CI's tag build is the release of record. Pushing a `v[0-9]*` tag runs two jobs after the `kit`, `app` and `lint` jobs: `release-build` runs `scripts/release.sh --prepare`, then `release-sign` runs `scripts/release.sh --sign` on another runner (see [CI release job](#ci-release-job-environment-approval-provenance)). Between them, the script builds and signs the app, notarizes and staples the app first (so the copy inside the DMG carries its own ticket for offline Gatekeeper checks), packages and signs the DMG, notarizes and staples the DMG, verifies both, and writes the SHA-256 checksum. If the repository protects `release-sign` with an environment that needs approval, approve the run.

- [ ] Watch the run finish. Download the `FSearch-dmg` artifact from the run. It holds the DMG, its `.sha256` checksum and the `.intoto.jsonl` provenance attestation. It also holds the daemon's SBOM, `fsearch-daemon-vX.Y.Z.cdx.json` (CycloneDX, the daemon's Rust crates), and its attestation, `fsearch-daemon-vX.Y.Z.cdx.json.intoto.jsonl`. The Swift packages are not in the SBOM; they are listed in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

If CI cannot run, use the fallback: on a Mac with the setup above, check out the tag and run `scripts/release.sh X.Y.Z` (both phases in one go). The output lands in `build/release/`, including `FSearch-X.Y.Z.dmg` and `FSearch-X.Y.Z.dmg.sha256`. The script also writes `release/last-build`, which is git-ignored. Keep it with your release records, or copy the last appcast's build number into it on a new Mac. The tags cover the same check when the file is missing, as in CI's fresh checkout, provided every release was tagged.

### 4. Verify the DMG

Run these on a real Mac, on the DMG from step 3.

- [ ] `spctl` accepts the DMG and the app, and `xcrun stapler validate` passes on both. The release script checks this and prints "accepted" for both.
- [ ] The checksum and attestation pass: `shasum -a 256 -c FSearch-X.Y.Z.dmg.sha256` and `gh attestation verify FSearch-X.Y.Z.dmg -R domfahey/fsearch-app --signer-workflow domfahey/fsearch-app/.github/workflows/ci.yml --source-ref refs/tags/vX.Y.Z`. `scripts/appcast.sh` runs both again before it signs (step 6).
- [ ] The helper satisfies the app's runtime signature requirement. `scripts/release.sh` checks this with `codesign --verify -R=` and fails the build if it does not, and it also refuses a `DEVELOPER_ID` from a different team than the one in `SocketHolder.swift`.
- [ ] Sparkle's nested code is signed. `codesign -dvv` on `Sparkle.framework/Versions/B/Autoupdate` and `Updater.app` shows the Developer ID authority, a timestamp and `flags=0x10000(runtime)`. Sparkle's `XPCServices` folder must be absent, because the app is not sandboxed. See [ADR 0008](adr/0008-strip-sparkles-xpc-services.md).
- [ ] The DMG opens with FSearch.app beside an Applications shortcut.
- [ ] A fresh install (new user account) opens with no Gatekeeper warning.
- [ ] Onboarding: all four steps work, and the login item appears as FSearch.
- [ ] Confirm which program macOS lists for Full Disk Access (the app or the helper), and that the step's text matches it.
- [ ] The hotkey opens the panel. A name search, **Search inside files** and **Find definitions** all return results.
- [ ] The default hotkey is ⌥Space. If Raycast or another launcher holds it, the conflict warning appears.
- [ ] Quick Look keeps the panel open.
- [ ] Drag a result row to Finder (it copies or moves the file) and to a Mail compose window (it attaches the file).
- [ ] Open, Reveal, Quick Look, Copy Path and ⌘K work on a file whose name has spaces and an emoji.
- [ ] Open at a line works in Zed, Sublime Text and BBEdit. These are untested so far.
- [ ] Reopening the panel within 60 seconds restores the previous selection, and focus returns to the previously active app when the panel hides.
- [ ] With the CLI's daemon running (`fsearch install --login`), the app uses it and does not start a second one.
- [ ] Debug mode on: the search log fills across both the panel and Search Windows. **Clear Log** empties it. Turning debug mode off removes the file.
- [ ] Search Window & preview pane: embedded `QLPreviewView` loads previews cleanly under Hardened Runtime and releases audio/video playback immediately when toggling `⌥⌘P`, switching selection, or closing the window.
- [ ] Search Window multi-window & actions: `⌘N` opens independent Search Windows; `⌘C` (Copy Path, table-focused), `⌘⇧C` (Copy File), `⌘Y` (Quick Look with selection follow and Trash close), `⌘⌫` (Trash), and context-menu **Open With** work on single and multi-selections.
- [ ] Search Window Saved Searches: saving, renaming (**Rename…**), and deleting user Saved Searches in the sidebar sync across open windows and persist across app relaunches.
- [ ] UI switcher & URL scheme: **Settings → Search interface** switches the global shortcut, menu-bar **Search…**, reopen, and default `fsearch://` handling between Classic Panel and Search Window; `open 'fsearch://search?q=test&ui=window'` opens a Search Window directly and **Copy Search Link** round-trips.
- [ ] Shortcuts: **Search Files** and **Run Saved Search** return results in File Names mode on macOS 15+ and refuse content searches while **Allow Shortcuts to search inside files** is off.
- [ ] Upgrade over the previous version through Sparkle: Full Disk Access is still on, and the index was not rebuilt.
- [ ] Update test, before you publish to everyone: build a copy with a lower version (`xcodebuild ... CURRENT_PROJECT_VERSION=0`, or edit the built app's `CFBundleVersion`), install it, run `defaults delete com.domfahey.fsearch SULastCheckTime` and launch it. The update must be offered, install and relaunch. With FSearch in the background, a scheduled check changes the menu-bar icon and shows **Update Available…** instead of a window.

CI does not run the UI tests (hosted runners have no GUI session). Run them locally with `make ui` on a Mac nobody is using.

### 5. Publish the GitHub release

- [ ] Open the draft release CI created for the tag. It should list the DMG, `.sha256`, `.intoto.jsonl`, the SBOM (`fsearch-daemon-vX.Y.Z.cdx.json`) and the SBOM's `.intoto.jsonl`. If using the local fallback, create a draft release for the tag and attach `FSearch-X.Y.Z.dmg` and `FSearch-X.Y.Z.dmg.sha256` (the local fallback makes no attestation or SBOM).
- [ ] Replace the placeholder notes with the version's CHANGELOG section.
- [ ] Publish the release once the appcast is ready (next step).

### 6. Update the appcast

The app requires a signed feed (`SURequireSignedFeed`). Never edit `appcast.xml` by hand. Run `scripts/appcast.sh` so the feed signature, embedded release notes and binary deltas are regenerated together.

- [ ] Keep a local archives folder (for example `release/archives/`, which is git-ignored) holding the previous release DMGs, each with its `.sha256`, alongside the current `appcast.xml`, so Sparkle can generate `.delta` updates against older versions. Keep nothing else there: `scripts/appcast.sh` refuses any other archive.
- [ ] Run `scripts/appcast.sh --dmg <downloaded-dir>/FSearch-X.Y.Z.dmg X.Y.Z release/archives` (using the CI DMG from step 3, with `FSearch-X.Y.Z.dmg.sha256` beside it; pass `-o <gh-pages-dir>/appcast.xml` to write straight into a `gh-pages` checkout). It copies both the DMG and its `.sha256` into `release/archives/`, extracts the `## [X.Y.Z]` section from [CHANGELOG.md](../CHANGELOG.md) into `FSearch-X.Y.Z.md`, embeds those release notes in the signed feed, generates binary `.delta` files against older DMGs in the folder, preserves each retained older release's original download URL, and signs `appcast.xml` using the EdDSA private key in your Keychain.
- [ ] `scripts/appcast.sh` verifies every DMG it will sign before it signs anything with the EdDSA key: the new one and each older `FSearch-<V>.dmg` in the archives folder. Each must match the SHA-256 in its `.sha256` (the file must sit beside the DMG), and pass `gh attestation verify` pinned to the release workflow (`.github/workflows/ci.yml`) and its own tag `v<V>`. It stops if any fails, and needs `gh` signed in. For a local dry run only, `--skip-attestation` skips the attestation check and prints a warning. Never use it for a real release. The script also no longer looks for `generate_appcast` or `sign_update` on `PATH`: set `GENERATE_APPCAST` (and `SIGN_UPDATE`) or run `make build` first.
- [ ] If any `.delta` files were generated, attach them to the GitHub release `vX.Y.Z` alongside `FSearch-X.Y.Z.dmg` and `FSearch-X.Y.Z.dmg.sha256` (they share the same download URL prefix).
- [ ] Copy only `appcast.xml` into the `gh-pages` branch, commit and push `gh-pages`. Do not commit `.dmg` or `.delta` files to `gh-pages`.
- [ ] Check that an older build sees the update. Run the update test from step 4 if you have not.

## Roll back or yank a release

Sparkle never downgrades an install, so the fix for a bad release is a newer one.

1. Remove the bad version's entry from the feed. Delete its DMG (and any `.delta` files for it) from your local archives folder (for example `release/archives/`), re-run `scripts/appcast.sh` against the previous good version to regenerate and re-sign `appcast.xml`, copy only `appcast.xml` into `gh-pages`, and push. New update checks stop offering it.
2. Mark the GitHub release as a pre-release or delete it, and say why in the notes. Do not reuse its version number or build number.
3. Fix the problem and release the next version through this runbook. Installs of the bad version update to it.

## Homebrew cask

A Homebrew cask is planned for after the first release. It will point at the release DMG and its SHA-256, and include a `zap` stanza for the data and log folders. See [To do](todos.md).

## CI release job (environment approval, provenance)

CI release flow. Push a tag only on a commit of `main` (`release-build` refuses any other tag). The release runs as two jobs on separate runners, so no third-party code runs where the signing keys are:

- `release-build` has no environment, no secrets and a read-only token. It builds the daemon with `cargo build --locked` on the pinned Rust toolchain (`RUST_TOOLCHAIN` in `ci.yml`), the Xcode project, the Swift packages (resolved from `Package.resolved` only) and the unsigned archive (`scripts/release.sh --prepare`). It generates the daemon's CycloneDX SBOM with a pinned, checksum-verified `cargo-cyclonedx`, from the pinned commit. Then `scripts/release-handoff.sh pack` puts the archive, its `prepared` stamp and the SBOM in one tar file (artifacts would lose the framework symlinks and file modes). The job uploads that file as the `release-handoff` artifact, kept for 7 days (approve `release-sign` within that, or re-run the workflow), and publishes its SHA-256 as a job output.
- `release-sign` waits for approval of the `release` environment. It builds nothing: it checks out the tag, downloads the handoff, and `scripts/release-handoff.sh unpack` checks it against `release-build`'s SHA-256, the stamp against this commit and its layout (only the expected paths, no symlink leaving its folder), then unpacks it. Only then does the job unlock the signing keychain and run `scripts/release.sh --sign`, which signs, notarizes and packages that archive and builds or fetches nothing. The signing steps run with a fixed shell and `PATH`, after a check that earlier steps did not alter the environment. The archive's contents are signed as they are, so the checks in `scripts/release.sh --sign` are what stand between a tampered build and a signed one.

The "main only" checks live in `ci.yml` itself, so a workflow edited on another branch could drop them. What keeps the signing secrets from such a run is the `release` environment's own settings: deployments only from `v*` tags, a required reviewer, and the tag ruleset on `refs/tags/v*`. Don't loosen them.

`release-sign` then writes a build provenance attestation for the DMG, attests the SBOM against the DMG, and creates a draft GitHub release with the DMG, `.sha256`, the `.intoto.jsonl` attestation bundle, the SBOM and the SBOM's attestation bundle. XcodeGen is installed by `scripts/install-xcodegen.sh` from a pinned, checksum-verified release, and Swift packages resolve from the committed `Package.resolved`; when you bump a dependency or the toolchain, update those pins (and `Package.resolved`) in their own reviewed commit. Check on the downloaded DMG that `shasum -a 256 -c FSearch-<version>.dmg.sha256` and `gh attestation verify FSearch-<version>.dmg -R domfahey/fsearch-app --signer-workflow domfahey/fsearch-app/.github/workflows/ci.yml --source-ref refs/tags/v<version>` pass, then publish the draft.

### Release dry run

Run the release path without signing, on `main` only: `gh workflow run ci.yml --ref main -f dry_run_version=0.0.0-dryrun` (the default version; any version `scripts/release.sh` accepts works). It runs `kit`, `app`, `lint` and `release-build`, then `release-dry-run-check` instead of `release-sign`. That job uses no environment and no secret. It downloads and unpacks the handoff with the same script as `release-sign`, then checks that the archive is where `scripts/release.sh --sign` looks, that the stamp names this commit, that the app's versions match, that `Sparkle.framework`'s symlinks and the executables' modes survived, that the ad-hoc signature still verifies (`codesign --verify --deep --strict`) and that the SBOM is there. `bench` does not run. Since no `v[0-9]*` tag exists before the first release, `release-build` tags `HEAD` `v<version>` in its own checkout for `scripts/release.sh`. That checkout has no push credentials, so the tag goes nowhere. Run it after the real `SUPublicEDKey` is on `main` and before you push the tag: while the key is still the placeholder, `release-build` stops at its "Refuse the placeholder Sparkle key" step, as `scripts/release.sh` would.

## See also

- [Changelog](../CHANGELOG.md)
- [Contributing](../CONTRIBUTING.md)
