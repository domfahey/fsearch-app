# Roadmap

This page lists what FSearch for Mac may do next. It is a plan, not a promise: items may change, move or be dropped, and none of them have dates.

## v1: launcher panel (unreleased, 0.1.0 is next)

Nothing has been released yet. Version 0.1.0 will be the first release. See the [Changelog](../CHANGELOG.md).

The launcher panel, opened with a shortcut. It searches by name, inside files, and for definitions. It includes the query filters, recent files, the actions menu, and debug mode.

Also in v1:

- App commands in the panel ("settings" opens Settings, "window" opens a Search Window) and the panel's FSearch menu (`⌘/`), plus matching saved-search rows that open in a Search Window.
- `fsearch://` URL scheme ([URL scheme](reference/url-scheme.md)) and the **Search Files** Shortcuts action ([Shortcuts](reference/shortcuts.md)).
- Accessibility support (Reduce Motion, Reduce Transparency, Increase Contrast, VoiceOver labels and traits, keyboard defaults) and localized String Catalogs (8 languages shipped).
- Open FSearch at login.
- An in-app uninstall button. See [Uninstall](uninstall.md).
- Unified logging.
- Report an Issue in the Help menu.

## Next

- Additional community translations beyond the initial 8 shipped languages (English, Japanese, Simplified Chinese, Spanish, French, German, Korean, and Brazilian Portuguese).
- Post-`0.1.0` daemon strategy decision ([ADR 0021](adr/0021-daemon-fork-vs-upstream-strategy.md)) for >1,000-row paging (`offset`/`sort`/`total_hits`), bundled helper `daemon.log` (`--log-file`), `status.version`, and daemon-side socket peer code-signature verification.

## v2: an Everything-style search window

A full window for when the panel isn't enough, modelled on [Everything](https://www.voidtools.com) by voidtools. It sits alongside the panel and uses the same engine ([ADR 0020](adr/0020-everything-style-search-window.md)).

Implemented on `main`:

- One search field over a dense results table that updates as you type, across the whole disk (Names, Inside Files, and Definitions modes), with off-`@MainActor` row formatting and sorting.
- Columns for name, folder, size, kind and date modified. Sort by any column; resize and reorder columns.
- A status bar with the result count (noting when the 1,000-result cap is reached), selection count/size, and search time.
- Toggles for match case, whole word, regex and search-in-path, plus clickable `type:` (including `type:font`), `kind:`, `ext:`, `in:`, `size:` and `mtime:` filter chips.
- Built-in quick filters and user-saved searches (save, rename, delete, cross-window sync) in a toggleable sidebar, matching **Saved Searches** rows in the Classic Panel (opening directly in a Search Window), plus **Run Saved Search** integration in Apple Shortcuts.
- Keyboard first: the same actions as the panel (`⌘C` Copy Path(s) table-focused, `⌘⇧C` Copy File(s), `⌘Y` Quick Look with selection follow, `⌘⌫` Trash), multi-select, context menu (with **Open With** and non-toggle **Quick Look**), and drag out.
- A toggleable Quick Look preview pane (100 ms `QLPreviewView` debounce and clean teardown) and inside-file results with the matching line.
- More than one independent search window open at a time (`⌘N`), plus **Copy Search Link** (`SearchURL.fromSearchWindow`).
- **Search interface** switcher in Settings (choose Classic Panel or Search Window as the default UI, with `ui=panel` / `ui=window` URL override in `fsearch://search`).

Still planned once the daemon adds server-side `offset` paging and sorting ([ADR 0021](adr/0021-daemon-fork-vs-upstream-strategy.md)): scrolling past the 1,000-result cap across arbitrarily large result sets (`SearchWindowQuery.PageRequest` already reserves the `offset`/`limit`/`sort` contract).

## Later

- Maybe a Raycast extension that uses the same fsearch daemon.

## Upstream fsearch changes

FSearch for Mac depends on the [fsearch](https://github.com/noahdunnagan/fsearch) daemon. The app needs these changes upstream:

- A version in the daemon's status, so the app can detect a mismatched daemon.
- Agent ownership, so the app's helper can take over from a stray daemon.
- A daemon-wide query log, so the debug log can cover searches from every client.

## See also

- [Changelog](../CHANGELOG.md)
- [Contributing](../CONTRIBUTING.md)
- [Architecture](architecture.md)
