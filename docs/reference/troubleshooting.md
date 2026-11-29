# Troubleshooting

Use this page to match what FSearch for Mac shows you to a cause and a fix. If your symptom is not here, see [Support](../../.github/SUPPORT.md).

For most problems, turn on [debug mode](../how-to/turn-on-debug-mode.md) first. Index Details shows what the daemon is doing.

## "Starting search…" does not go away

The app cannot reach the search daemon. It restarts the daemon it registered itself, up to three times per outage. A daemon you started from the CLI is only re-checked, not restarted.

1. Wait a few seconds. A restarting daemon usually answers soon.
2. Look at the menu-bar icon. If it shows a warning, open the menu and choose **Fix…** to open Index Details.
3. Check **Login Items**: System Settings, General, Login Items & Extensions. FSearch should be on.
4. In Index Details, press **Restart Daemon**, and check `daemon.log` (if using the CLI daemon) or the unified log below (the bundled helper does not write `daemon.log`).
5. If you use the CLI daemon, restart it from the CLI.

## "Indexing your disk… results will appear shortly"

The fsearch daemon is building its first index. Results appear when it finishes, usually within a minute or so. Both the launcher panel and Search Window keep checking by themselves. Searching works as soon as the index is ready.

If it never finishes, open Index Details: while initial indexing is running it shows **Indexing…**; once the initial scan finishes, it switches to the **Index** stats (entries, folders and pending changes), followed by a **Content index** section (files, segments, size and files waiting to be indexed). If it stays stuck on **Indexing…**, check the unified log below or `daemon.log` (when using the CLI daemon).

## The menu-bar icon shows a warning

The icon changes to a magnifying glass with an exclamation mark. Open the menu to read the message.

| Message | What to do |
|---|---|
| The background helper isn't running | Choose **Fix…**, then **Restart Daemon**. |
| The background helper isn't answering | Choose **Fix…**, then **Restart Daemon**. |
| The background helper needs your approval | Choose **Fix…**, then **Open Login Items Settings** and turn FSearch on. See below. |
| Full Disk Access is off, so some files won't be found | See [Grant Full Disk Access](../how-to/grant-full-disk-access.md). This one has no **Fix…** button; the menu offers **Turn On Full Disk Access…** (**Grant Full Disk Access to fsearch…** when using your CLI daemon). If you skipped the Full Disk Access step during onboarding, the menu-bar icon is a quieter magnifying glass in a circle and the menu also offers **Don't Remind Me**. |

## Files in Desktop, Documents, Downloads, Mail or iCloud Drive are missing

macOS hides these folders until you allow Full Disk Access. See [Grant Full Disk Access](../how-to/grant-full-disk-access.md). The "Folders the index lacks (skipped)" list in Index Details shows what was left out.

## The hotkey does nothing

Another app probably owns it. Pick a different shortcut in Settings. See [Change the hotkey](../how-to/change-the-hotkey.md). Meanwhile, use **Search…** in the menu.

## The login item needs approval

macOS asks you to approve background helpers. Open System Settings, General, Login Items & Extensions, and turn FSearch on. The welcome window and Index Details both have an **Open Login Items Settings** button. The app notices when you approve it.

## Opening a line opens the file instead

The file opens without jumping to the line when:

- you left **Open content results in** on **Default app** (opens in the default app);
- the chosen editor is gone, or LaunchServices returns an error when opening with it (falls back to the default app);
- the chosen editor failed FSearch's code-signature check — for example, a copy you re-signed, built from source, or whose resources changed (falls back to the default app and shows "Not opening in *Editor*: its code signature isn't the genuine app's. Opened with the default app." in the panel footer; see [Editor signature check](../how-to/open-results-in-your-editor.md#editor-signature-check));
- the chosen editor is Xcode, or another installed editor whose open-at-line URL scheme is not registered with LaunchServices (opens in that chosen editor, without jumping to the line);
- the result is a file name, not a matching line. Only matching lines open at a line.

See [Open results in your editor](../how-to/open-results-in-your-editor.md). Zed, Sublime Text and BBEdit are not tested on a real install yet.

## A query shows a red error line

The daemon rejected the query, for example an unfinished regular expression or an unknown `type:`. The panel shows the daemon's own message in red under the search field. Fix the query and results resume. See [Query syntax](query-syntax.md).

A filter you are still typing, such as `foo size:` with nothing after the colon, does not search or show an error. The panel keeps the results it has until you finish the value or type a space.

## Other messages in the panel

These are the exact texts the panel shows when a search cannot return results.

