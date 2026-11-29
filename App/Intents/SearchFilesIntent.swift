import AppIntents
import FSearchKit
import Foundation
import Synchronization

/// Search scope exposed to Apple Shortcuts' "Search Files" action.
enum SearchModeOption: String, AppEnum {
    case names
    case content
    case symbols

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Search Mode"
    static let caseDisplayRepresentations: [SearchModeOption: DisplayRepresentation] = [
        .names: DisplayRepresentation(title: "File Names", subtitle: "Match file and folder names"),
        .content: DisplayRepresentation(title: "Inside Files", subtitle: "Search text inside files"),
        .symbols: DisplayRepresentation(title: "Definitions", subtitle: "Find symbol definitions in code"),
    ]

    /// Maps the AppEnum choice onto `FSearchKit.SearchMode`.
    var searchMode: SearchMode {
        switch self {
        case .names: .names
        case .content: .content
        case .symbols: .symbols
        }
    }
}

/// Why a Search Files run was refused before reaching the daemon.
enum SearchFilesIntentError: Error, Equatable, LocalizedError, CustomLocalizedStringResourceConvertible {
    /// Inside Files, Definitions or a content filter while the Settings opt-in is off.
    case contentSearchNotAllowed
    /// The selected saved search or preset no longer exists.
    case savedSearchNotFound

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .contentSearchNotAllowed:
            "Shortcuts can't search inside files or find definitions. To allow it, open FSearch Settings and turn on “Allow Shortcuts to search inside files”."
        case .savedSearchNotFound:
            "The selected saved search could not be found."
        }
    }

    var errorDescription: String? { String(localized: localizedStringResource) }
}

/// Shortcuts action that queries the fsearch daemon in the background and returns matching files.
///
/// Content and definition searches need the Settings opt-in (``allowContentSearchKey``, off by default): the action runs
/// unattended for any shortcut, including imported ones, and the daemon reads files with FSearch's Full Disk Access.
struct SearchFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Files"
    static let description = IntentDescription(
        "Search indexed files on your Mac by name, file contents, or symbol definitions using FSearch.",
        categoryName: "Search",
        searchKeywords: ["fsearch", "find", "files", "grep", "symbols"]
    )
    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Query",
        description: "Text or FSearch filters such as ext:pdf, in:~/Developer, or mtime:<7d.",
        requestValueDialog: IntentDialog("What files do you want to search for?")
    )
    var query: String

    @Parameter(title: "Search In", default: .names)
    var mode: SearchModeOption

    @Parameter(title: "Limit", default: 50, controlStyle: .stepper, inclusiveRange: (1, 1000))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Search \(\.$mode) for \(\.$query)") {
            \.$limit
        }
    }

    /// Creates the default daemon connection using this process's launch options.
    static func defaultBackend() -> SearchBackend {
        DaemonClient(socketPath: LaunchOptions.current.socketPath)
    }

    /// Seam allowing unit tests to supply a fake backend without touching the user's daemon socket.
    static let backendFactory = Mutex<@Sendable () -> SearchBackend>({ defaultBackend() })

    /// Defaults key for the Settings toggle that lets Shortcuts search inside files (off by default).
    static let allowContentSearchKey = "allowShortcutsContentSearch"
    /// The Settings toggle's title; the refusal error names it too.
    static let allowContentSearchTitle: LocalizedStringResource = "Allow Shortcuts to search inside files"

    /// Whether `defaults` has the content-search opt-in turned on.
    static func contentSearchAllowed(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: allowContentSearchKey)
    }

    /// Seam for the opt-in; reads the app's settings store (the same one Settings writes).
    static let contentSearchAllowed = Mutex<@Sendable () -> Bool>({ contentSearchAllowed(in: AppDefaults.store) })

    init() {}

    /// Returns the matches as file URLs only; FSearch never preloads their contents into the result.
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        if ShortcutSearch.readsFileContents(query: query, mode: mode.searchMode), !Self.contentSearchAllowed.withLock({ $0 })() {
            throw SearchFilesIntentError.contentSearchNotAllowed
        }
        let backend = Self.backendFactory.withLock { $0 }()
        let paths = try await ShortcutSearch.run(query: query, mode: mode.searchMode, limit: limit, backend: backend)
        let files = paths.map { IntentFile(fileURL: URL(fileURLWithPath: $0)) }
        return .result(value: files)
    }
}

/// A saved search or built-in preset exposed to Shortcuts.
struct SavedSearchEntity: AppEntity, Equatable, Hashable, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Search"
    static let defaultQuery = SavedSearchEntityQuery()

    let id: UUID
    let name: String

    init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    init(_ saved: SavedSearch) {
        self.id = saved.id
        self.name = saved.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }
}

/// Resolves and searches built-in presets and user saved searches for Shortcuts.
struct SavedSearchEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [SavedSearchEntity] {
        let byID = Dictionary(
            RunSavedSearchIntent.savedSearchesFactory.withLock { $0 }().map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return identifiers.compactMap { byID[$0].map(SavedSearchEntity.init) }
    }

