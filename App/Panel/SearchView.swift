import FSearchKit
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// The global shortcut that shows the panel; ⌥ Space unless the user changed it.
    static let togglePanel = Self("togglePanel", default: .init(.space, modifiers: [.option]))
}

/// Observable holder for the panel's selection state and focus trigger, letting
/// ``PanelController`` reuse a single ``SearchView`` hosting view across reopens.
@MainActor @Observable
final class PanelViewState {
    var state: PanelState
    var focusTrigger = 0
    var savedSearches: [SavedSearch] = []

    init(state: PanelState = PanelState(), savedSearches: [SavedSearch] = []) {
        self.state = state
        self.savedSearches = savedSearches
    }

    func resume(_ resumed: PanelState) {
        state = resumed
    }

    /// Requests search-field focus after the panel has been activated and presented.
    func requestFocus() {
        focusTrigger += 1
    }
}

/// Coordinates deferred keyboard focus between the panel's search field and the FSearch menu's filter field.
///
/// Both fields defer claiming focus by one main-queue turn so AppKit finishes attaching or detaching the
/// underlying `NSTextField` and any synchronous focus resignation completes first. Separate per-field
/// generations cancel stale callbacks on rapid toggles without depending on SwiftUI's callback order
/// between `SearchView.onChange` and `AppMenuView.onAppear`/`onDisappear`.
@MainActor
final class PanelFocusCoordinator {
    typealias Scheduler = (@escaping @MainActor () -> Void) -> Void

    private let schedule: Scheduler
    private var searchGeneration: UInt64 = 0
    private var menuGeneration: UInt64 = 0

    init(schedule: @escaping Scheduler = { block in DispatchQueue.main.async { block() } }) {
        self.schedule = schedule
    }

    /// Defers search-field focus to the next main-queue turn, skipping if superseded, hidden, or if the menu opened.
    func requestSearchFocus(
        isVisible: @escaping @MainActor () -> Bool,
        isMenuOpen: @escaping @MainActor () -> Bool,
        setFocused: @escaping @MainActor (Bool) -> Void
    ) {
        searchGeneration &+= 1
        let token = searchGeneration
        schedule { [weak self] in
            guard let self, self.searchGeneration == token, isVisible(), !isMenuOpen() else { return }
            setFocused(true)
        }
    }

    /// Handles `menu.isOpen` changing in ``SearchView``: opening resigns search-field focus immediately
    /// (invalidating any pending search-field claim); closing schedules deferred restoration.
    func handleMenuOpenChanged(
        _ isOpen: Bool,
        isVisible: @escaping @MainActor () -> Bool,
        isMenuOpen: @escaping @MainActor () -> Bool,
        setSearchFocused: @escaping @MainActor (Bool) -> Void
    ) {
        if isOpen {
            searchGeneration &+= 1
            setSearchFocused(false)
        } else {
            requestSearchFocus(isVisible: isVisible, isMenuOpen: isMenuOpen, setFocused: setSearchFocused)
        }
    }

    /// Defers menu filter-field focus to the next main-queue turn, skipping if superseded or if the menu closed.
    func requestMenuFocus(
        isMenuOpen: @escaping @MainActor () -> Bool,
        setFocused: @escaping @MainActor (Bool) -> Void
    ) {
        menuGeneration &+= 1
        let token = menuGeneration
        schedule { [weak self] in
            guard let self, self.menuGeneration == token, isMenuOpen() else { return }
            setFocused(true)
        }
    }

    /// Resigns menu filter-field focus and invalidates any pending menu-field claim when the menu disappears.
    func clearMenuFocus(setFocused: @escaping @MainActor (Bool) -> Void) {
        menuGeneration &+= 1
        setFocused(false)
    }
}

