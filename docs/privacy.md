# Privacy

FSearch for Mac is built to keep your files and searches on your Mac.

## What is indexed

The fsearch daemon builds an index of your files. The index has file names. For content search, the daemon also reads the text inside files so it can find matches in them.

The daemon can only index what macOS lets it read. See [Full Disk Access](#full-disk-access) below.

## Where it lives

- **The index and the daemon's files** are in `~/Library/Application Support/FSearch`. This folder is the daemon's data folder. It holds the index, the socket the app talks to, and (when using a separately installed fsearch CLI daemon) `daemon.log`. The app's bundled background helper does not write `daemon.log`.
- **The app's settings** are stored in macOS preferences (UserDefaults) for the app. They include your shortcut, your editor choice, debug mode, and onboarding progress.
- **Recent files** are the paths of the last files you opened from the launcher panel or Search Window. FSearch stores paths only, not file contents. It keeps up to 16 and shows up to 8 in the empty panel.
- **The debug search log** is in `~/Library/Logs/FSearch/searches.jsonl`. See below.

## Debug search log

Debug mode is off by default. It is turned on in Settings, or with Turn On Debug Mode in the menu bar (⌥⌘D, which works while the menu-bar menu is open).

While debug mode is on, FSearch writes one line for each search it runs in the launcher panel or Search Window (including searches opened via `fsearch://search`). Each line has the time, the query, the search mode, the number of results, the timings, and any error message. Your search text is in the log.

- The log shows the newest 10,000 searches (and compacts the file back down to 10,000 lines whenever it reaches 20,000). Older ones are dropped.
- Entries expire after 7 days. Older entries are dropped from the list and removed from the file, checked when a search is logged (at most once an hour).
- It only records searches made in the launcher panel and Search Window. It does not record searches from the fsearch CLI, background Shortcuts (**Search Files** or **Run Saved Search**) runs, or other apps.
- Turning debug mode off deletes the log.
- **Export…**, in the Search Log window, writes the logged queries to a `.jsonl` file that you choose. Nothing is sent anywhere by exporting.
- Clear Log, in the Search Log window, empties it at any time.
- The log folder is readable only by your account (mode 0700), the file is private to you (0600), and both are left out of Time Machine backups. When the file is rewritten (to drop old entries or trim it to 10,000), the temporary copy is created with mode 0600 from the start, so its contents are never readable by others.

## Shortcuts and searching inside files

The **Search Files** and **Run Saved Search** actions in Apple Shortcuts run in the background with the Full Disk Access you gave FSearch. Searching inside files or for definitions from Shortcuts is therefore off by default. It works only after you turn on **Allow Shortcuts to search inside files** in Settings. File-name searches without inline content filters (`grep:`, `content:`, `regex:`, `sym:`, `symbol:`) always work. With it on, any shortcut on your Mac, including an imported one, could find files by what they contain, even in folders it cannot open itself. See [Shortcuts](reference/shortcuts.md#searching-inside-files).

## Unified logging and Privacy Manifest

- The app writes operational events to the macOS unified log (`os.Logger`, subsystem `com.domfahey.fsearch`). Queries are never logged, and file paths and error details are marked `private`. See [Collecting logs](reference/troubleshooting.md#collecting-logs).
- `FSearch.app` includes a Privacy Manifest (`PrivacyInfo.xcprivacy`) declaring no tracking, no collected data types, and only two required-reason API categories: UserDefaults (`CA92.1`, the app's own preferences) and file timestamps (`C617.1`, reading modification times of its own helper binary and log/skipped files, and status-change times of the chosen editor bundle for code-signature caching).
- **Report an Issue…** (or **Send Feedback**) opens a pre-filled GitHub issue form in your browser. The page address already contains non-private diagnostics (app version/build, macOS version, chip, and daemon install/state), so GitHub receives those when the page opens. It never contains paths or queries. Nothing more is sent unless you submit the form.

## Known limitations

The index and the daemon's socket live in your account's data folder and are not encrypted. Other programs running as your macOS user may be able to read the index files or reach the daemon, which holds any Full Disk Access you granted. Programs running as other users cannot. FSearch does not add its own protection on top of macOS file permissions here. This is tracked with the upstream fsearch project, and these notes will be updated when it is addressed. If this matters to you, skip Full Disk Access, keep the Mac's accounts separate, and remove the index with the steps in [uninstall.md](uninstall.md) when you no longer need it.

## Nothing leaves your Mac

- The app has no telemetry and no analytics.
- The app does not send your files, file names, searches or logs anywhere.
- Links you click open github.com in your browser. These include the Help menu pages (**FSearch Help**, **Keyboard Shortcuts**, **Query Syntax**, **Changelog**, **Privacy**, **GitHub**, and **Discussions**), the FSearch menu's **Manual**, **Keyboard Shortcuts**, **Changelog**, **GitHub** and **Discussions**, **Send Feedback** and **Report an Issue…** (see above). The About window's credits link to the fsearch, KeyboardShortcuts, Sparkle, Raycast and Everything websites. GitHub sees the request like any other website visit.
- The app's dependencies are KeyboardShortcuts (the shortcut) and Sparkle (updates). Neither one sends your data.
- The only network request the app makes is the update check, and only once a real Sparkle public key (`SUPublicEDKey`) is configured in `Info.plist` (outside test mode). Sparkle then reads the update feed at `https://domfahey.github.io/fsearch-app/appcast.xml` and downloads signed updates.

## Full Disk Access

macOS hides some folders, such as Desktop, Documents, Downloads, Mail, Messages and iCloud Drive, from apps that do not have Full Disk Access.

FSearch asks for Full Disk Access so the search daemon can index those folders too. The index stays on your Mac. You can skip this step. Search still works, but it will not find files in those protected folders. The daemon is the process that reads your files, so the permission belongs to the daemon.

FSearch opens files and editors through macOS (LaunchServices), never by starting them as its own child processes, so the apps you open from FSearch don't run with its Full Disk Access.

You can remove the permission at any time in System Settings, under Privacy & Security, then Full Disk Access.

## Deleting your data

To remove the app, its background helper, its index, and its logs, follow [docs/uninstall.md](uninstall.md).

## Questions

For privacy questions, open an issue on the [GitHub repository](https://github.com/domfahey/fsearch-app/issues). For security problems, see [Security](../.github/SECURITY.md).
