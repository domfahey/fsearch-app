# 0014. The `fsearch://` URL scheme opens the panel and never acts

Date: 2026-11-24
Status: Accepted

## Context

Other apps, Shortcuts and scripts want to hand FSearch a query. Any app or web page can open a URL, so a URL scheme is an input from outside the app. The app is a menu-bar extra (`LSUIElement`) with no window to receive the URL, and it runs with Full Disk Access.

## Considered options

- A scheme with action verbs (open, reveal, delete a path). It is powerful, but any page could trigger a file action.
- A scheme that only pre-fills a search. This is the choice below.
- No scheme. Callers would have to drive the UI or use the daemon directly.

## Decision

Register `fsearch` in `App/Resources/Info.plist` (`CFBundleURLTypes`, role Viewer). `SearchURL.parse` in FSearchKit accepts only `fsearch://search`, with an optional `q` and `mode` (`names`, `content` or `symbols`):

- It rejects other schemes and hosts, any path other than empty or `/`, userinfo or a port, and an unknown `mode`. Unknown query items are ignored.
- It turns line breaks and tabs into spaces, drops control characters, and caps the query at 1000 Unicode scalars at a grapheme boundary (`SearchURL.sanitize`).
- `AppDelegate.application(_:open:)` takes the last valid URL and calls `PanelHost.show(app:search:)`. A URL that arrives during cold launch is held until startup finishes. The panel opens with the query and mode filled in, and a visible panel updates in place.

A URL never searches silently and never runs a file action. The person sees the query and chooses what to do. Debug windows are marked `.handlesExternalEvents(matching: [])` so a URL cannot open them.

## Consequences

- A hostile link can at most put text in the search box.
- Callers that want results without the panel use the [Search Files action](0015-app-intents-search-files-action.md) instead.
- The scheme is documented in the [URL scheme reference](../reference/url-scheme.md).
- Adding a host or action later means a new decision, since the "never acts" rule is what makes the scheme safe to expose.

## Amendment

2026-11-26: External opens of the panel are now protected against stray activation keystrokes by `ExternalOpenGuard` (`Packages/FSearchKit/Sources/FSearchKit/PanelKeys.swift`). `PanelController.show(app:search:)` (for `fsearch://` URLs) and `PanelController.showExternally(app:)` (for a second-instance reopen handover) arm a 0.5 s guard window on a monotonic `ContinuousClock`; while the window is active, the panel ignores `↵`, `⌘↵`, and `⌘1–9` so a keystroke intended for another app cannot act on a result row selected by an external open. Opening the panel via the global hotkey or menu bar disarms the guard. The decision above stands.

2026-11-29: `SearchURL.parse` now accepts an optional `ui` query item (`&ui=panel|window`, parsed case-insensitively via `SearchInterface.parseOverride`). Repeated `ui` parameters use last-wins semantics, and any unknown `ui` value rejects the entire URL (`nil`), matching `mode`. `AppState.openSearchURL(_:panel:windows:)` routes incoming links to `search.interface ?? searchInterface`: when targeting `.window` it hides the panel if visible and opens a new Search Window via `SearchWindowManager.shared.openWindow(app:initialQuery:initialMode:)`; when targeting `.panel` it opens the launcher panel via `PanelHost.show(app:search:)` with `ExternalOpenGuard`. `SearchURL.fromSearchWindow(query:mode:options:chips:)` builds shareable `fsearch://search?...&ui=window` links from Search Window state (compiling `names` queries through `SearchWindowQuery.compile` to preserve match toggles and filter chips while preserving inline content syntax and active chips without injecting `limit:1000`). The "never acts" safety invariant stands.