/// The panel's contents: the search field, the rows (files, commands, saved searches, fallbacks) and the key hints.
///
/// Rows follow ``PanelRows``: files first, then app commands, then saved searches, then the two fallbacks.
struct SearchView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.accessibilityStyleOverride) private var styleOverride
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Bindable var model: SearchModel
    /// The keyboard state, reduced by ``PanelState/reduce(_:)``.
    @Bindable var viewState: PanelViewState
    @FocusState private var focused: Bool
    @State private var focusCoordinator: PanelFocusCoordinator
    /// A result key pressed before the rows answered the query, run once they do.
    let held: HeldKeyBox
    /// Keys from outside the view: ↑/↓ pressed in Quick Look.
    let keys: PanelKeyFeed
    /// Where the rows are laid out, for ⌘K's menu.
    let geometry: PanelGeometry
    /// The FSearch menu (⌘/ or the footer's gear), owned by the controller.
    let menu: AppMenuState
    /// Whether the panel is on screen; a hidden panel never replays a held key.
    let isVisible: () -> Bool
    /// What ↵ does on the selected row, remembered per row.
    @State private var revealCache = RevealCache()
    private let injectedApp: AppState?
    let onEffect: (PanelEffect, [ResultItem]) -> Void
    let onSelect: (Int) -> Void
    let onCommand: (AppCommand) -> Void
    var onSavedSearch: (SavedSearch) -> Void = { _ in }

    init(
        model: SearchModel, viewState: PanelViewState, held: HeldKeyBox, keys: PanelKeyFeed, geometry: PanelGeometry,
        menu: AppMenuState, isVisible: @escaping () -> Bool,
        focusCoordinator: PanelFocusCoordinator = PanelFocusCoordinator(),
        onEffect: @escaping (PanelEffect, [ResultItem]) -> Void, onSelect: @escaping (Int) -> Void,
        onCommand: @escaping (AppCommand) -> Void,
        onSavedSearch: @escaping (SavedSearch) -> Void = { _ in },
        app: AppState? = nil
    ) {
        self.model = model
        self.viewState = viewState
        _focusCoordinator = State(initialValue: focusCoordinator)
        self.held = held
        self.keys = keys
        self.geometry = geometry
        self.menu = menu
        self.isVisible = isVisible
        self.injectedApp = app
        self.onEffect = onEffect
        self.onSelect = onSelect
        self.onCommand = onCommand
        self.onSavedSearch = onSavedSearch
    }

    init(
        model: SearchModel, state: PanelState, held: HeldKeyBox, keys: PanelKeyFeed, geometry: PanelGeometry,
        menu: AppMenuState, isVisible: @escaping () -> Bool,
        focusCoordinator: PanelFocusCoordinator = PanelFocusCoordinator(),
        onEffect: @escaping (PanelEffect, [ResultItem]) -> Void, onSelect: @escaping (Int) -> Void,
        onCommand: @escaping (AppCommand) -> Void,
        onSavedSearch: @escaping (SavedSearch) -> Void = { _ in },
        app: AppState? = nil
    ) {
        self.init(
            model: model, viewState: PanelViewState(state: state), held: held, keys: keys, geometry: geometry, menu: menu,
            isVisible: isVisible, focusCoordinator: focusCoordinator, onEffect: onEffect, onSelect: onSelect, onCommand: onCommand,
            onSavedSearch: onSavedSearch, app: app)
    }

    private func panelRows(files: Int) -> PanelRows {
        PanelRows(files: files, query: model.query, mode: model.mode, savedSearches: viewState.savedSearches)
    }

    private var resolvedApp: AppState { injectedApp ?? app }

    private var selection: Int { viewState.state.selection }

    private var a11y: AccessibilityStyle {
        AccessibilityStyle.resolved(
            override: styleOverride, reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
    }

    /// The file rows: recents for an empty query, the search results otherwise.
    private var shown: [ResultItem] {
        // Reading the generation makes a trash or open re-read the recents.
        _ = resolvedApp.recentsGeneration
        return model.query.isEmpty && model.mode == .names
            ? resolvedApp.recents.entries.map {
                .file(Hit(path: $0.path, kind: $0.isDirectory ? "dir" : "file", size: 0, mtime: 0, score: 0))
            }
            : model.items
    }

    /// Content and symbol rows highlight the pattern, not the filters.
    private var highlightQuery: String {
        if model.mode != .names { return QuerySplit.split(model.query).pattern }
        return QuerySplit.contentSearch(model.query)?.pattern ?? model.query
    }

    var body: some View {
        let shown = self.shown
        let rows = panelRows(files: shown.count)
        let highlightQuery = self.highlightQuery
        let showsLines: Bool = if case .line = shown.first { true } else { false }
        let selectedItem = shown.indices.contains(selection) ? shown[selection] : nil
        let selectedRevealsOnReturn = selectedItem.map { revealCache.revealsOnReturn($0, editor: app.editor) } ?? false
        let selectedOpensAtLine = selectedItem.map { revealCache.opensAtLine($0, editor: app.editor) } ?? false
        let footer = PanelInput.footerHints(
            selection: selection, shown: shown, rows: rows, revealsOnReturn: selectedRevealsOnReturn, opensAtLine: selectedOpensAtLine)
        let commandsStart = shown.count
        let savedStart = commandsStart + rows.commands.count
        let fallbacksStart = savedStart + rows.savedSearches.count
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                if model.mode != .names {
                    let modeTitle = model.mode == .content ? String(localized: "Inside files") : String(localized: "Definitions")
                    Text(modeTitle)
                        .font(.caption).padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Color.primary.opacity(a11y.chipFillOpacity), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(a11y.chipStrokeOpacity > 0 ? Color.primary.opacity(a11y.chipStrokeOpacity) : .clear)
                        )
                        .accessibilityIdentifier("searchModeChip")
                        .accessibilityLabel("Search mode: \(modeTitle)")
                        .accessibilityHint("Press Backspace in an empty search field to clear")
                }
                TextField("Search files", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 17))
                    .focused($focused)
                    .accessibilityIdentifier("searchField")
                    .onChange(of: model.query) {
                        viewState.state.selection = 0
                        held.key.cancel()  // a key held for the old query never runs on the new one
                        Task { await model.refresh() }
                    }
                if app.debugMode {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(a11y.selectionStrokeOpacity)))
                        .help("Debug mode")
                        .accessibilityIdentifier("debugModeIndicator")
                        .accessibilityLabel("Debug mode active")
                }
            }
            .padding(14)
            .onPanelFrame { geometry.field = $0 }
            DaemonMessageLine(model: model, daemon: app.daemon)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if case .failed(.daemon) = model.phase {
                        } else {
                            PhaseMessage(model: model, daemon: app.daemon)
                        }
                        if QuerySyntax.isCheatSheet(model.query) {
                            cheatSheet
                        }
                        if !shown.isEmpty {
                            section(model.query.isEmpty ? "Recent" : (showsLines ? "Inside files" : "Files"))
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                                ResultRow(item: item, query: highlightQuery, selected: i == selection) { onEffect(.open(i), shown) }
                                    .id(item.id)
                                    .onPanelFrame { geometry.rows[item.id] = $0 }
                                    .onDisappear { geometry.rows[item.id] = nil }
                                    .onTapGesture(count: 2) { onEffect(.open(i), shown) }
                                    .onTapGesture { viewState.state.selection = i }
                                    .draggable(URL(fileURLWithPath: item.path))
                            }
                        }
                        // Below the files, so ↵ after "set" still opens the top file.
                        if !rows.commands.isEmpty {
                            section(verbatim: "FSearch")
                            ForEach(Array(rows.commands.enumerated()), id: \.element.id) { i, c in
                                fallback(verbatim: c.title, c.symbol, selected: selection == commandsStart + i) { onCommand(c) }
                                    .accessibilityIdentifier("command-\(c.id)")
                                    .id("command-\(c.id)")
                            }
                        }
                        if !rows.savedSearches.isEmpty {
                            section("Saved Searches")
                            ForEach(Array(rows.savedSearches.enumerated()), id: \.element.id) { i, saved in
                                fallback(verbatim: DisplaySafe.name(saved.name), "bookmark", selected: selection == savedStart + i) {
                                    onSavedSearch(saved)
                                }
                                .accessibilityIdentifier("saved-\(saved.id.uuidString)")
                                .id("saved-\(saved.id.uuidString)")
                            }
                        }
                        if rows.hasFallbacks {
                            // UI tests press ↵ on a fallback only once the search is done and the row is selected.
                            section("Use “\(model.query)” with…")
                                .accessibilityIdentifier("fallbacks")
                                .accessibilityValue(Text(verbatim: model.phase == .loading ? "searching" : "done"))
                            fallback("Search inside files", "doc.text.magnifyingglass", selected: selection == fallbacksStart) {
                                switchMode(.content)
                            }
                            .accessibilityIdentifier("fallback-content")
                            .id("fallback-content")
                            fallback("Find definitions", "function", selected: selection == fallbacksStart + 1) {
                                switchMode(.symbols)
                            }
                            .accessibilityIdentifier("fallback-symbols")
                            .id("fallback-symbols")
                        }
                    }
                    .padding(.bottom, 6)
                }
                .onPanelFrame { geometry.list = $0 }
                // The keyboard selection stays in view (anchor nil: the least scrolling).
                .onChange(of: viewState.state.selection) {
                    let current = self.shown
                    let currentRows = panelRows(files: current.count)
                    if let id = PanelInput.rowID(at: viewState.state.selection, shown: current, rows: currentRows) { proxy.scrollTo(id) }
                }
                // Scroll back to the selected top row when a new query/mode answer lands even if selection stayed 0.
                .onChange(of: PanelInput.answer(model)) { old, new in
                    guard old.query != new.query || old.mode != new.mode else { return }
                    let current = self.shown
                    let currentRows = panelRows(files: current.count)
                    if let id = PanelInput.rowID(at: viewState.state.selection, shown: current, rows: currentRows) { proxy.scrollTo(id) }
                }
            }
            Divider()
            HStack(spacing: 14) {
                AppMenuButton(menu: menu)
                if let err = app.actionError {
                    Text(err).foregroundStyle(.red).lineLimit(1).accessibilityIdentifier("actionError")
                    Spacer(minLength: 0)
                } else {
                    if app.debugMode, let us = model.lastTookUs {
                        let ms = String(format: "%.1f", Double(us) / 1000)
                        Text("\(ms) ms · \(model.items.count) results").foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    switch footer {
                    case .none:
                        EmptyView()
                    case .command:
                        hint("Open", "↵")
                    case .fallback:
                        hint("Search", "↵")
                    case .launchable:
                        hint("Reveal in Finder", "↵")
                        Text("⌘K → Open to launch").foregroundStyle(.secondary).lineLimit(1).accessibilityIdentifier("launchHint")
                        hint("Actions", "⌘K")
                    case let .file(openAtLine):
                        hint(openAtLine ? "Open at line" : "Open", "↵")
                        hint("Reveal in Finder", "⌘↵")
                        hint("Actions", "⌘K")
                    }
                }
            }
            .font(.system(size: 12)).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 680, height: 460)
        .panelSurface(cornerRadius: 16, material: .regularMaterial, style: a11y)
        .respectingReduceMotion(a11y.suppressesAnimations)
        .coordinateSpace(.named(PanelGeometry.space))
        .onAppear { focusSearchField() }
        .onChange(of: viewState.focusTrigger) { focusSearchField() }
        .onChange(of: viewState.state.selection) { onSelect(viewState.state.selection) }
        // Clamp selection if rows shrink (e.g. trashing the last row or deleted Recents).
        .onChange(of: rows.count) { _, count in
            let clamped = count > 0 ? min(max(0, viewState.state.selection), count - 1) : 0
            if viewState.state.selection != clamped { viewState.state.selection = clamped }
        }
        // An open preview follows the selected file only while the panel is visible and owns Quick Look.
        .onChange(of: PanelInput.previewPath(at: selection, shown: shown, rows: rows)) { _, path in
            guard isVisible(), QuickLookSource.shared.owner == nil || QuickLookSource.shared.owner is PanelController.Panel else { return }
            QuickLookSource.shared.follow(path.map(FileActions.url))
        }
        // ↑/↓ pressed in Quick Look, which holds the keyboard while it is up.
        .onChange(of: keys.last) { if isVisible() && !menu.isOpen, let k = keys.last?.key { act(k) } }
        .onChange(of: model.mode) { held.key.cancel() }
        .onReceive(
            NotificationCenter.default
                .publisher(for: SavedSearchStore.didChangeNotification, object: resolvedApp.savedSearches)
                .receive(on: DispatchQueue.main)
        ) { _ in
            viewState.savedSearches = resolvedApp.savedSearches.load()
        }
        .overlay(alignment: .bottomLeading) {
            AppMenuOverlay(menu: menu, focusCoordinator: focusCoordinator) { AppMenuActions.run($0, app: app) }
        }
        // Opening the menu resigns search-field focus immediately; closing defers restoration until teardown finishes.
        .onChange(of: menu.isOpen) { _, open in
            focusCoordinator.handleMenuOpenChanged(
                open, isVisible: { isVisible() }, isMenuOpen: { menu.isOpen }, setSearchFocused: { focused = $0 })
        }
        // The results for the query in the box arrived: run a key held for them.
        .onChange(of: PanelInput.answer(model)) { old, new in
            geometry.rowsChanged(keeping: Set(self.shown.map(\.id)))
            let k = PanelInput.rowsChanged(
                from: old, to: new, selection: &viewState.state.selection, held: &held.key, model: model,
                visible: isVisible() && !menu.isOpen)
            guard let k else { return }
            if PanelInput.replaysAfterLayout(k) {
                // Unless the panel was hidden, the menu opened, or the query/results changed in the meantime.
                let (query, mode) = (model.query, model.mode)
                DispatchQueue.main.async {
                    if PanelInput.canReplayDeferred(
                        query: query, mode: mode, answer: new, model: model, visible: isVisible() && !menu.isOpen)
                    {
                        act(k)
                    }
                }
            } else {
                act(k)
            }
        }
        // .repeat: holding ↓/↑ keeps moving (PanelInput ignores other repeats).
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
    }

    /// "?" in the field: the query syntax instead of results.
    private var cheatSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            section("Query syntax")
            ForEach(QuerySyntax.cheatSheet, id: \.syntax) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: row.syntax).font(.system(size: 13, design: .monospaced)).frame(width: 220, alignment: .leading)
                    Text(row.meaning).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 3)
            }
        }
        .accessibilityIdentifier("cheatSheet")
    }

    private func section(_ t: LocalizedStringKey) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func section(verbatim t: String) -> some View {
        Text(verbatim: t).font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func fallback(_ t: LocalizedStringKey, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        fallbackRow(Text(t), icon, selected: selected, action: action)
    }

    private func fallback(verbatim t: String, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        fallbackRow(Text(verbatim: t), icon, selected: selected, action: action)
    }

    private func fallbackRow(_ label: Text, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 22).accessibilityHidden(true); label
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .selectionHighlight(selected: selected, cornerRadius: 8, style: a11y)
        .contentShape(Rectangle()).onTapGesture(perform: action)
        // A container (its Text stays findable) whose value says whether ↵ would run it.
        .accessibilityElement(children: .contain)
        .accessibilityValue(Text(verbatim: selected ? "selected" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        // VoiceOver's press runs it too, as a click does.
        .accessibilityAction(.default, action)
    }

    private func hint(_ t: LocalizedStringKey, _ k: String) -> some View {
        let strokeColor: Color = a11y.increasedContrast ? .primary : .secondary
        return HStack(spacing: 4) {
            Text(t).lineLimit(1)
            Text(verbatim: k).lineLimit(1).padding(.horizontal, 5)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(strokeColor.opacity(a11y.hintStrokeOpacity)))
        }
    }

    /// Defers text-field focus to the next main-queue turn so synchronous panel
    /// activation and presentation finish first (e.g. when opened by the global
    /// shortcut). Skips if the panel hid or the FSearch menu opened meanwhile.
    private func focusSearchField() {
        focusCoordinator.requestSearchFocus(isVisible: { isVisible() }, isMenuOpen: { menu.isOpen }, setFocused: { focused = $0 })
    }

    /// Re-runs the current query in another mode (the fallback rows).
    private func switchMode(_ m: SearchMode) {
        model.mode = m
        viewState.state.selection = 0
        Task { await model.refresh() }
    }

    /// Routes a key press through ``PanelInput`` and ``PanelState/reduce(_:)``, then performs the effect.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        handle(PanelInput.Press(press, event: NSApp.currentEvent))
    }

    /// Routes an input press through the FSearch menu, ``PanelInput``, external-open guard, and ``PanelState/reduce(_:)``.
    func handle(_ p: PanelInput.Press) -> KeyPress.Result {
        // ⌘/, and every key while the FSearch menu is open, go to the menu.
        if let r = menu.handle(p, run: { AppMenuActions.run($0, app: resolvedApp) }) { return r }
        guard let key = PanelInput.key(for: p, queryIsEmpty: model.query.isEmpty) else {
            return PanelInput.swallows(p) ? .handled : .ignored
        }
        // Right after another app opened the panel, ↵ and the ⌘ shortcuts may be meant for that app.
        if PanelInput.ignoresActivation(key, held: held, at: held.uptime()) { return .handled }
        // A result key waits for results that answer the query in the box.
        if let now = PanelInput.gate(key, held: &held.key, model: model) { act(now) }
        return .handled
    }

    private func act(_ key: PanelKey) {
        let shown = self.shown
        let rows = panelRows(files: shown.count)
        viewState.state.query = model.query; viewState.state.mode = model.mode
        viewState.state.count = rows.count; viewState.state.files = shown.count
        let effect = viewState.state.reduce(key)
        // A query change refreshes through .onChange; only a mode change alone needs it here.
        let modeChanged = model.mode != viewState.state.mode
        let queryChanged = model.query != viewState.state.query
        model.query = viewState.state.query; model.mode = viewState.state.mode
        if modeChanged && !queryChanged { Task { await model.refresh() } }
        switch PanelInput.route(effect, rows: rows) {
        case let .perform(e): onEffect(e, shown)
        case let .switchMode(m): switchMode(m)
        case let .runCommand(c): onCommand(c)
        case let .runSavedSearch(saved): onSavedSearch(saved)
        case .ignore: break
        }
    }
}

extension View {
    /// Reports the view's frame in the panel's coordinates (``PanelGeometry``) whenever it changes.
    fileprivate func onPanelFrame(_ action: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(PanelGeometry.space))
        } action: { frame in
            action(frame)
        }
    }
}

/// What the panel says instead of results. Observes the daemon directly
/// (AppState doesn't forward its changes), so the text changes when the
/// restarts run out.
private struct PhaseMessage: View {
    @Bindable var model: SearchModel
    @ObservedObject var daemon: DaemonManager

    var body: some View {
        if let msg = UserMessage.forPhase(model.phase, helperGaveUp: daemon.isUnresponsive) {
            Text(msg).foregroundStyle(.secondary).padding(16)
        }
    }
}
