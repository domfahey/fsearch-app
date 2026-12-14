import AppKit
import FSearchKit
import Foundation
import Quartz
import SwiftUI
import Testing

@testable import FSearch

extension AppTests {
    @Suite @MainActor
    struct SearchWindowTests {
        @Test func actionsHandleMultiSelectLaunchablesMissingFilesAndTrash() async {
            let env = TestEnv()
            defer { env.tearDown() }
            let docPath = env.file("notes.txt", "hello")
            let appPath = env.file("Tool.app", "x")
            let missingPath = env.dir.appendingPathComponent("gone.txt").path
            env.workspace.missing.insert(missingPath)

            let docRow = SearchWindowRow(item: .file(Wire.hit(docPath)))
            let appRow = SearchWindowRow(item: .file(Hit(path: appPath, kind: "dir", size: 0, mtime: 0, score: 1)))
            let missingRow = SearchWindowRow(item: .file(Wire.hit(missingPath)))
            var errors: [String] = []
            let onError: @MainActor (String) -> Void = { errors.append($0) }

            // Empty selections are no-ops.
            SearchWindowActions.openSelected([], app: env.app, onError: onError)
            let revEmpty = SearchWindowActions.revealSelected([], onError: onError)
            #expect(!revEmpty)
            SearchWindowActions.copyPaths([])
            let copyEmpty = SearchWindowActions.copyFiles([], onError: onError)
            #expect(!copyEmpty)
            SearchWindowActions.openTerminal([], onError: onError)
            let qlEmpty = SearchWindowActions.toggleQuickLook([], onError: onError)
            #expect(!qlEmpty)
            var refreshes = 0
            await SearchWindowActions.trashSelected([], app: env.app, onError: onError) { refreshes += 1 }
            #expect(refreshes == 0 && errors.isEmpty)

            // Open selected: doc opens & becomes recent; .app reveals instead of launching by default.
            SearchWindowActions.openSelected([docRow, appRow], app: env.app, onError: onError)
            #expect(env.workspace.opened == [URL(fileURLWithPath: docPath)])
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: appPath)]])
            #expect(env.app.recents.paths.contains(docPath))

            // Explicit Open launches .app directly and records it in Recents.
            SearchWindowActions.openSelected([appRow], app: env.app, respectLaunchableReveal: false, onError: onError)
            #expect(env.workspace.opened == [URL(fileURLWithPath: docPath), URL(fileURLWithPath: appPath)])
            #expect(env.app.recents.paths.contains(appPath))

            // Multiple content-match rows for the same file deduplicate before path-level operations.
            let line1 = SearchWindowRow(item: .line(path: docPath, match: Match(line: 1, text: "hello")))
            let line2 = SearchWindowRow(item: .line(path: docPath, match: Match(line: 2, text: "hello again")))
            SearchWindowActions.copyPaths([line1, line2, appRow])
            #expect(env.pasteboard.string(forType: .string) == "\(docPath)\n\(appPath)")
            let revDedup = SearchWindowActions.revealSelected([line1, line2], onError: onError)
            #expect(revDedup)
            #expect(env.workspace.revealed.last == [URL(fileURLWithPath: docPath)])
            let copyDedup = SearchWindowActions.copyFiles([line1, line2], onError: onError)
            #expect(copyDedup)
            #expect((env.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) == [URL(fileURLWithPath: docPath)])

            // Reveal selected batches existing URLs and reports missing once.
            let revMixed = SearchWindowActions.revealSelected([docRow, missingRow], onError: onError)
            #expect(revMixed)
            #expect(env.workspace.revealed.last == [URL(fileURLWithPath: docPath)])
            #expect(errors.count == 1)
            let revMissing = SearchWindowActions.revealSelected([missingRow], onError: onError)
            #expect(!revMissing)

            // Copy paths joins with newlines.
            SearchWindowActions.copyPaths([docRow, appRow])
            #expect(env.pasteboard.string(forType: .string) == "\(docPath)\n\(appPath)")

            // Copy files puts existing URLs on pasteboard and reports missing.
            errors = []
            let copyMixed = SearchWindowActions.copyFiles([docRow, missingRow], onError: onError)
            #expect(copyMixed)
            #expect(errors.count == 1)
            let copyMissing = SearchWindowActions.copyFiles([missingRow], onError: onError)
            #expect(!copyMissing)

            // Open Terminal and Quick Look act on first row.
            env.workspace.apps["com.apple.Terminal"] = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            SearchWindowActions.openTerminal([docRow], onError: onError)
            #expect(env.workspace.openedWith.count == 1)
            let qlOK = SearchWindowActions.toggleQuickLook([docRow], onError: onError)
            #expect(qlOK)
            QuickLookSource.shared.close()

            // Trash deduplicates multiple rows pointing at the same file and triggers refresh once without error.
            errors = []
            await SearchWindowActions.trashSelected([line1, line2], app: env.app, onError: onError) { refreshes += 1 }
            #expect(env.workspace.trashed == [URL(fileURLWithPath: docPath)])
            #expect(errors.isEmpty)
            #expect(refreshes == 1)

            struct Boom: Error {}
            env.workspace.trashError = Boom()
            let beforeErrors = errors.count
            await SearchWindowActions.trashSelected([appRow], app: env.app, onError: onError) { refreshes += 1 }
            #expect(errors.count == beforeErrors + 1)
            #expect(refreshes == 1)
        }

        @Test func comparatorOrdersRowsAndMapsSortDirections() {
            let a = SearchWindowRow(item: .file(Hit(path: "/p/a.txt", kind: "file", size: 10, mtime: 100, score: 1)))
            let b = SearchWindowRow(item: .file(Hit(path: "/p/b.txt", kind: "file", size: 20, mtime: 200, score: 2)))
            let fwd = SearchWindowComparator(.name, order: .forward)
            let rev = SearchWindowComparator(.name, order: .reverse)
            #expect(fwd.compare(a, b) == .orderedAscending)
            #expect(fwd.compare(b, a) == .orderedDescending)
            #expect(fwd.compare(a, a) == .orderedSame)
            #expect(rev.compare(a, b) == .orderedDescending)
            #expect(SearchWindowComparator.from(SearchWindowSort(column: .size, direction: .ascending)).first?.order == .forward)
            #expect(SearchWindowComparator.from(SearchWindowSort(column: .size, direction: .descending)).first?.order == .reverse)
        }

        @Test func managerOpensMultipleIndependentWindowsAndCleansUpOnClose() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let mgr = SearchWindowManager()
            defer { mgr.closeAll() }

            #expect(SearchWindowManager.windowTitle(for: "  ") == "FSearch")
            #expect(SearchWindowManager.windowTitle(for: "hello") == "FSearch — hello")

            // Default open seams (names + non-default mode) work inertly in unit tests.
            SearchWindowManager.open(env.app, "seam")
            SearchWindowManager.openWithMode(env.app, "body", .content)
            #expect(SearchWindowManager.shared.openCount == 2)
            SearchWindowManager.shared.closeAll()
            #expect(SearchWindowManager.shared.openCount == 0)

            let id1 = mgr.openWindow(app: env.app, initialQuery: "alpha", inert: true)
            let id2 = mgr.openWindow(app: env.app, initialQuery: "beta", initialMode: .content, inert: true)
            #expect(mgr.openCount == 2)
            #expect(mgr.windows[id1]?.title == "FSearch — alpha")
            #expect(mgr.windows[id2]?.title == "FSearch — beta")
            #expect(mgr.windows[id1]?.canBecomeKey == false)
            #expect(mgr.windows[id2]?.canBecomeMain == false)
            let browserWin = try #require(mgr.windows[id1])
            #expect(browserWin.acceptsPreviewPanelControl(nil))
            if let qlPanel = QLPreviewPanel.shared() {
                browserWin.beginPreviewPanelControl(qlPanel)
                #expect(qlPanel.dataSource === QuickLookSource.shared)
                browserWin.endPreviewPanelControl(qlPanel)
                #expect(qlPanel.dataSource == nil)
            }

            // Clicking New Search Window inside an open window opens a third independent window.
            let win1 = try #require(mgr.windows[id1])
            let newBtn = try #require(await axWait(id: "searchWindowNew", in: win1))
            newBtn.press()
            #expect(await eventually { mgr.openCount == 3 })

            // Real CGEvent ⌥⌘P toggles the rendered SearchPreviewPane off and back on via SearchBrowserWindow.performKeyEquivalent.
            #expect(await axWait(id: "searchWindowPreviewPane", in: win1) != nil)
            let cgOptCmdP = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true))
            cgOptCmdP.flags = [.maskCommand, .maskAlternate]
            let realOptCmdP = try #require(NSEvent(cgEvent: cgOptCmdP))
            #expect(NSApp.mainMenu?.performKeyEquivalent(with: realOptCmdP) != true)
            #expect(win1.performKeyEquivalent(with: realOptCmdP))
            #expect(await eventually { axNode(id: "searchWindowPreviewPane", in: win1) == nil })
            #expect(win1.performKeyEquivalent(with: realOptCmdP))
            #expect(await axWait(id: "searchWindowPreviewPane", in: win1) != nil)

            mgr.closeWindow(id: id1)
            #expect(mgr.openCount == 2)
            mgr.closeAll()
            #expect(mgr.openCount == 0)
        }

        @Test func panelMenuAndAppCommandOpenSearchWindowThroughSeam() {
            let env = TestEnv()
            defer { env.tearDown() }
            var openedQueries: [String] = []
            let savedOpen = SearchWindowManager.open
            SearchWindowManager.open = { _, q in openedQueries.append(q) }
            defer { SearchWindowManager.open = savedOpen }

            env.app.search.query = "invoice"
            AppMenuActions.run(.searchWindow, app: env.app)
            #expect(openedQueries == ["invoice"])
            #expect(env.panel.hides == 1)

            let pc = PanelController()
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            pc.run(.searchWindow)
            #expect(openedQueries == ["invoice", ""])
        }

        @Test func appStateWindowModelLogsInDebugModeAndRecoversAfterDisconnect() async {
            let env = TestEnv()
            defer { env.tearDown() }
            env.daemon.onSearch = { _ in SearchReply(tookUs: 250, hits: [Wire.hit("/p/doc.md")]) }
            env.app.debugMode = true
            let model = env.app.makeSearchWindowModel()
            model.query = "doc"
            await model.refresh()
            env.app.log.flush()
            #expect(env.app.log.entries().last?.query == "doc")
            #expect(model.rows.count == 1)

            // Disconnected search triggers daemon recovery and refreshes the originating window model once (coalesced).
            final class Counter: @unchecked Sendable { var n = 0 }
            let attempts = Counter()
            env.daemon.onSearch = { _ in
                attempts.n += 1
                if attempts.n <= 2 { throw DaemonError.disconnected }
                return SearchReply(tookUs: 120, hits: [Wire.hit("/p/recovered.md")])
            }
            model.query = "recovered"
            await model.refresh()
            // Simulate a second disconnect from the same window while recovery is in flight: coalesces by identity.
            env.app.searchSettled(
                .failed(.disconnected), recoveryKey: ObjectIdentifier(model), refreshOnRecovery: { await model.refresh() })
            #expect(await eventually { model.phase == .results && model.rows.map(\.rawName) == ["recovered.md"] })
            #expect(attempts.n <= 3)
        }

        @Test func disconnectedWindowSearchRefreshesAfterExternalRestart() async {
            let started = AsyncGate(), gate = AsyncGate()
            let h = FakeHelper(.enabled)
            h.onUnregister = {
                started.release()
                await gate.wait()
            }
            let d = StubDaemon()
            d.onPing = { _ in false }
            d.onSearch = { _ in throw DaemonError.disconnected }
            let env = TestEnv(helper: h, daemon: d)
            defer {
                gate.release()
                env.tearDown()
            }
            let externalRestart = Task { await env.app.daemon.restart() }
            await started.wait()
            #expect(env.app.daemon.isRestarting)

            let model = env.app.makeSearchWindowModel()
            model.query = "report"
            await model.refresh()
            #expect(model.phase == .failed(.disconnected))
            #expect(env.app.status.restartBudget.used == 0)

            d.onSearch = { _ in SearchReply(tookUs: 100, hits: [Wire.hit("/p/report.pdf")]) }
            gate.release()
            await externalRestart.value

            #expect(await eventually { model.phase == .results && model.rows.map(\.rawName) == ["report.pdf"] })
            #expect(h.unregistered == 1)
            #expect(env.app.status.restartBudget.used == 0)
        }

        @Test func rowShortcutsDisableWhileEditingTextOrPopovers() {
            #expect(SearchWindowView.rowShortcutsEnabled(searchFocused: false, popoverOpen: false, hasSelection: true, tableFocused: true))
            #expect(!SearchWindowView.rowShortcutsEnabled(searchFocused: true, popoverOpen: false, hasSelection: true, tableFocused: true))
            #expect(!SearchWindowView.rowShortcutsEnabled(searchFocused: false, popoverOpen: true, hasSelection: true, tableFocused: true))
            #expect(
                !SearchWindowView.rowShortcutsEnabled(searchFocused: false, popoverOpen: false, hasSelection: false, tableFocused: true))
            #expect(
                !SearchWindowView.rowShortcutsEnabled(searchFocused: false, popoverOpen: false, hasSelection: true, tableFocused: false))

            // First-responder classification: NSTableView & child views allow row shortcuts; NSTextView / NSButton / nil do not.
            let table = NSTableView()
            let child = NSView()
            table.addSubview(child)
            #expect(SearchWindowView.firstResponderAllowsRowShortcuts(table))
            #expect(SearchWindowView.firstResponderAllowsRowShortcuts(child))
            #expect(!SearchWindowView.firstResponderAllowsRowShortcuts(NSTextView()))
            #expect(!SearchWindowView.firstResponderAllowsRowShortcuts(NSButton()))
            #expect(!SearchWindowView.firstResponderAllowsRowShortcuts(NSSegmentedControl()))
            #expect(!SearchWindowView.firstResponderAllowsRowShortcuts(NSView()))
            #expect(!SearchWindowView.firstResponderAllowsRowShortcuts(nil))
        }

        @Test func savedSearchesSynchronizeAcrossOpenWindows() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let saved = SavedSearch(name: "Shared Filter", query: "shared")
            _ = env.app.savedSearches.add(saved)

            let view1 = SearchWindowView(model: env.app.makeSearchWindowModel(), savedStore: env.app.savedSearches)
                .environmentObject(env.app)
            let view2 = SearchWindowView(model: env.app.makeSearchWindowModel(), savedStore: env.app.savedSearches)
                .environmentObject(env.app)
            let w1 = await render(view1, size: NSSize(width: 900, height: 500))
            let w2 = await render(view2, size: NSSize(width: 900, height: 500))
            defer {
                w1.close()
                w2.close()
            }

            #expect(await axWait("Shared Filter", in: w1) != nil)
            #expect(await axWait("Shared Filter", in: w2) != nil)

            // Deleting in window 1 removes it from window 2's sidebar too.
            try #require(await axWait("Delete Shared Filter", in: w1)).press()
            #expect(await eventually { axNode("Shared Filter", in: w2) == nil })
        }

        @Test func previewPaneRendersEmptySingleLineAndMultiSelectionStates() async throws {
            var opens = 0, reveals = 0, copies = 0
            let empty = await render(
                SearchPreviewPane(selected: [], onOpen: { opens += 1 }, onReveal: { reveals += 1 }, onCopyPath: { copies += 1 }),
                size: NSSize(width: 300, height: 420))
            defer { empty.close() }
            #expect(await axWait("Select a file to preview", in: empty) != nil)

            let lineRow = SearchWindowRow(item: .line(path: "/tmp/demo.swift", match: Match(line: 12, text: "struct Demo {}")))
            let single = await render(
                SearchPreviewPane(selected: [lineRow], onOpen: { opens += 1 }, onReveal: { reveals += 1 }, onCopyPath: { copies += 1 }),
                size: NSSize(width: 300, height: 420))
            defer { single.close() }
            let openBtn = try #require(await axWait("Open", in: single))
            openBtn.press()
            try #require(axNode("Reveal", in: single)).press()
            try #require(axNode("Copy Path", in: single)).press()
            #expect(opens == 1 && reveals == 1 && copies == 1)

            let r1 = SearchWindowRow(item: .file(Hit(path: "/tmp/a.txt", kind: "file", size: 100, mtime: 1000, score: 1)))
            let r2 = SearchWindowRow(item: .file(Hit(path: "/tmp/b.txt", kind: "file", size: 200, mtime: 2000, score: 1)))
            let multi = await render(
                SearchPreviewPane(selected: [r1, r2], onOpen: { opens += 1 }, onReveal: { reveals += 1 }, onCopyPath: { copies += 1 }),
                size: NSSize(width: 300, height: 420))
            defer { multi.close() }
            #expect(await axWait("Multiple items selected", in: multi) != nil)
        }

        @Test func helperSubviewsPopoversAndContextMenuRenderAndAct() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let path = env.file("hello.swift", "let hello = 1")
            let lineRow = SearchWindowRow(item: .line(path: path, match: Match(line: 1, text: "let hello = 1")))
            let fileRow = SearchWindowRow(item: .file(Hit(path: path, kind: "file", size: 13, mtime: 1000, score: 10)))

            // SearchWindowNameCell renders both file and content-match rows.
            let cells = await render(
                VStack(alignment: .leading) {
                    SearchWindowNameCell(row: fileRow)
                    SearchWindowNameCell(row: lineRow)
                }, size: NSSize(width: 260, height: 80))
            defer { cells.close() }
            #expect(await axWait("1 · let hello = 1", in: cells) != nil)

            // SearchWindowInputPopover renders and invokes onSubmit.
            var submitted = 0
            let popover = await render(
                SearchWindowInputPopover(
                    heading: "Save Search", placeholder: "Name", actionTitle: "Save",
                    text: .constant("Notes"), onSubmit: { submitted += 1 }),
                size: NSSize(width: 240, height: 110))
            defer { popover.close() }
            try #require(await axWait("Save", in: popover)).press()
            #expect(submitted == 1)

            // SearchWindowContextMenu buttons route through SearchWindowActions; explicit Open launches .app items.
            let appPath = env.file("LaunchMe.app", "x")
            let appRow = SearchWindowRow(item: .file(Hit(path: appPath, kind: "dir", size: 0, mtime: 0, score: 5)))
            let launchMenuView = await render(
                VStack { SearchWindowContextMenu(rows: [appRow], app: env.app, onError: { _ in }, refresh: {}) },
                size: NSSize(width: 220, height: 220))
            defer { launchMenuView.close() }
            try #require(await axWait("Open", in: launchMenuView)).press()
            #expect(env.workspace.opened == [URL(fileURLWithPath: appPath)])
            #expect(env.workspace.revealed.isEmpty)

            env.workspace.apps["com.apple.Terminal"] = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            var refreshes = 0
            let menuView = await render(
                VStack {
                    SearchWindowContextMenu(
                        rows: [fileRow], app: env.app, onError: { _ in },
                        refresh: { refreshes += 1 })
                }, size: NSSize(width: 220, height: 280))
            defer { menuView.close() }
            try #require(await axWait("Open", in: menuView)).press()
            try #require(axNode("Reveal in Finder", in: menuView)).press()
            try #require(axNode("Quick Look", in: menuView)).press()
            QuickLookSource.shared.close()
            try #require(axNode("Copy Path", in: menuView)).press()
            try #require(axNode("Copy File", in: menuView)).press()
            try #require(axNode("Open Folder in Terminal", in: menuView)).press()
            try #require(axNode("Move to Trash", in: menuView)).press()
            #expect(await eventually { refreshes == 1 })
            #expect(env.workspace.opened == [URL(fileURLWithPath: appPath), URL(fileURLWithPath: path)])
            #expect(env.workspace.trashed == [URL(fileURLWithPath: path)])

            // pickFolder respects override and returns nil under inert mode.
            #expect(SearchWindowView.pickFolder(override: { "/tmp/x" }, inert: true) == "/tmp/x")
            #expect(SearchWindowView.pickFolder(override: nil, inert: true) == nil)
        }

        @Test func searchWindowViewRendersAndDrivesTogglesFiltersAndSavedSearches() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let fileA = env.file("alpha.swift", "let x = 1")
            let fileB = env.file("beta.md", "# notes")
            env.daemon.onSearch = { _ in
                SearchReply(
                    tookUs: 420,
                    hits: [
                        Hit(path: fileA, kind: "file", size: 1200, mtime: 1_700_000_000, score: 90),
                        Hit(path: fileB, kind: "file", size: 500, mtime: 1_700_000_100, score: 80),
                    ])
            }
            let model = env.app.makeSearchWindowModel()
            model.query = "alpha"
            await model.refresh()
            _ = env.app.savedSearches.add(
                SavedSearch(name: "My Swift", query: "alpha", chips: [SearchFilterChip(kind: .ext, value: "swift")]))

            var newWindowCount = 0
            var titles: [String] = []
            let view = SearchWindowView(
                model: model,
                savedStore: env.app.savedSearches,
                onNewWindow: { newWindowCount += 1 },
                onTitleChange: { titles.append($0) },
                selection: [fileA],
                windowError: "Sample error",
                pickFolderOverride: { env.dir.path }
            ).environmentObject(env.app)

            let w = await render(view, size: NSSize(width: 1040, height: 640))
            defer { w.close() }
            #expect(await axWait(id: "searchWindowField", in: w) != nil)
            #expect(await axWait(id: "searchWindowError", in: w) != nil)
            #expect(await axWait(id: "searchWindowSelectionSummary", in: w) != nil)
            #expect(await axWait(id: "searchWindowTiming", in: w) != nil)

            // Toggle match case, whole word, regex, search in path.
            try #require(axNode(id: "toggleMatchCase", in: w)).press()
            try #require(axNode(id: "toggleWholeWord", in: w)).press()
            try #require(axNode(id: "toggleRegex", in: w)).press()
            try #require(axNode(id: "toggleSearchInPath", in: w)).press()
            #expect(
                await eventually { model.options == SearchMatchOptions(matchCase: true, wholeWord: true, regex: true, searchInPath: true) })

            // Clear Filters resets match options and chips.
            try #require(await axWait(id: "searchWindowClearFilters", in: w)).press()
            #expect(await eventually { !model.options.hasAnyOption })

            // Apply saved search from sidebar (loads 2 rows + ext:swift chip).
            model.query = ""
            try #require(await axWait("My Swift", in: w)).press()
            #expect(await eventually { model.query == "alpha" && model.rows.count == 2 })
            #expect(titles.contains("alpha"))
            #expect(await axWait(id: "chip-ext:swift", in: w) != nil)

            // Remove active chip via its X button, and clear search field.
            try #require(await axWait("Remove ext:swift", in: w)).press()
            #expect(await eventually { model.chips.isEmpty })
            try #require(await axWait("Clear search", in: w)).press()
            #expect(await eventually { model.query.isEmpty })

            // Apply built-in Quick Filter preset.
            try #require(await axWait("Recent Code", in: w)).press()
            #expect(await eventually { model.chips.contains { $0.id == "type:code" } })

            // Delete saved search from sidebar.
            #expect(await axWait("Delete My Swift", in: w) != nil)
            #expect(await axPress("Delete My Swift", in: w) { env.app.savedSearches.load().isEmpty })

            // Toggle sidebar, preview pane, and trigger New Search Window button.
            try #require(axNode(id: "searchWindowToggleSidebar", in: w)).press()
            try #require(axNode(id: "searchWindowTogglePreview", in: w)).press()
            try #require(axNode(id: "searchWindowNew", in: w)).press()
            #expect(newWindowCount == 1)

            // Also render empty results, indexing, and error states cleanly.
            model.clearFilters()
            env.daemon.onSearch = { _ in SearchReply(tookUs: 50, hits: []) }
            model.query = "nomatch"
            await model.refresh()
            #expect(await axWait("No matching files", in: w) != nil)

            env.daemon.onSearch = { _ in throw DaemonError.indexing("building") }
            model.query = "idx"
            await model.refresh()
            #expect(await axWait("Indexing your disk… results will appear shortly", in: w) != nil)

            env.daemon.onSearch = { _ in throw DaemonError.disconnected }
            model.query = "disc"
            await model.refresh()
            #expect(await eventually { model.phase == .failed(.disconnected) })

            // In Definitions mode, regex/case/word match toggles are disabled because sym: ignores them.
            model.mode = .symbols
            #expect(await eventually { axNode(id: "toggleMatchCase", in: w)?.isEnabled == false })
            #expect(axNode(id: "toggleWholeWord", in: w)?.isEnabled == false)
            #expect(axNode(id: "toggleRegex", in: w)?.isEnabled == false)
            #expect(axNode(id: "toggleSearchInPath", in: w)?.isEnabled == false)
        }

        @Test func indexingWindowRetriesAutomaticallyUntilResultsArrive() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            final class Counter: @unchecked Sendable { var searches = 0 }
            let counter = Counter()
            env.daemon.onSearch = { _ in
                counter.searches += 1
                if counter.searches == 1 { throw DaemonError.indexing("building") }
                return SearchReply(tookUs: 110, hits: [Wire.hit("/p/indexed.md")])
            }
            let model = env.app.makeSearchWindowModel()
            model.query = "indexed"
            await model.refresh()
            #expect(model.phase == .indexing)

            let view = SearchWindowView(
                model: model, savedStore: env.app.savedSearches,
                indexingPollInterval: .milliseconds(10)
            ).environmentObject(env.app)
            let w = await render(view, size: NSSize(width: 900, height: 500))
            defer { w.close() }
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: w)

            #expect(await eventually { model.phase == .results && model.rows.map(\.rawName) == ["indexed.md"] })
            #expect(counter.searches >= 2)
        }

        @Test func searchInterfaceRoutesShortcutReopenURLsMenuAndPreviewShortcut() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let mgr = SearchWindowManager()
            defer { mgr.closeAll() }

            // Default is classic panel.
            #expect(env.app.searchInterface == .panel)
            env.app.togglePrimarySearch(panel: env.panel, windows: mgr)
            #expect(env.panel.shows == 1 && mgr.openCount == 0)
            env.app.togglePrimarySearch(panel: env.panel, windows: mgr)
            #expect(env.panel.hides == 1)
            env.app.reopenPrimarySearch(panel: env.panel, windows: mgr)
            #expect(env.panel.externalShows == 1)

            // URL override &ui=window opens a Search Window even when panel is default, hiding the panel and restoring options.
            let urlOpts = SearchMatchOptions(matchCase: true, wholeWord: true, regex: false, searchInPath: true)
            env.app.openSearchURL(
                SearchURL(query: "budget", mode: .content, interface: .window, options: urlOpts),
                panel: env.panel, windows: mgr)
            #expect(mgr.openCount == 1)
            #expect(env.panel.isVisible == false)
            let urlWin = try #require(mgr.windows.values.first)
            #expect(await axWait(id: "toggleMatchCase", in: urlWin)?.value == "On")
            #expect(await axWait(id: "toggleWholeWord", in: urlWin)?.value == "On")
            #expect(await axWait(id: "toggleSearchInPath", in: urlWin)?.value == "On")
            mgr.closeAll()

            // Switch to new Search Window interface.
            env.app.searchInterface = .window
            #expect(env.app.searchInterface == .window)

            // Toggle opens a Search Window when none exist; activating while active with key Search Window hides app.
            env.app.togglePrimarySearch(panel: env.panel, windows: mgr)
            #expect(mgr.openCount == 1)
            let firstWin = try #require(mgr.windows.values.first)
            var hidApp = 0
            mgr.toggle(app: env.app, inert: false, appIsActive: true, keyWindow: firstWin, hideApp: { hidApp += 1 })
            #expect(hidApp == 1 && mgr.openCount == 1)

            // Reopen brings back existing Search Window rather than creating a duplicate or opening the panel.
            let showsBefore = env.panel.shows
            env.app.reopenPrimarySearch(panel: env.panel, windows: mgr)
            #expect(mgr.openCount == 1 && env.panel.shows == showsBefore)

            // URL without ui= follows Search Window preference; explicit &ui=panel still routes to panel.
            env.app.openSearchURL(SearchURL(query: "notes", mode: .symbols), panel: env.panel, windows: mgr)
            #expect(mgr.openCount == 2)
            env.app.openSearchURL(SearchURL(query: "quick", mode: .names, interface: .panel), panel: env.panel, windows: mgr)
            #expect(env.panel.openedSearches.last == SearchURL(query: "quick", mode: .names, interface: .panel))

            // Mode carry-over from panel FSearch menu into SearchWindowManager.openWithMode.
            var carried: [(String, SearchMode)] = []
            let savedOpenWithMode = SearchWindowManager.openWithMode
            SearchWindowManager.openWithMode = { _, q, m in carried.append((q, m)) }
            defer { SearchWindowManager.openWithMode = savedOpenWithMode }
            env.app.search.query = "needle"
            env.app.search.mode = .content
            AppMenuActions.run(.searchWindow, app: env.app)
            #expect(carried.count == 1 && carried.first?.0 == "needle" && carried.first?.1 == .content)

            // SearchBrowserWindow layout-independent ⌥⌘P detection and performKeyEquivalent.
            #expect(SearchBrowserWindow.isTogglePreviewEvent(characters: "π", modifiers: [.command, .option], keyCode: 35))
            #expect(SearchBrowserWindow.isTogglePreviewEvent(characters: "p", modifiers: [.command, .option], keyCode: 0))
            // Dvorak ⌥⌘L has keyCode 35 with character "l" and must NOT toggle preview.
            #expect(!SearchBrowserWindow.isTogglePreviewEvent(characters: "l", modifiers: [.command, .option], keyCode: 35))
            #expect(!SearchBrowserWindow.isTogglePreviewEvent(characters: "p", modifiers: [.command], keyCode: 35))
            #expect(!SearchBrowserWindow.isTogglePreviewEvent(characters: "p", modifiers: [.command, .option, .shift], keyCode: 35))
            let browser = SearchWindowManager.makeWindow(inert: true)
            let bridge = SearchWindowKeyBridge()
            var previewToggles = 0
            bridge.togglePreview = { previewToggles += 1 }
            browser.keyBridge = bridge
            let optCmdP = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                    windowNumber: 0, context: nil, characters: "π", charactersIgnoringModifiers: "p",
                    isARepeat: false, keyCode: 35))
            #expect(browser.performKeyEquivalent(with: optCmdP))
            #expect(previewToggles == 1)
            let repeatOptCmdP = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
                    windowNumber: 0, context: nil, characters: "π", charactersIgnoringModifiers: "p",
                    isARepeat: true, keyCode: 35))
            #expect(!browser.performKeyEquivalent(with: repeatOptCmdP))
            #expect(previewToggles == 1)
            let plainKey = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a",
                    isARepeat: false, keyCode: 0))
            #expect(!browser.performKeyEquivalent(with: plainKey))

            // QuickLookSource owned by a SearchBrowserWindow passes ↑/↓ through while keeping ⌘Y close active.
            if let qlPanel = QLPreviewPanel.shared() {
                var panelMoves = 0
                let savedMove = QuickLookSource.shared.move
                QuickLookSource.shared.move = { _ in panelMoves += 1 }
                defer { QuickLookSource.shared.move = savedMove }
                QuickLookSource.shared.attach(qlPanel, owner: browser)
                #expect(
                    !QuickLookSource.shared.handleKeyDown(
                        characters: "", modifiers: [], keyCode: 125, isRepeat: false, inPreviewPanel: true))
                #expect(panelMoves == 0)
                #expect(
                    QuickLookSource.shared.handleKeyDown(
                        characters: "y", modifiers: .command, keyCode: 16, isRepeat: false, inPreviewPanel: true))
                // Detaching a different window must not strip browser's preview control.
                let other = SearchWindowManager.makeWindow(inert: true)
                QuickLookSource.shared.detach(qlPanel, owner: other)
                #expect(QuickLookSource.shared.isOwned(by: browser))
                QuickLookSource.shared.detach(qlPanel, owner: browser)
                #expect(!QuickLookSource.shared.isOwned(by: browser))
            }

            // Menu-bar openPrimarySearch activates/opens Search Window instead of hiding it.
            env.app.openPrimarySearch(panel: env.panel, windows: mgr)
            #expect(mgr.openCount == 2)
            // Global-shortcut toggle with another visible titled window preserves that window instead of calling hideApp.
            let otherTitled = HostSafeWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 200),
                styleMask: [.titled], backing: .buffered, defer: false)
            otherTitled.isReleasedWhenClosed = false
            Presentation.present(otherTitled, inert: true)
            defer { otherTitled.close() }
            var hidAppWithOther = 0
            if let activeSearch = mgr.windows.values.first {
                mgr.toggle(
                    app: env.app, inert: false, appIsActive: true, keyWindow: activeSearch,
                    allWindows: [activeSearch, otherTitled], hideApp: { hidAppWithOther += 1 })
                #expect(hidAppWithOther == 0)
            }

            // Closing a Search Window clears keyBridge callbacks and contentView (no retain cycle / socket leak).
            let closedID = try #require(mgr.windows.keys.first)
            let closedWin = try #require(mgr.windows[closedID] as? SearchBrowserWindow)
            let closedBridge = closedWin.keyBridge
            mgr.closeWindow(id: closedID)
            #expect(closedWin.contentView == nil)
            #expect(closedWin.keyBridge == nil)
            #expect(closedBridge?.togglePreview == nil)
            #expect(closedBridge?.focusSearch == nil)

            // Column customization persistence + Uninstaller key registration.
            let custom = TableColumnCustomization<SearchWindowRow>()
            SearchWindowView.saveColumnCustomization(custom, to: env.defaults)
            #expect(env.defaults.data(forKey: SearchWindowView.columnCustomizationKey) != nil)
            _ = SearchWindowView.loadColumnCustomization(from: env.defaults)
            #expect(Uninstaller.defaultsKeys.contains(SearchInterface.storageKey))
            #expect(Uninstaller.defaultsKeys.contains(SearchWindowView.columnCustomizationKey))

            // rowsForAction(ids: []) must return empty so empty-space table clicks never act on selection.
            let m = env.app.makeSearchWindowModel()
            env.daemon.onSearch = { _ in SearchReply(tookUs: 40, hits: [Wire.hit("/p/a.txt")]) }
            m.query = "a"
            await m.refresh()
            let view = SearchWindowView(model: m, savedStore: env.app.savedSearches, selection: ["/p/a.txt"])
            #expect(view.rowsForAction(ids: []).isEmpty)
            #expect(view.rowsForAction(ids: ["/p/a.txt"]).count == 1)

            // OnboardingFlow clears stale indexReady when daemon transitions to .indexing or .failed.
            let flow = OnboardingFlow(app: env.app, defaults: env.defaults, step: .indexing)
            env.daemon.onStatus = { _ in Wire.status(entries: 42, fullDiskAccess: false) }
            await env.app.daemon.refresh()
            flow.apply()
            #expect(flow.facts.indexReady == true && flow.entries == 42)
            env.daemon.onStatus = { _ in throw DaemonError.indexing("rebuilding") }
            await env.app.daemon.refresh()
            flow.apply()
            #expect(flow.facts.indexReady == false && flow.entries == 0)

            // OnboardingView Step 4 shows busy progress while retrying a failed daemon instead of leaving Try Again clickable.
            env.daemon.onStatus = { _ in throw DaemonError.disconnected }
            await env.app.daemon.refresh()
            flow.apply()
            let retryGate = AsyncGate()
            defer { retryGate.release() }
            env.daemon.onStatusAsync = { _ in
                await retryGate.wait()
                return Wire.status(entries: 42, fullDiskAccess: false)
            }
            defer { env.daemon.onStatusAsync = nil }
            let onboardingWin = await render(
                OnboardingView(flow: flow).environmentObject(env.app).environmentObject(env.app.daemon),
                size: NSSize(width: 440, height: 340))
            defer { onboardingWin.close() }
            try #require(await axWait("Try Again", in: onboardingWin)).press()
            #expect(await axWait("Starting background helper…", in: onboardingWin) != nil)
            #expect(axNode("Try Again", in: onboardingWin) == nil)
            retryGate.release()
            #expect(await axWait("Ready to search", in: onboardingWin) != nil)

            // MenuContent shows Launcher Panel… item when Search Window is the default UI.
            let menuView = MenuContent(app: env.app)
            let mw = await render(menuView, size: NSSize(width: 240, height: 320))
            defer { mw.close() }
            #expect(await axWait("Launcher Panel…", in: mw) != nil)

            // SettingsView exposes the Search interface picker as an AXPopUpButton with identifier "searchInterfacePicker".
            let settingsWin = await render(
                SettingsView(
                    loginItem: LoginItemModel(service: nil),
                    uninstaller: Uninstaller(
                        helper: nil, loginItem: nil, workspace: env.workspace, defaults: env.defaults,
                        dataFolder: env.dir, logFolder: env.dir, exists: { _ in false },
                        cliAgentInstalled: { false }, resetShortcut: {})
                ).environmentObject(env.app),
                size: NSSize(width: 440, height: 600))
            defer { settingsWin.close() }
            let pickerNode = try #require(await axWait(id: "searchInterfacePicker", in: settingsWin))
            #expect(pickerNode.role == NSAccessibility.Role.popUpButton.rawValue)
        }
    }

    @Suite @MainActor
    struct SearchWindowActionsTests {
        @Test func showQuickLookSwitchesPreviewInsteadOfClosingAndToggleStillCloses() {
            let env = TestEnv()
            defer {
                QuickLookSource.shared.close()
                env.tearDown()
            }
            let pathA = env.file("a.txt", "alpha")
            let pathB = env.file("b.txt", "beta")
            let missing = env.dir.appendingPathComponent("missing.txt").path
            env.workspace.missing.insert(missing)
            let rowA = SearchWindowRow(item: .file(Wire.hit(pathA)))

            var errors: [String] = []
            #expect(!FileActions.showQuickLook(missing) { errors.append($0) })
            #expect(errors.count == 1)
            #expect(!SearchWindowActions.showQuickLook([]) { errors.append($0) })

            #expect(FileActions.showQuickLook(pathA) { errors.append($0) })
            #expect(QuickLookSource.shared.item == URL(fileURLWithPath: pathA))

            QuickLookSource.shared.previewingForTesting = true
            #expect(FileActions.showQuickLook(pathB) { errors.append($0) })
            #expect(QuickLookSource.shared.item == URL(fileURLWithPath: pathB))
            #expect(QuickLookSource.shared.isPreviewing)

            #expect(SearchWindowActions.showQuickLook([rowA]) { errors.append($0) })
            #expect(QuickLookSource.shared.item == URL(fileURLWithPath: pathA))
            #expect(QuickLookSource.shared.isPreviewing)

            // ⌘Y toggle still closes when already previewing.
            #expect(FileActions.quickLook(pathA) { errors.append($0) })
            #expect(!QuickLookSource.shared.isPreviewing)
        }

        @Test func openWithSubmenuAndActionInvokeFileActionsOpenWithAndCapAtTwelve() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let pathA = env.file("doc.txt", "doc")
            let pathB = env.file("other.txt", "other")
            let line1 = SearchWindowRow(item: .line(path: pathA, match: Match(line: 1, text: "doc")))
            let line2 = SearchWindowRow(item: .line(path: pathA, match: Match(line: 2, text: "doc2")))
            let rowB = SearchWindowRow(item: .file(Wire.hit(pathB)))

            #expect(SearchWindowContextMenu.openWithApps(for: []).isEmpty)
            env.workspace.appsToOpen = (0..<15).map { URL(fileURLWithPath: "/Applications/App\($0).app") }
            let listed = SearchWindowContextMenu.openWithApps(for: [line1])
            #expect(listed.count == 12)

            let chosenApp = try #require(listed.first)
            SearchWindowActions.openWith([], appURL: chosenApp, app: env.app, onError: { _ in })
            #expect(env.workspace.openedWith.isEmpty)

            SearchWindowActions.openWith([line1, line2, rowB], appURL: chosenApp, app: env.app, onError: { _ in })
            #expect(env.workspace.openedWith.count == 2)
            #expect(env.workspace.openedWith[0].urls == [URL(fileURLWithPath: pathA)])
            #expect(env.workspace.openedWith[0].app == chosenApp)
            #expect(env.workspace.openedWith[1].urls == [URL(fileURLWithPath: pathB)])
            #expect(env.app.recents.paths.contains(pathA))
            #expect(env.app.recents.paths.contains(pathB))

            // Rendered context menu exposes Open With enabled when apps exist and disabled when empty,
            // and pressing an Open With button invokes FileActions.openWith.
            let menu = SearchWindowContextMenu(rows: [line1], app: env.app, onError: { _ in })
            let enabledMenu = await render(
                VStack { menu },
                size: NSSize(width: 240, height: 280))
            defer { enabledMenu.close() }
            let openWithNode = try #require(await axWait("Open With", in: enabledMenu))
            #expect(openWithNode.isEnabled)

            let openWithButtonsWin = await render(
                VStack { menu.openWithMenuButtons([chosenApp]) },
                size: NSSize(width: 240, height: 80))
            defer { openWithButtonsWin.close() }
            let appDisplayName = FileManager.default.displayName(atPath: chosenApp.path)
            try #require(await axWait(appDisplayName, in: openWithButtonsWin)).press()
            #expect(env.workspace.openedWith.count == 3)
            #expect(env.workspace.openedWith.last?.app == chosenApp)

            env.workspace.appsToOpen = []
            let disabledMenu = await render(
                VStack { SearchWindowContextMenu(rows: [line1], app: env.app, onError: { _ in }) },
                size: NSSize(width: 240, height: 280))
            defer { disabledMenu.close() }
            let disabledOpenWith = try #require(await axWait("Open With", in: disabledMenu))
            #expect(!disabledOpenWith.isEnabled)
        }
    }

    @Suite @MainActor
    struct SearchWindowViewTests {
        @Test func quickLookFollowsSelectionWhenOwnedAndClosesOnTrash() async throws {
            let env = TestEnv()
            defer {
                QuickLookSource.shared.close()
                env.tearDown()
            }
            let fileA = env.file("first.txt", "one")
            let fileB = env.file("second.txt", "two")
            env.daemon.onSearch = { _ in SearchReply(tookUs: 50, hits: [Wire.hit(fileA), Wire.hit(fileB)]) }
            let model = env.app.makeSearchWindowModel()
            model.query = "txt"
            await model.refresh()

            let view = SearchWindowView(
                model: model, savedStore: env.app.savedSearches, selection: [fileA], app: env.app
            )
            let w = await render(view.environmentObject(env.app), size: NSSize(width: 900, height: 500))
            defer { w.close() }

            if let qlPanel = QLPreviewPanel.shared() {
                QuickLookSource.shared.attach(qlPanel, owner: w)
                defer { QuickLookSource.shared.detach(qlPanel, owner: w) }
                QuickLookSource.shared.toggle(URL(fileURLWithPath: fileA))
                QuickLookSource.shared.previewingForTesting = true

                // Ownership by `w` follows selection changes.
                view.followQuickLookIfOwned(path: fileB)
                #expect(QuickLookSource.shared.item == URL(fileURLWithPath: fileB))

                // Non-owner window does not follow.
                let otherWin = SearchWindowManager.makeWindow(inert: true)
                QuickLookSource.shared.attach(qlPanel, owner: otherWin)
                view.followQuickLookIfOwned(path: fileA)
                #expect(QuickLookSource.shared.item == URL(fileURLWithPath: fileB))
                QuickLookSource.shared.attach(qlPanel, owner: w)

                // Trashing the currently previewed file closes Quick Look.
                let rowB = SearchWindowRow(item: .file(Wire.hit(fileB)))
                await view.trashRows([rowB])
                #expect(!QuickLookSource.shared.isPreviewing)
            }
        }

        @Test func previewPaneDebouncesQuickLookURLUpdates() async throws {
            let rowA = SearchWindowRow(item: .file(Hit(path: "/tmp/debounce-a.txt", kind: "file", size: 10, mtime: 1, score: 1)))
            let rowB = SearchWindowRow(item: .file(Hit(path: "/tmp/debounce-b.txt", kind: "file", size: 20, mtime: 2, score: 1)))

            // Zero debounce applies immediately.
            var immediateURLs: [URL?] = []
            let immediateWin = await render(
                SearchPreviewPane(
                    selected: [rowA], onOpen: {}, onReveal: {}, onCopyPath: {},
                    previewDebounce: .zero, onPreviewURLChange: { immediateURLs.append($0) }),
                size: NSSize(width: 300, height: 420))
            defer { immediateWin.close() }
            #expect(await eventually { immediateURLs == [URL(fileURLWithPath: rowA.path)] })

            // Rapid selection switch within debounce window skips intermediate URL and settles on final URL.
            final class PaneHost: ObservableObject {
                @Published var selected: [SearchWindowRow]
                init(_ selected: [SearchWindowRow]) { self.selected = selected }
            }
            struct Harness: View {
                @ObservedObject var host: PaneHost
                let onURL: @MainActor (URL?) -> Void
                var body: some View {
                    SearchPreviewPane(
                        selected: host.selected, onOpen: {}, onReveal: {}, onCopyPath: {},
                        previewDebounce: .milliseconds(80), onPreviewURLChange: onURL)
                }
            }
            let host = PaneHost([rowA])
            var debouncedURLs: [URL?] = []
            let debouncedWin = await render(
                Harness(host: host, onURL: { debouncedURLs.append($0) }),
                size: NSSize(width: 300, height: 420), settle: .milliseconds(15))
            defer { debouncedWin.close() }
            host.selected = [rowB]
            #expect(await eventually { debouncedURLs == [URL(fileURLWithPath: rowB.path)] })
        }

        @Test func copyPathsShortcutCopySearchLinkAndPanelHandoffParity() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let fileA = env.file("invoice.pdf", "pdf")
            env.daemon.onSearch = { _ in SearchReply(tookUs: 20, hits: [Wire.hit(fileA)]) }
            let model = env.app.makeSearchWindowModel()
            model.query = "invoice"
            model.mode = .content
            await model.refresh()

            let view = SearchWindowView(
                model: model, savedStore: env.app.savedSearches, selection: [fileA], app: env.app
            )
            let w = await render(view.environmentObject(env.app), size: NSSize(width: 1000, height: 600))
            defer { w.close() }

            // Toolbar Copy Search Link copies SearchURL(..., interface: .window).
            let copyLinkBtn = try #require(await axWait(id: "searchWindowCopyLink", in: w))
            copyLinkBtn.press()
            let expectedLink = SearchURL(query: "invoice", mode: .content, interface: .window).url.absoluteString
            #expect(env.pasteboard.string(forType: .string) == expectedLink)

            // Toolbar Open Launcher Panel hands off SearchURL(..., interface: .panel) when query/mode is non-default.
            let openPanelBtn = try #require(await axWait(id: "searchWindowOpenPanel", in: w))
            openPanelBtn.press()
            #expect(env.panel.openedSearches.last == SearchURL(query: "invoice", mode: .content, interface: .panel))

            // Empty query + .names mode opens panel cleanly without SearchURL override.
            let countBefore = env.panel.openedSearches.count
            model.query = ""
            model.mode = .names
            view.openLauncherPanel()
            #expect(env.panel.openedSearches.count == countBefore)
            #expect(env.panel.shows >= 2)
        }

        @Test func sidebarSavedSearchRenameUpdatesStoreAndNotifiesWindows() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let saved = SavedSearch(name: "Original Name", query: "notes")
            _ = env.app.savedSearches.add(saved)

            let view1 = SearchWindowView(model: env.app.makeSearchWindowModel(), savedStore: env.app.savedSearches, app: env.app)
            let view2 = SearchWindowView(model: env.app.makeSearchWindowModel(), savedStore: env.app.savedSearches, app: env.app)
            let w1 = await render(view1.environmentObject(env.app), size: NSSize(width: 900, height: 500))
            let w2 = await render(view2.environmentObject(env.app), size: NSSize(width: 900, height: 500))
            defer {
                w1.close()
                w2.close()
            }

            #expect(await axWait("Original Name", in: w1) != nil)
            #expect(await axWait("Original Name", in: w2) != nil)

            let genBefore = env.app.savedSearchesGeneration
            view1.renameSavedSearch(id: saved.id, to: "   ")
            #expect(env.app.savedSearchesGeneration == genBefore)
            #expect(env.app.savedSearches.load().first?.name == "Original Name")

            view1.renameSavedSearch(id: saved.id, to: "Renamed Filter")
            #expect(env.app.savedSearchesGeneration == genBefore + 1)
            #expect(env.app.savedSearches.load().first?.name == "Renamed Filter")
            #expect(await axWait("Renamed Filter", in: w2) != nil)

            // beginRenamingSavedSearch / commitRenameSavedSearch flow:
            let updatedSaved = try #require(env.app.savedSearches.load().first)
            view1.beginRenamingSavedSearch(updatedSaved)
            #expect(view1.viewState.renamingSavedID == updatedSaved.id)
            view1.viewState.renameInput = "Final Filter"
            view1.commitRenameSavedSearch()
            #expect(view1.viewState.renamingSavedID == nil)
            #expect(env.app.savedSearches.load().first?.name == "Final Filter")
        }

        @Test func searchWindowViewActionMethodsAndContextMenuOnTrash() async throws {
            let env = TestEnv()
            defer {
                QuickLookSource.shared.close()
                env.tearDown()
            }
            let fileA = env.file("a.swift", "let a = 1")
            let fileB = env.file("b.swift", "let b = 2")
            let fileC = env.file("c.swift", "let c = 3")
            env.daemon.onSearch = { _ in SearchReply(tookUs: 25, hits: [Wire.hit(fileA), Wire.hit(fileB)]) }
            let model = env.app.makeSearchWindowModel()
            model.query = "swift"
            await model.refresh()

            let view = SearchWindowView(
                model: model,
                savedStore: env.app.savedSearches,
                selection: [fileA, fileB],
                pickFolderOverride: { env.dir.path },
                app: env.app
            )
            let renderedWin = await render(view.environmentObject(env.app), size: NSSize(width: 960, height: 540))
            defer { renderedWin.close() }

            // Action methods on SearchWindowView:
            view.openSelected()
            view.openExplicitly()
            #expect(env.workspace.opened.count >= 2)
            view.revealSelected()
            #expect(env.workspace.revealed.last == [URL(fileURLWithPath: fileA), URL(fileURLWithPath: fileB)])
            view.copySelectedPaths()
            #expect(env.pasteboard.string(forType: .string) == "\(fileA)\n\(fileB)")
            view.copySelectedFiles()
            #expect(
                (env.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
                    == [URL(fileURLWithPath: fileA), URL(fileURLWithPath: fileB)])

            view.showQuickLook()
            #expect(QuickLookSource.shared.item == URL(fileURLWithPath: fileA))
            QuickLookSource.shared.previewingForTesting = true
            view.toggleQuickLook()
            #expect(!QuickLookSource.shared.isPreviewing)

            // Popover save/extension/folder actions + guards:
            view.saveCurrentSearch()  // popover closed: no-op
            #expect(env.app.savedSearches.load().isEmpty)
            view.viewState.showSavePopover = true
            view.viewState.saveName = "   "
            view.saveCurrentSearch()  // blank name: no-op
            #expect(env.app.savedSearches.load().isEmpty)
            view.viewState.saveName = "Swift Files"
            view.saveCurrentSearch()
            #expect(!view.viewState.showSavePopover)
            #expect(env.app.savedSearches.load().map(\.name) == ["Swift Files"])

            view.applyExtensionInput()  // popover closed: no-op
            #expect(model.chips.isEmpty)
            view.viewState.showExtensionPopover = true
            view.viewState.extensionInput = "swift"
            view.applyExtensionInput()
            #expect(!view.viewState.showExtensionPopover)
            #expect(model.chips.contains { $0.id == "ext:swift" })

            view.chooseFolder()
            #expect(model.chips.contains { $0.kind == .folder && $0.value == env.dir.path })

            // Pre-FSEvents trashRows: daemon still returns fileA on refresh, but fileInfo == nil strips it & prunes selection.
            let rowA = SearchWindowRow(item: .file(Wire.hit(fileA)))
            env.workspace.missing.insert(fileA)
            await view.trashRows([rowA])
            #expect(env.workspace.trashed == [URL(fileURLWithPath: fileA)])
            #expect(!model.rows.contains { $0.path == fileA })

            // Rendered helper builders: chipMenuButton, savedSearchContextMenu, renameSavedSearchPopover,
            // tableContextMenu, and handlePrimaryAction.
            let swiftChip = try #require(SearchFilterChip.extensionChip("swift"))
            let subBuildersWin = await render(
                VStack {
                    view.chipMenuButton(swiftChip)
                    view.savedSearchContextMenu(for: SavedSearch(name: "SavedOne", query: "q"))
                    view.renameSavedSearchPopover
                    view.tableContextMenu(for: [])
                    view.tableContextMenu(for: [fileB])
                }, size: NSSize(width: 260, height: 320))
            defer { subBuildersWin.close() }
            try #require(await axWait("ext:swift", in: subBuildersWin)).press()
            #expect(!model.chips.contains { $0.id == "ext:swift" })
            try #require(await axWait("Rename…", in: subBuildersWin)).press()
            #expect(view.viewState.renamingSavedID != nil)
            try #require(await axWait("Delete", in: subBuildersWin)).press()

            view.handlePrimaryAction(ids: [])
            let openedBeforePrimary = env.workspace.opened.count
            view.handlePrimaryAction(ids: [fileB])
            #expect(env.workspace.opened.count == openedBeforePrimary + 1)

            // trashSelected fires async trashRows for remaining selection (fileB).
            view.trashSelected()
            #expect(await eventually { env.workspace.trashed.contains(URL(fileURLWithPath: fileB)) })

            // Rendered toolbar Save and Extension buttons set popover state without spawning real on-screen popovers in inert host.
            try #require(await axWait(id: "searchWindowSaveButton", in: renderedWin)).press()
            #expect(await eventually { view.viewState.showSavePopover })
            try #require(await axWait(id: "searchWindowExtensionButton", in: renderedWin)).press()
            #expect(await eventually { view.viewState.showExtensionPopover })
            #expect((renderedWin.childWindows ?? []).isEmpty)
            var popFlag = true
            let popRaw = Binding(get: { popFlag }, set: { popFlag = $0 })
            #expect(!SearchWindowView.popoverBinding(popRaw, inert: true).wrappedValue)
            let popLive = SearchWindowView.popoverBinding(popRaw, inert: false)
            #expect(popLive.wrappedValue)
            popLive.wrappedValue = false
            #expect(!popFlag)

            // showWindowError superseding clear task:
            env.app.actionErrorDuration = .milliseconds(40)
            view.showWindowError("First")
            try? await Task.sleep(for: .milliseconds(25))
            view.showWindowError("Second")
            try? await Task.sleep(for: .milliseconds(25))
            // First task would have fired at 40ms, but was cancelled by Second; Second clears at ~65ms.
            #expect(view.currentWindowError == "Second")
            #expect(await eventually { view.currentWindowError == nil })

            // SearchWindowContextMenu onTrash: wiring overrides default trashSelected.
            var customTrashes = 0
            let menuView = await render(
                VStack {
                    SearchWindowContextMenu(
                        rows: [SearchWindowRow(item: .file(Wire.hit(fileC)))],
                        app: env.app,
                        onError: { _ in },
                        onTrash: { customTrashes += 1 }
                    )
                }, size: NSSize(width: 220, height: 280))
            defer { menuView.close() }
            try #require(await axWait("Move to Trash", in: menuView)).press()
            #expect(await eventually { customTrashes == 1 })
            #expect(!env.workspace.trashed.contains(URL(fileURLWithPath: fileC)))
        }

        @Test func searchWindowManagerMRUQuickLookCloseTitleChangeAndPosition() async throws {
            let env = TestEnv()
            defer {
                QuickLookSource.shared.close()
                env.tearDown()
            }
            _ = env.app.savedSearches.add(SavedSearch(name: "TitleQuery", query: "updated"))
            let mgr = SearchWindowManager()
            defer { mgr.closeAll() }

            let id1 = mgr.openWindow(app: env.app, initialQuery: "", inert: true)
            let id2 = mgr.openWindow(app: env.app, initialQuery: "second", inert: true)
            let win1 = try #require(mgr.windows[id1])

            // didBecomeKeyNotification updates MRU order for activateOrOpen.
            #expect(mgr.activateOrOpen(app: env.app, inert: true) == id2)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: win1)
            #expect(mgr.activateOrOpen(app: env.app, inert: true) == id1)

            // onTitleChange updates window.title.
            #expect(win1.title == "FSearch")
            try #require(await axWait("TitleQuery", in: win1)).press()
            #expect(await eventually { win1.title == "FSearch — updated" })

            // Closing a window that owns QuickLookSource.shared closes and detaches Quick Look.
            if let qlPanel = QLPreviewPanel.shared() {
                defer { QuickLookSource.shared.detach(qlPanel, owner: win1) }
                QuickLookSource.shared.attach(qlPanel, owner: win1)
                QuickLookSource.shared.previewingForTesting = true
                #expect(QuickLookSource.shared.isOwned(by: win1))
                mgr.closeWindow(id: id1)
                #expect(!QuickLookSource.shared.isPreviewing)
                #expect(!QuickLookSource.shared.isOwned(by: win1))
            }

            // position(_:inert: false) centers first window and cascades second window using HostSafeWindow.
            let posMgr = SearchWindowManager()
            defer { posMgr.closeAll() }
            let h1 = HostSafeWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled], backing: .buffered, defer: false)
            let h2 = HostSafeWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                styleMask: [.titled], backing: .buffered, defer: false)
            posMgr.position(h1, inert: false)
            _ = posMgr.openWindow(app: env.app, inert: true)
            posMgr.position(h2, inert: false)
            #expect(h1.frame.origin != h2.frame.origin)
        }

        @Test func openWindowWithSavedSearchAppliesConfigurationAndTitle() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let mgr = SearchWindowManager()
            defer { mgr.closeAll() }

            let savedWithQuery = SavedSearch(
                name: "Swift Symbols",
                query: "Router",
                mode: .symbols,
                options: SearchMatchOptions(matchCase: true, wholeWord: true, regex: false, searchInPath: false),
                chips: [SearchFilterChip(kind: .ext, value: "swift")],
                sort: SearchWindowSort(column: .modified, direction: .descending)
            )
            let id1 = mgr.openWindow(app: env.app, savedSearch: savedWithQuery, inert: true)
            let win1 = try #require(mgr.windows[id1])
            #expect(win1.title == "FSearch — Router")
            #expect(await axWait(id: "chip-ext:swift", in: win1) != nil)
            #expect(await axWait(id: "toggleMatchCase", in: win1)?.value == "On")
            #expect(await axWait(id: "toggleWholeWord", in: win1)?.value == "On")

            let savedNoQuery = SavedSearch(
                name: "Recent Docs",
                query: "",
                mode: .names,
                chips: [SearchFilterChip(kind: .type, value: "doc")]
            )
            let id2 = mgr.openWindow(app: env.app, savedSearch: savedNoQuery, inert: true)
            let win2 = try #require(mgr.windows[id2])
            #expect(win2.title == "FSearch — Recent Docs")
            #expect(await axWait(id: "chip-type:doc", in: win2) != nil)

            // Default openSavedSearch seam opens a window in SearchWindowManager.shared.
            SearchWindowManager.openSavedSearch(env.app, savedWithQuery)
            #expect(SearchWindowManager.shared.openCount == 1)
            SearchWindowManager.shared.closeAll()
            #expect(SearchWindowManager.shared.openCount == 0)
        }
    }
}
