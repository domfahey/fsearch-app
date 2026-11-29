# Shortcuts (App Intents)

FSearch for Mac provides two actions for Apple Shortcuts and Spotlight: **Search Files** and **Run Saved Search**. Both query the running `fsearch` daemon in the background without opening the launcher panel or Search Window, and return the matching files so you can pass them directly to other Shortcuts actions.

## Search Files action

| Parameter | Values | Default | Meaning |
|---|---|---|---|
| **Query** | Any FSearch query | *(required)* | Words and [query syntax](query-syntax.md) filters (for example `invoice ext:pdf`, `in:~/Developer mtime:<7d`, or `regex:TODO`). |
| **Search In** | **File Names**, **Inside Files**, **Definitions** | **File Names** | Whether to match file and folder names, text inside files, or symbol definitions in code. **Inside Files** and **Definitions** work only after you turn them on in Settings (see [Searching inside files](#searching-inside-files)). |
| **Limit** | `1` to `1000` | `50` | Maximum number of files to return. An explicit `limit:` filter in **Query** overrides this (still capped at 1000). |

## Run Saved Search action

Runs a built-in quick filter preset or any user-saved search created in the Search Window sidebar, preserving its query, search mode, match toggles (`Match Case`, `Whole Word`, `Regex`, `Search in Path`), and filter chips.

| Parameter | Values | Default | Meaning |
|---|---|---|---|
| **Saved Search** | Built-in preset or user saved search | *(required)* | Pick from your saved searches and built-in presets (such as **Recent Code**, **Documents**, **Images**, **Large Files**, or **Downloads**). Fails with an error if the saved search was deleted. |
| **Limit** | `1` to `1000` | `50` | Maximum number of files to return. An explicit `limit:` filter in the saved search overrides this (still capped at 1000). |

### Output

Both actions return a list of **Files** in FSearch's ranked order (deduplicated). You can connect the output straight to built-in Shortcuts actions such as **Open Files**, **Quick Look**, **Reveal File in Finder**, **Filter Files**, **Repeat with Each** or **Run Shell Script**.

## Searching inside files

**Inside Files** and **Definitions** are off for Shortcuts until you turn on **Allow Shortcuts to search inside files** in FSearch's Settings. The setting is off by default. While it is off, both **Search Files** and **Run Saved Search** fail with an error that says where to turn it on whenever they run in **Inside Files** or **Definitions** mode, or when a **File Names** query contains a content filter (`grep:`, `content:`, `regex:`, `sym:` or `symbol:`). **File Names** searches without one always work.

**Why it's off by default:** FSearch has Full Disk Access, and these actions run in the background without showing anything. Any shortcut can run them, including one you imported or one started with the `shortcuts run` command. With content search on, a shortcut could search for text such as `BEGIN RSA PRIVATE KEY` and get back the files that contain it, even in folders the shortcut itself couldn't read. It could also learn what a file says by trying one search after another. Turn the setting on only if you trust every shortcut that uses **Search Files** or **Run Saved Search**.

Removing FSearch's background helper and data in Settings turns the setting off again.

## Spotlight and Siri phrases

- *Search files in FSearch* / *Find files with FSearch* (**Search Files**)
- *Run saved search in FSearch* / *Search saved query with FSearch* (**Run Saved Search**)

## Notes

- **Runs in the background:** **Search Files** does not open the launcher panel or steal focus. If you want to open the interactive launcher pre-filled with a query from Shortcuts, use the **Open URLs** action with the [URL scheme](url-scheme.md) (`fsearch://search?q=…`).
- **Query rules:** Blank queries return an empty list in **File Names** mode; in **Inside Files** or **Definitions** (or with an inline content filter and no text pattern), they return an empty list when content search is allowed, and fail with the opt-in error while **Allow Shortcuts to search inside files** is off. Line breaks and tabs are turned into spaces, control characters are removed, and queries are capped at 1000 Unicode scalars without splitting multi-scalar characters. Accented file names match both composed (NFC) and decomposed (NFD) forms.
- **Returned files:** The action returns the matching files by location. FSearch doesn't load their contents into the result; the action that receives them opens them.
- **Daemon errors:** If the `fsearch` daemon is not running, times out, is still building its initial index, or rejects a filter, the action fails with a plain-English error message (the daemon's own message for rejected filters, or the same short error text recorded in the debug Search Log).

## See also

- [Query syntax](query-syntax.md)
- [URL scheme](url-scheme.md)
- [Keyboard shortcuts](keyboard-shortcuts.md)