| You see | Meaning | What to do |
|---|---|---|
| Starting search… | The app cannot reach the daemon yet and is trying to reconnect or restart it. | See ["Starting search…" does not go away](#starting-search-does-not-go-away). |
| The background helper isn't answering | A search timed out, or the app spent its restarts without reaching the daemon. | See ["Starting search…" does not go away](#starting-search-does-not-go-away) and check Index Details. |
| Indexing your disk… results will appear shortly | The first index is still being built. | Wait. See [Indexing](#indexing-your-disk-results-will-appear-shortly). |
| Unexpected reply from the search daemon: *detail* | The daemon answered with something the app does not understand, for example `reply has no "hits"`. This usually means the app and the daemon are different versions. | Quit and reopen FSearch. If it persists, [report it](../../.github/SUPPORT.md) with the detail text. |
| *The daemon's own message* (in red) | The daemon rejected the query. | Fix the query. |

In the debug-mode Search Log, a failed search is recorded as "Can't reach the search daemon", "The search daemon didn't answer in time", "The search index is still being built", or "The search daemon reported an error" (when the daemon gave no text).

## Nothing shows for a search inside files

- Add text after `grep:`, `regex:` or `sym:`. With nothing after the colon, no search runs.
- Content search needs the daemon's content index. In Index Details, check the content "Waiting to be indexed" count.
- Check that the file is in scope. See [Text inside a file is not found](#text-inside-a-file-is-not-found).

## Text inside a file is not found

Search inside files reads only text and code files up to 1 MB under your home folder. It does not read PDF, Word or Pages files, and it skips folders such as `node_modules`, `.git`, `build`, `dist`, `vendor` and `Library`, and the inside of `.app` bundles. If the file is a different type, too large or in a skipped folder, search finds it by name only. A search that runs out of its 250 ms budget can also return partial results: add a filter such as `ext:` or `in:` to read fewer files. See [What content search covers](query-syntax.md#what-content-search-covers).

## A file that exists is not found

| Check | What to do |
|---|---|
| The file is in Desktop, Documents, Downloads, Mail or iCloud Drive | Turn on Full Disk Access. See [Grant Full Disk Access](../how-to/grant-full-disk-access.md). |
| The name has accented letters | Accented names are found in both Unicode forms. Case folding covers A to Z only, so `É` and `é` may not match. If the name is still not found, search for a part of it without the accented letter. See [Known limitations](limitations.md#case-folding-and-accented-names). |
| The file was only just created | Wait a moment and search again. The daemon watches for changes, and Index Details shows pending changes. |
| The file is on an external drive | The pinned daemon skips `/Volumes` without Full Disk Access and never crosses mount points even with Full Disk Access, so external drives, disk images, and network shares are not indexed. See [Known limitations](limitations.md#external-drives). |
| There are more than 50 matches | Launcher Panel name searches show up to 50 results by default (Search Window shows up to 1,000). Add `limit:` (up to 1,000), or add words or filters to narrow the search. |
| A `!word` is in the query | `!word` drops a file when its name or any parent folder name contains the word. |

## Index Details says "Follower"

In Index Details, **Role** reads **Follower** when another daemon owns the index and writes it. That is normal when the app uses the daemon from the fsearch CLI, or when two daemons share the data folder. A follower serves searches from the index the owner saves, and takes over if the owner stops. You do not need to fix anything unless searches fail. If they do, see [Starting search…](#starting-search-does-not-go-away).

## Data folder safety shows a problem

In Index Details, **Data folder safety** reads **No problems found** when the daemon's data folder (`~/Library/Application Support/FSearch`) looks right. Otherwise it lists what is wrong. The check only reads; it never changes the folder.

| You see | Meaning | What to do |
|---|---|---|
| The data folder is a symbolic link. | The path points somewhere else, so the socket and index may live in a place you did not choose. | Find where it points (`ls -ld` on the folder). Remove the link if you did not make it. |
| The data folder is not a folder. | A file sits where the folder should be. | Move it away and restart the daemon. |
| The data folder belongs to another user. | Someone else owns it, so they could change the socket or index. | Do not use this folder. Fix its owner or remove it. |
| The data folder can be written to by other users. | Group or others have write access. | Remove that access (`chmod go-w`). |
| *name* is a symbolic link. | `socket.lock` or `fsearch.sock` is a link. | Remove the link and restart the daemon. |
| *name* belongs to another user. | Another user owns `socket.lock` or `fsearch.sock`. | Remove the file and restart the daemon. |

Read access for your group or others (a folder mode of 0755) is normal and is not reported. If the folder is a symbolic link or belongs to another user, **Remove Background Helper and Data…** leaves it alone and says so, so it cannot trash the wrong files.

## Index Details shows "Other (unverified)" for Daemon

The **Daemon** row names the program that answers on the socket by its code signature. **FSearch helper (signature verified)** means it is FSearch's own helper. **Other (unverified)** means a different daemon answers, most often the one from the fsearch CLI. FSearch still searches with it, but never restarts or removes it. **Not identified** means the app could not read the program's identity; it then falls back to the pid in `socket.lock`, which any program running as you could write. If you expect FSearch's own helper and see **Other (unverified)**, stop the CLI daemon, then press **Restart Daemon**. See [Index Details says "Follower"](#index-details-says-follower).

## Still stuck

Quit FSearch from the menu and open it again. Then see [Support](../../.github/SUPPORT.md).

## Collecting logs

FSearch writes to the macOS unified log under the subsystem `com.domfahey.fsearch`, in the categories `daemon`, `onboarding`, `actions` and `debug`. To watch it live:

```sh
/usr/bin/log stream --predicate 'subsystem == "com.domfahey.fsearch"' --level debug
```

In Console.app, choose your Mac, then search for `subsystem:com.domfahey.fsearch`. Turn on Action > Include Info Messages to see state changes (routine polls stay quiet).

File paths, queries and file names are never logged in the clear. They show as `<private>` unless private data is enabled for logging on your Mac.

## See also

- [Turn on debug mode](../how-to/turn-on-debug-mode.md)
- [Files and locations](files-and-locations.md)
- [Known limitations](limitations.md)
- [FAQ](faq.md)
