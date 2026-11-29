import AppIntents
import AppKit
import FSearchKit
import Foundation
import SwiftUI
import Testing

@testable import FSearch

extension AppTests {
    /// Shortcuts App Intents: `SearchFilesIntent`, `SearchModeOption`, and `FSearchShortcuts`.
    /// Serialized: the backend and content-search seams are process-wide.
    @Suite(.serialized) @MainActor
    struct AppIntentsTests {
        /// Swaps the content-search opt-in for one test; returns the restore closure.
        func allowContentSearch(_ allowed: Bool) -> () -> Void {
            let saved = SearchFilesIntent.contentSearchAllowed.withLock { current in
                let old = current
                current = { allowed }
                return old
            }
            return { SearchFilesIntent.contentSearchAllowed.withLock { $0 = saved } }
        }

        /// Swaps the saved-searches factory for one test; returns the restore closure.
        func withSavedSearches(_ searches: [SavedSearch]) -> () -> Void {
            let saved = RunSavedSearchIntent.savedSearchesFactory.withLock { current in
                let old = current
                current = { searches }
                return old
            }
            return { RunSavedSearchIntent.savedSearchesFactory.withLock { $0 = saved } }
        }

        @Test func searchFilesIntentReturnsMatchingIntentFilesInOrder() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let alpha = env.file("alpha.txt", "hello")
            let beta = env.file("nested/beta.pdf", "world")
            env.daemon.onSearch = { _ in
                SearchReply(tookUs: 350, hits: [Wire.hit(alpha), Wire.hit(beta)])
            }
            let saved = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = saved } }

            let intent = SearchFilesIntent()
            intent.query = "alpha"
            intent.mode = .names
            intent.limit = 10

            let result = try await intent.perform()
            let files = try #require(result.value)
            #expect(files.map(\.fileURL) == [URL(fileURLWithPath: alpha), URL(fileURLWithPath: beta)])
            #expect(env.daemon.searches == ["alpha"])
        }

        @Test func searchFilesIntentSupportsContentAndSymbolsModes() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let swiftFile = env.file("SearchModel.swift", "final class SearchModel {}")
            env.daemon.onGrep = { _, _, _ in
                Wire.grep([(swiftFile, [(1, "final class SearchModel {}")])])
            }
            let saved = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = saved } }
            let restore = allowContentSearch(true)
            defer { restore() }

            let contentIntent = SearchFilesIntent()
            contentIntent.query = "SearchModel ext:swift"
            contentIntent.mode = .content
            contentIntent.limit = 25
            let contentFiles = try #require(try await contentIntent.perform().value)
            #expect(contentFiles.map(\.fileURL) == [URL(fileURLWithPath: swiftFile)])
            #expect(env.daemon.greps.last?.mode == .literal)
            #expect(env.daemon.greps.last?.q == "ext:swift limit:25")
            #expect(env.daemon.greps.last?.pattern == "SearchModel")

            let symbolsIntent = SearchFilesIntent()
            symbolsIntent.query = "SearchModel"
            symbolsIntent.mode = .symbols
            symbolsIntent.limit = 50
            let symbolFiles = try #require(try await symbolsIntent.perform().value)
            #expect(symbolFiles.map(\.fileURL) == [URL(fileURLWithPath: swiftFile)])
            #expect(env.daemon.greps.last?.mode == .symbol)
            #expect(env.daemon.greps.last?.q == "")
        }

        @Test func searchFilesIntentPropagatesDaemonErrorsAndNeverOpensPanel() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.daemon.onSearch = { _ in throw DaemonError.disconnected }
            let saved = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = saved } }

            let intent = SearchFilesIntent()
            intent.query = "invoice"
            intent.mode = .names
            intent.limit = 50

            await #expect(throws: DaemonError.disconnected) {
                _ = try await intent.perform()
            }
            #expect(!SearchFilesIntent.openAppWhenRun)
            #expect(env.panel.shows == 0)
        }

        /// With the opt-in off, Inside Files, Definitions and inline content keys never reach the daemon.
        @Test func searchFilesIntentRefusesContentSearchesUntilAllowed() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let saved = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = saved } }
            let restore = allowContentSearch(false)
            defer { restore() }

            for (query, mode) in [
                ("BEGIN RSA PRIVATE KEY", SearchModeOption.content), ("SearchModel", .symbols), ("ext:pem grep:BEGIN", .names),
            ] {
                let intent = SearchFilesIntent()
                intent.query = query
                intent.mode = mode
                intent.limit = 50
                await #expect(throws: SearchFilesIntentError.contentSearchNotAllowed) {
                    _ = try await intent.perform()
                }
            }
            #expect(env.daemon.greps.isEmpty)
            #expect(env.daemon.searches.isEmpty)

            // File Names mode stays available without the opt-in.
            let alpha = env.file("alpha.txt")
            env.daemon.onSearch = { _ in SearchReply(tookUs: 1, hits: [Wire.hit(alpha)]) }
            let names = SearchFilesIntent()
            names.query = "alpha"
            names.mode = .names
            names.limit = 5
            #expect(try #require(try await names.perform().value).map(\.fileURL) == [URL(fileURLWithPath: alpha)])
        }

        /// The refusal tells the user which setting to turn on, in a localized message.
        @Test func contentSearchRefusalNamesTheSetting() {
            let error = SearchFilesIntentError.contentSearchNotAllowed
            let text = String(localized: error.localizedStringResource)
            #expect(text.contains("Settings"))
            #expect(text.contains(String(localized: SearchFilesIntent.allowContentSearchTitle)))
            #expect(error.localizedDescription == text)
        }

        /// The opt-in is off by default, lives under its own defaults key, and the uninstaller resets it.
        @Test func contentSearchOptInDefaultsOffAndIsResetByUninstall() {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(!SearchFilesIntent.contentSearchAllowed(in: env.defaults))
            #expect(!env.app.allowShortcutsContentSearch)
            env.app.allowShortcutsContentSearch = true
            #expect(env.defaults.bool(forKey: SearchFilesIntent.allowContentSearchKey))
            #expect(SearchFilesIntent.contentSearchAllowed(in: env.defaults))
            #expect(Uninstaller.defaultsKeys.contains(SearchFilesIntent.allowContentSearchKey))
            // The live gate reads the app's store (this host's throwaway suite), where nothing turned it on.
            #expect(!SearchFilesIntent.contentSearchAllowed.withLock { $0 }())
        }

        /// Settings shows the opt-in toggle, off, and pressing it turns content searches on.
        @Test func settingsToggleAllowsShortcutsContentSearch() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let u = Uninstaller(
                helper: nil, loginItem: nil, workspace: env.workspace, defaults: env.defaults,
                dataFolder: env.dir, logFolder: env.dir, exists: { _ in false }, cliAgentInstalled: { false }, resetShortcut: {})
            let w = await render(
                SettingsView(loginItem: LoginItemModel(service: nil), uninstaller: u).environmentObject(env.app),
                size: NSSize(width: 440, height: 700))
            defer { w.close() }
            let toggle = try #require(await axWait(String(localized: SearchFilesIntent.allowContentSearchTitle), in: w))
            #expect(!env.app.allowShortcutsContentSearch)
            toggle.press()
            #expect(await eventually { env.app.allowShortcutsContentSearch })
            #expect(env.defaults.bool(forKey: SearchFilesIntent.allowContentSearchKey))
        }

        @Test func shortcutsMetadataAndModeMappingsAreConfigured() {
            #expect(SearchModeOption.names.searchMode == .names)
            #expect(SearchModeOption.content.searchMode == .content)
            #expect(SearchModeOption.symbols.searchMode == .symbols)
            #expect(SearchModeOption.caseDisplayRepresentations.count == 3)
            #expect(!FSearchShortcuts.appShortcuts.isEmpty)
            #expect(FSearchShortcuts.appShortcuts.count == 2)
            _ = SearchFilesIntent.parameterSummary
            _ = RunSavedSearchIntent.parameterSummary
            _ = SavedSearchEntity.typeDisplayRepresentation
            // Default backend points at LaunchOptions.current.socketPath (never the real daemon in unit tests).
            let defaultBackend = SearchFilesIntent.defaultBackend()
            #expect(defaultBackend is DaemonClient)
        }

        @Test func savedSearchEntityQueryResolvesAndFiltersEntities() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let custom = SavedSearch(
                id: UUID(), name: "Swift Invoices", query: "invoice", mode: .names,
                chips: [SearchFilterChip(kind: .ext, value: "pdf")])
            let store = SavedSearchStore(defaults: env.defaults)
            store.save([custom])

            let fromStore = RunSavedSearchIntent.defaultSavedSearches(defaults: env.defaults)
            #expect(fromStore.map(\.id) == SavedSearch.builtInPresets.map(\.id) + [custom.id])
            // Default factory reads the throwaway test suite and includes built-in presets.
            #expect(
                RunSavedSearchIntent.savedSearchesFactory.withLock { $0 }().map(\.id).prefix(SavedSearch.builtInPresets.count)
                    == SavedSearch.builtInPresets.map(\.id)[...])

            let restore = withSavedSearches(fromStore)
            defer { restore() }

            let query = SavedSearchEntity.defaultQuery
            let suggested = try await query.suggestedEntities()
            #expect(suggested.map(\.id) == fromStore.map(\.id))
            #expect(suggested.last?.name == "Swift Invoices")
            _ = suggested.last?.displayRepresentation

            let resolved = try await query.entities(for: [custom.id, UUID(), SavedSearch.builtInPresets[0].id])
            #expect(resolved.map(\.id) == [custom.id, SavedSearch.builtInPresets[0].id])

            let lower = try await query.entities(matching: "recent")
            #expect(lower.map(\.id) == [SavedSearch.builtInPresets[0].id])
            let upper = try await query.entities(matching: "INVOICES")
            #expect(upper.map(\.id) == [custom.id])
            let emptyMatch = try await query.entities(matching: "   ")
            #expect(emptyMatch.count == fromStore.count)
            #expect(try await query.entities(matching: "no-such-preset").isEmpty)
        }

        @Test func runSavedSearchIntentExecutesPresetsAndUserSearchesWithClientFilter() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let a = env.file("a.swift", "let a = 1")
            let b = env.file("b.swift", "let b = 2")
            let c = env.file("c.swift", "let c = 3")
            env.daemon.onSearch = { _ in
                SearchReply(tookUs: 120, hits: [Wire.hit(a), Wire.hit(b), Wire.hit(c)])
            }
            let savedBackend = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = savedBackend } }

            let recentCode = try #require(SavedSearch.builtInPresets.first)
            let restore = withSavedSearches(SavedSearch.builtInPresets)
            defer { restore() }

            #expect(!RunSavedSearchIntent.openAppWhenRun)
            let presetIntent = RunSavedSearchIntent()
            presetIntent.savedSearch = SavedSearchEntity(id: recentCode.id, name: recentCode.name)
            presetIntent.limit = 2
            let presetFiles = try #require(try await presetIntent.perform().value)
            #expect(presetFiles.map(\.fileURL) == [URL(fileURLWithPath: a), URL(fileURLWithPath: b)])
            #expect(env.daemon.searches == ["type:code mtime:<7d"])

            // User saved search with multi-word match options triggers ClientFilter.
            // Even when limit (2) is smaller than the number of pre-filter daemon hits (3),
            // RunSavedSearchIntent must fetch enough candidates before applying ClientFilter and cap after.
            let exactHit = env.file("alpha-beta.txt", "ok")
            let exactHit2 = env.file("alpha-beta-2.txt", "ok2")
            let wrongCase = env.file("Alpha-beta.txt", "no")
            let notWholeWord = env.file("alpha_beta.txt", "no")
            env.daemon.onSearch = { _ in
                SearchReply(tookUs: 50, hits: [Wire.hit(wrongCase), Wire.hit(notWholeWord), Wire.hit(exactHit), Wire.hit(exactHit2)])
            }
            let filteredSaved = SavedSearch(
                id: UUID(),
                name: "Exact Words",
                query: "alpha beta",
                mode: .names,
                options: SearchMatchOptions(matchCase: true, wholeWord: true),
                chips: [SearchFilterChip(kind: .ext, value: "txt")]
            )
            let restoreCustom = withSavedSearches([filteredSaved])
            defer { restoreCustom() }

            let customIntent = RunSavedSearchIntent()
            customIntent.savedSearch = SavedSearchEntity(id: filteredSaved.id, name: filteredSaved.name)
            customIntent.limit = 1
            let customFiles = try #require(try await customIntent.perform().value)
            #expect(customFiles.map(\.fileURL) == [URL(fileURLWithPath: exactHit)])
            #expect(env.panel.shows == 0)
        }

        @Test func runSavedSearchIntentEnforcesContentSearchSecurityBoundary() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let swiftFile = env.file("Secret.swift", "let key = 1")
            env.daemon.onGrep = { _, _, _ in
                Wire.grep([(swiftFile, [(1, "let key = 1")])])
            }
            let savedBackend = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = savedBackend } }

            let contentSaved = SavedSearch(
                id: UUID(), name: "Inside Files", query: "SECRET", mode: .content,
                chips: [SearchFilterChip(kind: .ext, value: "swift")])
            let symbolsSaved = SavedSearch(
                id: UUID(), name: "Definitions", query: "SecretKey", mode: .symbols)
            let inlineSaved = SavedSearch(
                id: UUID(), name: "Inline Grep", query: "ext:pem grep:BEGIN", mode: .names)
            let paddedInlineSaved = SavedSearch(
                id: UUID(), name: "Padded Inline Grep",
                query: String(repeating: " ", count: 1005) + "grep:BEGIN", mode: .names)
            let nbspInlineSaved = SavedSearch(
                id: UUID(), name: "NBSP Inline Grep", query: "\u{00A0}grep:BEGIN", mode: .names)
            let all = [contentSaved, symbolsSaved, inlineSaved, paddedInlineSaved, nbspInlineSaved]
            let restoreSearches = withSavedSearches(all)
            defer { restoreSearches() }

            let disallow = allowContentSearch(false)
            for item in all {
                let intent = RunSavedSearchIntent()
                intent.savedSearch = SavedSearchEntity(id: item.id, name: item.name)
                intent.limit = 25
                await #expect(throws: SearchFilesIntentError.contentSearchNotAllowed) {
                    _ = try await intent.perform()
                }
            }
            // Zero limit must still reject disallowed content searches rather than silently returning [].
            let disallowedZeroLimit = RunSavedSearchIntent()
            disallowedZeroLimit.savedSearch = SavedSearchEntity(id: nbspInlineSaved.id, name: nbspInlineSaved.name)
            disallowedZeroLimit.limit = 0
            await #expect(throws: SearchFilesIntentError.contentSearchNotAllowed) {
                _ = try await disallowedZeroLimit.perform()
            }
            disallow()
            #expect(env.daemon.greps.isEmpty)
            #expect(env.daemon.searches.isEmpty)

            let allow = allowContentSearch(true)
            defer { allow() }

            for item in all {
                let intent = RunSavedSearchIntent()
                intent.savedSearch = SavedSearchEntity(id: item.id, name: item.name)
                intent.limit = 25
                let files = try #require(try await intent.perform().value)
                #expect(files.map(\.fileURL) == [URL(fileURLWithPath: swiftFile)])
            }
            #expect(env.daemon.greps.count == 5)
            #expect(env.daemon.greps[0].mode == .literal)
            #expect(env.daemon.greps[0].q == "limit:25 ext:swift")
            #expect(env.daemon.greps[1].mode == .symbol)
            #expect(env.daemon.greps[2].mode == .literal)
        }

        @Test func runSavedSearchIntentThrowsForUnknownSavedSearchID() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let savedBackend = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = savedBackend } }
            let restore = withSavedSearches([])
            defer { restore() }

            let intent = RunSavedSearchIntent()
            intent.savedSearch = SavedSearchEntity(id: UUID(), name: "Missing")
            intent.limit = 10

            await #expect(throws: SearchFilesIntentError.savedSearchNotFound) {
                _ = try await intent.perform()
            }
            #expect(env.daemon.searches.isEmpty)
            #expect(env.daemon.greps.isEmpty)

            let err = SearchFilesIntentError.savedSearchNotFound
            let localized = String(localized: err.localizedStringResource)
            #expect(!localized.isEmpty)
            #expect(err.errorDescription == localized)
        }

        @Test func runSavedSearchIntentHandlesEmptyQueryZeroLimitAndGrepDedup() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let first = env.file("First.swift", "let x = 1")
            let second = env.file("Second.swift", "let x = 2")
            env.daemon.onGrep = { _, _, _ in
                Wire.grep([(first, [(1, "let x = 1")]), (first, [(2, "let y = 1")]), (second, [(1, "let x = 2")])])
            }
            let savedBackend = SearchFilesIntent.backendFactory.withLock { current in
                let old = current
                current = { env.daemon }
                return old
            }
            defer { SearchFilesIntent.backendFactory.withLock { $0 = savedBackend } }

            let blankSaved = SavedSearch(id: UUID(), name: "Blank", query: "   ", mode: .names)
            let grepSaved = SavedSearch(id: UUID(), name: "Content", query: "let", mode: .content)
            let quotedLimitPattern = SavedSearch(id: UUID(), name: "Quoted Limit", query: #"TODO "limit:5""#, mode: .content)
            let explicitZeroGrep = SavedSearch(id: UUID(), name: "Zero Limit", query: "TODO limit:0", mode: .content)
            let inlineZeroGrep = SavedSearch(id: UUID(), name: "Inline Zero", query: "limit:0 grep:TODO", mode: .names)
            let restoreSearches = withSavedSearches([blankSaved, grepSaved, quotedLimitPattern, explicitZeroGrep, inlineZeroGrep])
            defer { restoreSearches() }
            let allow = allowContentSearch(true)
            defer { allow() }

            let zeroLimitIntent = RunSavedSearchIntent()
            zeroLimitIntent.savedSearch = SavedSearchEntity(id: grepSaved.id, name: grepSaved.name)
            zeroLimitIntent.limit = 0
            #expect(try #require(try await zeroLimitIntent.perform().value).isEmpty)

            // Quoted "limit:5" is pattern text, not a filter, so limit = 0 must still return [] without running grep.
            let quotedLimitZero = RunSavedSearchIntent()
            quotedLimitZero.savedSearch = SavedSearchEntity(id: quotedLimitPattern.id, name: quotedLimitPattern.name)
            quotedLimitZero.limit = 0
            #expect(try #require(try await quotedLimitZero.perform().value).isEmpty)

            // Explicit limit:0 returns [] consistently with ShortcutSearch (in both content and inline grep modes).
            let explicitZero = RunSavedSearchIntent()
            explicitZero.savedSearch = SavedSearchEntity(id: explicitZeroGrep.id, name: explicitZeroGrep.name)
            explicitZero.limit = 25
            #expect(try #require(try await explicitZero.perform().value).isEmpty)

            let inlineZero = RunSavedSearchIntent()
            inlineZero.savedSearch = SavedSearchEntity(id: inlineZeroGrep.id, name: inlineZeroGrep.name)
            inlineZero.limit = 25
            #expect(try #require(try await inlineZero.perform().value).isEmpty)

            let emptyIntent = RunSavedSearchIntent()
            emptyIntent.savedSearch = SavedSearchEntity(id: blankSaved.id, name: blankSaved.name)
            emptyIntent.limit = 10
            #expect(try #require(try await emptyIntent.perform().value).isEmpty)
            #expect(env.daemon.searches.isEmpty)
            #expect(env.daemon.greps.isEmpty)

            let cappedGrep = RunSavedSearchIntent()
            cappedGrep.savedSearch = SavedSearchEntity(id: grepSaved.id, name: grepSaved.name)
            cappedGrep.limit = 1
            let cappedFiles = try #require(try await cappedGrep.perform().value)
            #expect(cappedFiles.map(\.fileURL) == [URL(fileURLWithPath: first)])
        }
    }
}
