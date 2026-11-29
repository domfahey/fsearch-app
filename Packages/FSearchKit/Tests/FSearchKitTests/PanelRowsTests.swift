import Foundation
import Synchronization
import Testing

@testable import FSearchKit

@Suite struct PanelRowsTests {
    @Test func fallbackRowsFollowFilesInNamesMode() {
        #expect(PanelRows.count(files: 3, query: "abc", mode: .names) == 5)
        #expect(PanelRows.row(at: 2, files: 3, query: "abc", mode: .names) == .result(2))
        #expect(PanelRows.row(at: 3, files: 3, query: "abc", mode: .names) == .searchInside)
        #expect(PanelRows.row(at: 4, files: 3, query: "abc", mode: .names) == .findDefinitions)
        #expect(PanelRows.row(at: 5, files: 3, query: "abc", mode: .names) == nil)
    }

    @Test func noFallbackRowsWhenEmptyOrNotNames() {
        #expect(PanelRows.count(files: 3, query: "", mode: .names) == 3)
        #expect(PanelRows.count(files: 3, query: "abc", mode: .content) == 3)
        #expect(PanelRows.row(at: 3, files: 3, query: "abc", mode: .symbols) == nil)
        #expect(PanelRows.row(at: -1, files: 3, query: "abc", mode: .names) == nil)
    }

    @Test func fallbacksAreReachableWithNoFiles() {
        #expect(PanelRows.row(at: 0, files: 0, query: "abc", mode: .names) == .searchInside)
    }

    @Test func fallbackModes() {
        #expect(PanelRow.searchInside.mode == .content)
        #expect(PanelRow.findDefinitions.mode == .symbols)
        #expect(PanelRow.result(0).mode == nil)
        #expect(PanelRow.command(.settings).mode == nil)
        #expect(PanelRow.savedSearch(SavedSearch(name: "Docs")).mode == nil)
    }
}

@Suite struct SavedSearchMatchingTests {
    @Test func rejectsShortBlankCheatSheetZeroLimitAndEmptyList() {
        let saved = [SavedSearch(name: "Swift TODOs", query: "TODO")]
        #expect(SavedSearch.matches("", in: saved).isEmpty)
        #expect(SavedSearch.matches("   \n\t ", in: saved).isEmpty)
        #expect(SavedSearch.matches("s", in: saved).isEmpty)
        #expect(SavedSearch.matches("  s  ", in: saved).isEmpty)
        #expect(SavedSearch.matches("?", in: saved).isEmpty)
        #expect(SavedSearch.matches("sw", in: saved, limit: 0).isEmpty)
        #expect(SavedSearch.matches("sw", in: saved, limit: -1).isEmpty)
        #expect(SavedSearch.matches("sw", in: []).isEmpty)
    }

    @Test func ranksPrefixBeforeMidStringPreservesOrderAndCapsToLimit() {
        let a = SavedSearch(name: "My Swift Notes")
        let b = SavedSearch(name: "Swift Docs")
        let c = SavedSearch(name: "Archive swift")
        let d = SavedSearch(name: "swiftly Built")
        let e = SavedSearch(name: "Swift Tests")
        let f = SavedSearch(name: "Swift Extra")
        let g = SavedSearch(name: "Swift Overflow")
        let all = [a, b, c, d, e, f, g]

        let defaultCapped = SavedSearch.matches("  SWIFT  ", in: all)
        #expect(defaultCapped == [b, d, e, f, g])

        let withMidString = SavedSearch.matches("swift", in: [a, b, c, d])
        #expect(withMidString == [b, d, a, c])

        let limited = SavedSearch.matches("swift", in: [a, b, c, d], limit: 2)
        #expect(limited == [b, d])
    }

    @Test func caseAndDiacriticInsensitivePrefixRanking() {
        let mid = SavedSearch(name: "My Café")
        let pre = SavedSearch(name: "Café Notes")
        #expect(SavedSearch.matches("café", in: [mid, pre]) == [pre, mid])
        #expect(SavedSearch.matches("cafe", in: [mid, pre]) == [pre, mid])
    }

    @Test func panelRowsOrdersFilesCommandsSavedSearchesThenFallbacks() {
        let saved = [SavedSearch(name: "Settings Backup"), SavedSearch(name: "My Settings"), SavedSearch(name: "Other")]
        let rows = PanelRows(files: 2, query: "set", mode: .names, savedSearches: saved)
        #expect(rows.commands == [.settings])
        #expect(rows.savedSearches == [saved[0], saved[1]])
        #expect(rows.count == 7)
        #expect(rows.row(at: 0) == .result(0))
        #expect(rows.row(at: 1) == .result(1))
        #expect(rows.row(at: 2) == .command(.settings))
        #expect(rows.row(at: 3) == .savedSearch(saved[0]))
        #expect(rows.row(at: 4) == .savedSearch(saved[1]))
        #expect(rows.row(at: 5) == .searchInside)
        #expect(rows.row(at: 6) == .findDefinitions)
        #expect(rows.row(at: 7) == nil)
    }

    @Test(arguments: [SearchMode.content, .symbols])
    func nonNamesModesExcludeSavedSearches(_ mode: SearchMode) {
        let saved = [SavedSearch(name: "Swift Docs")]
        let rows = PanelRows(files: 1, query: "swift", mode: mode, savedSearches: saved)
        #expect(rows.savedSearches.isEmpty)
        #expect(rows.count == 1)
        #expect(rows.row(at: 0) == .result(0))
    }

    @Test func savedSearchStorePostsDidChangeNotificationOnMutations() async {
        let suite = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mt.fsearchkit.tests.notif.\(UUID().uuidString)").path
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: suite + ".plist")
        }
        let store = SavedSearchStore(defaults: defaults)
        let posts = Mutex(0)
        let token = NotificationCenter.default.addObserver(
            forName: SavedSearchStore.didChangeNotification, object: store, queue: nil
        ) { _ in posts.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }

        let s = SavedSearch(name: "Docs", query: "doc")
        _ = store.add(s)
        _ = store.rename(id: s.id, to: "Documents")
        _ = store.delete(id: s.id)
        store.save([s])
        store.clear()
        #expect(posts.withLock { $0 } == 5)
    }
}

@Suite struct PanelRowsEdgeTests {
    @Test func whitespaceOnlyQueryHasNoFallbacks() {
        #expect(PanelRows.count(files: 0, query: "   ", mode: .names) == 0)
    }
    @Test func cheatSheetHasNoFallbacks() {
        #expect(PanelRows.count(files: 0, query: "?", mode: .names) == 0)
    }
    @Test func contentKeyQueryHasNoFallbacks() {
        #expect(PanelRows.count(files: 2, query: "grep:needle", mode: .names) == 2)
    }
}

@Suite struct PanelRowsValueTests {
    @Test(arguments: ["abc", "", "   ", "?", "grep:x", "foo ext:rs"])
    func valueMatchesStaticForwarders(query: String) {
        for mode in [SearchMode.names, .content, .symbols] {
            for files in [0, 3] {
                let rows = PanelRows(files: files, query: query, mode: mode)
                #expect(rows.hasFallbacks == PanelRows.hasFallbacks(query: query, mode: mode))
                #expect(rows.count == PanelRows.count(files: files, query: query, mode: mode))
                for i in -1...(rows.count + 1) {
                    #expect(rows.row(at: i) == PanelRows.row(at: i, files: files, query: query, mode: mode))
                }
            }
        }
    }
}