    func entities(matching string: String) async throws -> [SavedSearchEntity] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = RunSavedSearchIntent.savedSearchesFactory.withLock { $0 }()
        guard !trimmed.isEmpty else { return all.map(SavedSearchEntity.init) }
        return all.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }.map(SavedSearchEntity.init)
    }

    func suggestedEntities() async throws -> [SavedSearchEntity] {
        RunSavedSearchIntent.savedSearchesFactory.withLock { $0 }().map(SavedSearchEntity.init)
    }
}

/// Shortcuts action that executes a saved search or built-in preset and returns matching files.
///
/// Enforces the same content-search opt-in as ``SearchFilesIntent`` before touching the daemon.
struct RunSavedSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Saved Search"
    static let description = IntentDescription(
        "Run a saved FSearch query or preset and return matching files.",
        categoryName: "Search",
        searchKeywords: ["fsearch", "saved", "search", "preset", "files"]
    )
    static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Saved Search",
        requestValueDialog: IntentDialog("Which saved search do you want to run?")
    )
    var savedSearch: SavedSearchEntity

    @Parameter(title: "Limit", default: 50, controlStyle: .stepper, inclusiveRange: (1, 1000))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$savedSearch)") {
            \.$limit
        }
    }

    /// Loads built-in presets followed by user saved searches from `defaults`.
    static func defaultSavedSearches(defaults: UserDefaults = AppDefaults.store) -> [SavedSearch] {
        SavedSearch.builtInPresets + SavedSearchStore(defaults: defaults).load()
    }

    /// Seam allowing unit tests to supply saved searches without touching real `UserDefaults`.
    static let savedSearchesFactory = Mutex<@Sendable () -> [SavedSearch]>({ defaultSavedSearches() })

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        guard let saved = Self.savedSearchesFactory.withLock({ $0 })().first(where: { $0.id == savedSearch.id }) else {
            throw SearchFilesIntentError.savedSearchNotFound
        }
        let contentAllowed = SearchFilesIntent.contentSearchAllowed.withLock({ $0 })()
        if !contentAllowed && ShortcutSearch.readsFileContents(query: saved.query, mode: saved.mode) {
            throw SearchFilesIntentError.contentSearchNotAllowed
        }
        let compiled = SearchWindowQuery.compile(
            rawQuery: saved.query,
            mode: saved.mode,
            options: saved.options,
            chips: saved.chips,
            defaultLimit: max(1, limit)
        )
        if case .grep = compiled, !contentAllowed {
            throw SearchFilesIntentError.contentSearchNotAllowed
        }
        let explicitLimit = Self.explicitLimit(for: saved)
        let outputCap =
            explicitLimit.map { min(max(0, $0), ShortcutSearch.maxLimit) }
            ?? min(max(0, limit), ShortcutSearch.maxLimit)
        guard outputCap > 0 else {
            return .result(value: [])
        }
        let paths: [String]
        switch compiled {
        case .empty:
            paths = []
        case let .names(query, effectiveLimit, clientFilter):
            guard contentAllowed || QuerySplit.contentSearch(query) == nil else {
                throw SearchFilesIntentError.contentSearchNotAllowed
            }
            let backend = SearchFilesIntent.backendFactory.withLock { $0 }()
            if let clientFilter {
                let fetchLimit = explicitLimit == nil ? ShortcutSearch.maxLimit : effectiveLimit
                let rawPaths = try await ShortcutSearch.runNames(
                    query: query, limit: fetchLimit, backend: backend)
                paths = Array(rawPaths.filter { clientFilter.matches(path: $0) }.prefix(outputCap))
            } else {
                paths = try await ShortcutSearch.runNames(
                    query: query, limit: outputCap, backend: backend)
            }
        case let .grep(filters, pattern, grepMode, _):
            let backend = SearchFilesIntent.backendFactory.withLock { $0 }()
            let reply = try await backend.grep(q: filters, pattern: pattern, mode: grepMode)
            paths = Self.deduped(reply.files.map(\.path), limit: outputCap)
        }
        return .result(value: paths.map { IntentFile(fileURL: URL(fileURLWithPath: $0)) })
    }

    /// Reads an explicit `limit:` filter from the parsed filter portion of `saved.query` (ignoring quoted content patterns).
    private static func explicitLimit(for saved: SavedSearch) -> Int? {
        let trimmed = saved.query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch saved.mode {
        case .names:
            if let inline = QuerySplit.contentSearch(trimmed) {
                return QuerySplit.limit(inline.q)
            }
            return QuerySplit.limit(trimmed)
        case .content, .symbols:
            return QuerySplit.limit(QuerySplit.split(trimmed).filters)
        }
    }

    private static func deduped(_ paths: [String], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var seen: Set<String> = []
        var out: [String] = []
        out.reserveCapacity(min(paths.count, limit))
        for path in paths where seen.insert(path).inserted {
            out.append(path)
            if out.count == limit { break }
        }
        return out
    }
}

/// Exposes FSearch's actions to Shortcuts and Spotlight.
struct FSearchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SearchFilesIntent(),
            phrases: [
                "Search files in \(.applicationName)",
                "Find files with \(.applicationName)",
            ],
            shortTitle: "Search Files",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: RunSavedSearchIntent(),
            phrases: [
                "Run saved search in \(.applicationName)",
                "Search saved query with \(.applicationName)",
            ],
            shortTitle: "Run Saved Search",
            systemImageName: "bookmark"
        )
    }
}
