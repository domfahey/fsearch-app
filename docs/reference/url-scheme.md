# URL scheme

FSearch for Mac registers the `fsearch://` URL scheme so you can open either your configured search interface (or a specific UI via `ui=`) pre-filled with a query from scripts, Shortcuts, browser bookmarks or other launchers.

## Format

```text
fsearch://search[?q=<query>][&mode=<mode>][&ui=<panel|window>][&case=1][&word=1][&regex=1][&path=1]
```

Only the `search` host is supported (an optional trailing slash, `fsearch://search/`, is also accepted). Scheme, host, parameter names, `mode` values and `ui` values are matched without regard to case.

| Parameter | Values | Default | Meaning |
|---|---|---|---|
| `q` | Percent-encoded query string | Empty | Text to place in the search box. Any [query syntax](query-syntax.md) filter works here. |
| `mode` | `names`, `content`, `symbols` | `names` | Search file names, inside files or symbol definitions. |
| `ui` | `panel`, `window` | Settings preference | Optional override to open the classic floating panel (`panel`) or the Search Window (`window`) regardless of the default set in [Settings](settings.md). |
| `case`, `word`, `regex`, `path` | `0`, `1`, `false`, `true` | `0` | Optional Search Window match toggles (Match Case, Whole Word, Regular Expression, Search in Path). |

## Examples

Open the panel empty:

```sh
open 'fsearch://search'
```

Search file names for PDFs matching `invoice`:

```sh
open 'fsearch://search?q=invoice%20ext%3Apdf'
```

Open the panel pre-scoped to a folder (note the trailing `%20`, which is preserved so you can type right away):

```sh
open 'fsearch://search?q=in%3A~%2FDeveloper%20'
```

Search inside files for `TODO` in Swift files:

```sh
open 'fsearch://search?q=TODO%20ext%3Aswift&mode=content'
```

Find symbol definitions for `SearchModel`:

```sh
open 'fsearch://search?q=SearchModel&mode=symbols'
```

Open a Search Window directly (regardless of the default in Settings):

```sh
open 'fsearch://search?q=invoice%20ext%3Apdf&ui=window'
```

In the Search Window toolbar, click the link button (**Copy Search Link**) to copy a `fsearch://search?...&ui=window` URL that preserves your current query, search mode, match toggles, and active filter chips.

## Encoding notes

- Use standard percent-encoding (`%20` for spaces, `%23` for `#`, `%26` for `&`, `%3D` for `=`).
- `+` stays a literal plus sign rather than becoming a space, so names and regular expressions like `c++` or `re:a+b` keep working.
- If `q`, `mode`, or `ui` appears more than once, the last value wins (every `mode` and `ui` parameter must still be a recognized value). Unknown query parameters and URL fragments are ignored.

## Behavior and safety

- When targeting the launcher panel (either via **Settings → Search interface** or `&ui=panel`), opening a valid `fsearch://search` URL brings up the panel with that query and mode and resets the selection to the top row, replacing any query from the 60-second resume window. If the panel is already open, it stays open and updates in place.
- When targeting the Search Window (either via **Settings → Search interface** or `&ui=window`), FSearch hides the launcher panel if it is open and opens a new Search Window pre-filled with the query and mode.
- A URL never opens, reveals, moves or modifies files on its own — it only fills the search field and shows results.
- A URL cannot trigger an open by accident. After a URL opens the panel, ↵, ⌘↵ and ⌘1 to ⌘9 are ignored for half a second (0.5 s), so a keypress meant for the app you were in does not open the selected row. Arrow keys, typing, Esc and the other keys work at once. Opening the panel with the hotkey or the menu does not start this wait. See [Keyboard shortcuts](keyboard-shortcuts.md#in-the-panel).
- Unrecognized schemes, hosts, extra path segments, credentials, ports, unknown `mode` values, or unknown `ui` values are ignored without opening either interface.
- Line breaks and tabs are replaced with spaces, control characters are removed, and queries are capped at 1000 Unicode scalars without splitting multi-scalar characters.

## See also

- [Query syntax](query-syntax.md)
- [Shortcuts (App Intents)](shortcuts.md)
- [Keyboard shortcuts](keyboard-shortcuts.md)
- [Settings](settings.md)
