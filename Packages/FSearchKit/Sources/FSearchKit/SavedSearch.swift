import Foundation

/// A reusable search configuration (query, mode, match toggles, filter chips, and sort order) shown in the search window sidebar.
public struct SavedSearch: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Stable unique identifier.
    public let id: UUID
    /// Display name shown in the sidebar.
    public var name: String
    /// Raw query string.
    public var query: String
    /// Search mode (names, inside files, or definitions).
    public var mode: SearchMode
    /// Match toggles (match case, whole word, regex, search in path).
    public var options: SearchMatchOptions
    /// Active filter chips.
    public var chips: [SearchFilterChip]
    /// Table sort order.
    public var sort: SearchWindowSort
    /// SF Symbol name shown beside the saved search.
    public var symbol: String
    /// True for built-in presets that cannot be deleted or renamed.
    public var isBuiltIn: Bool

    /// Creates a saved search configuration.
    public init(
        id: UUID = UUID(), name: String, query: String = "", mode: SearchMode = .names,
        options: SearchMatchOptions = SearchMatchOptions(), chips: [SearchFilterChip] = [],
        sort: SearchWindowSort = .defaultSort, symbol: String = "magnifyingglass", isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.query = query
        self.mode = mode
        self.options = options
        self.chips = chips
        self.sort = sort
        self.symbol = symbol
        self.isBuiltIn = isBuiltIn
    }

    /// Built-in quick filter presets available in every search window.
    public static var builtInPresets: [SavedSearch] {
        [
            SavedSearch(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                name: String(localized: "Recent Code", bundle: .module),
                chips: [
                    SearchFilterChip(kind: .type, value: "code", title: String(localized: "Code", bundle: .module)),
                    SearchFilterChip(kind: .modified, value: "<7d", title: String(localized: "Past 7 days", bundle: .module)),
                ],
                sort: SearchWindowSort(column: .modified, direction: .descending),
                symbol: "chevron.left.forwardslash.chevron.right",
                isBuiltIn: true
            ),
            SavedSearch(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                name: String(localized: "Documents", bundle: .module),
                chips: [
                    SearchFilterChip(kind: .type, value: "doc", title: String(localized: "Documents", bundle: .module))
                ],
                sort: SearchWindowSort(column: .modified, direction: .descending),
                symbol: "doc.text",
                isBuiltIn: true
            ),
            SavedSearch(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                name: String(localized: "Images", bundle: .module),
                chips: [
                    SearchFilterChip(kind: .type, value: "image", title: String(localized: "Images", bundle: .module))
                ],
                sort: SearchWindowSort(column: .modified, direction: .descending),
                symbol: "photo",
                isBuiltIn: true
            ),
            SavedSearch(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                name: String(localized: "Large Files", bundle: .module),
                chips: [
                    SearchFilterChip(kind: .size, value: ">100mb", title: String(localized: "Over 100 MB", bundle: .module))
                ],
                sort: SearchWindowSort(column: .size, direction: .descending),
                symbol: "externaldrive",
                isBuiltIn: true
            ),
            SavedSearch(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
                name: String(localized: "Downloads", bundle: .module),
                chips: [
                    SearchFilterChip(kind: .folder, value: "~/Downloads", title: String(localized: "Downloads", bundle: .module))
                ],
                sort: SearchWindowSort(column: .modified, direction: .descending),
                symbol: "arrow.down.circle",
                isBuiltIn: true
            ),
        ]
    }

    /// Saved searches matching `query` by name, ordered with prefix matches before mid-string matches and capped to `limit`.
    ///
    /// - Parameters:
    ///   - query: The typed query string.
    ///   - saved: Candidate saved searches in store order.
    ///   - limit: Maximum number of matches to return (defaults to 5).
    /// - Returns: Matching saved searches, or `[]` when the trimmed query is shorter than
    ///   ``AppCommand/minimumQueryLength``, matches ``QuerySyntax/isCheatSheet(_:)``, or `limit <= 0`.
    public static func matches(_ query: String, in saved: [SavedSearch], limit: Int = 5) -> [SavedSearch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= AppCommand.minimumQueryLength, !QuerySyntax.isCheatSheet(query), limit > 0 else { return [] }
        var prefix: [SavedSearch] = []
        var substring: [SavedSearch] = []
        for entry in saved where entry.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            if entry.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
                prefix.append(entry)
            } else {
                substring.append(entry)
            }
        }
        return Array((prefix + substring).prefix(limit))
    }
}

/// Persists user-created ``SavedSearch`` items in `UserDefaults` as JSON.
public final class SavedSearchStore: @unchecked Sendable {
    /// The `UserDefaults` key storing the JSON-encoded saved searches.
    public static let storageKey = "savedSearches"
    /// Posted on `NotificationCenter.default` whenever the stored saved searches change.
    public static let didChangeNotification = Notification.Name("com.domfahey.fsearch.savedSearchesDidChange")

    private let defaults: UserDefaults
    private let lock = NSLock()

    /// Creates a store backed by `defaults`.
    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Loads all user-created saved searches; returns empty when unset or unreadable.
    public func load() -> [SavedSearch] {
        lock.withLock { loadLocked() }
    }

    /// Saves `searches` to `UserDefaults`.
    public func save(_ searches: [SavedSearch]) {
        lock.withLock { saveLocked(searches) }
        postDidChange()
    }

    /// Appends a new user saved search (trimmed name; ignores blank names) and persists.
    @discardableResult
    public func add(_ search: SavedSearch) -> [SavedSearch] {
        let trimmed = search.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let (result, changed) = lock.withLock { () -> ([SavedSearch], Bool) in
            guard !trimmed.isEmpty else { return (loadLocked(), false) }
            var copy = search
            copy.name = trimmed
            copy.isBuiltIn = false
            var all = loadLocked()
            all.append(copy)
            saveLocked(all)
            return (all, true)
        }
        if changed { postDidChange() }
        return result
    }

    /// Renames a user saved search by `id` (ignores blank names) and persists.
    @discardableResult
    public func rename(id: UUID, to newName: String) -> [SavedSearch] {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let (result, changed) = lock.withLock { () -> ([SavedSearch], Bool) in
            var all = loadLocked()
            guard !trimmed.isEmpty, let idx = all.firstIndex(where: { $0.id == id }) else {
                return (all, false)
            }
            all[idx].name = trimmed
            saveLocked(all)
            return (all, true)
        }
        if changed { postDidChange() }
        return result
    }

    /// Removes the user saved search with `id` and persists.
    @discardableResult
    public func delete(id: UUID) -> [SavedSearch] {
        let (result, changed) = lock.withLock { () -> ([SavedSearch], Bool) in
            var all = loadLocked()
            let before = all.count
            all.removeAll { $0.id == id }
            guard all.count != before else { return (all, false) }
            saveLocked(all)
            return (all, true)
        }
        if changed { postDidChange() }
        return result
    }

    private func loadLocked() -> [SavedSearch] {
        guard let data = defaults.data(forKey: Self.storageKey),
            let decoded = try? JSONDecoder().decode([SavedSearch].self, from: data)
        else { return [] }
        return decoded
    }

    private func saveLocked(_ searches: [SavedSearch]) {
        let userOnly = searches.filter { !$0.isBuiltIn }
        guard let data = try? JSONEncoder().encode(userOnly) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Removes all saved searches from `UserDefaults`.
    public func clear() {
        lock.withLock {
            defaults.removeObject(forKey: Self.storageKey)
        }
        postDidChange()
    }

    private func postDidChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
