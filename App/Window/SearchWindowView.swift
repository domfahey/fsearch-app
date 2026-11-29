import AppKit
import FSearchKit
import SwiftUI

/// Everything-style multi-window desktop search browser: dense sortable table, match toggles,
/// clickable filter chips, saved searches sidebar, keyboard actions, multi-select, drag-out, and Quick Look preview pane.
struct SearchWindowView: View {
    /// `UserDefaults` key storing JSON-encoded `TableColumnCustomization` across Search Windows and launches.
    static let columnCustomizationKey = "searchWindowColumns"

    @EnvironmentObject private var envApp: AppState
    @Environment(\.accessibilityStyleOverride) private var styleOverride
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Bindable var model: SearchWindowModel
    let savedStore: SavedSearchStore
    let keyBridge: SearchWindowKeyBridge?
    let onNewWindow: () -> Void
    let onTitleChange: (String) -> Void

    @State private var state: SearchWindowState
    @FocusState private var searchFocused: Bool

    private var a11y: AccessibilityStyle {
        AccessibilityStyle.resolved(
            override: styleOverride, reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency, contrast: colorSchemeContrast)
    }

    static func loadColumnCustomization(from defaults: UserDefaults) -> TableColumnCustomization<SearchWindowRow> {
        guard let data = defaults.data(forKey: columnCustomizationKey),
            let decoded = try? JSONDecoder().decode(TableColumnCustomization<SearchWindowRow>.self, from: data)
        else { return TableColumnCustomization<SearchWindowRow>() }
        return decoded
    }

    static func saveColumnCustomization(_ customization: TableColumnCustomization<SearchWindowRow>, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(customization) else { return }
        defaults.set(data, forKey: columnCustomizationKey)
    }

    private var columnCustomizationBinding: Binding<TableColumnCustomization<SearchWindowRow>> {
        Binding(
            get: { state.columnCustomization },
            set: {
                state.columnCustomization = $0
                Self.saveColumnCustomization($0, to: app.defaults)
            }
        )
    }

    #if DEBUG
        private let pickFolderOverride: (() -> String?)?
        private let indexingPollInterval: Duration
        private let injectedApp: AppState?

        var app: AppState { injectedApp ?? envApp }
        var currentWindowError: String? { state.windowError }
        var viewState: SearchWindowState { state }

        init(
            model: SearchWindowModel, savedStore: SavedSearchStore,
            keyBridge: SearchWindowKeyBridge? = nil,
            onNewWindow: @escaping () -> Void = {},
            onTitleChange: @escaping (String) -> Void = { _ in },
            selection: Set<SearchWindowRow.ID> = [],
            showSidebar: Bool = true, showPreview: Bool = true,
            windowError: String? = nil,
            pickFolderOverride: (() -> String?)? = nil,
            indexingPollInterval: Duration = .seconds(2),
            app: AppState? = nil
        ) {
            self.model = model
            self.savedStore = savedStore
            self.keyBridge = keyBridge
            self.onNewWindow = onNewWindow
            self.onTitleChange = onTitleChange
            _state = State(
                initialValue: SearchWindowState(
                    selection: selection, showSidebar: showSidebar, showPreview: showPreview, windowError: windowError))
            self.pickFolderOverride = pickFolderOverride
            self.indexingPollInterval = indexingPollInterval
            self.injectedApp = app
        }
    #else
        private let indexingPollInterval: Duration = .seconds(2)

        var app: AppState { envApp }

        init(
            model: SearchWindowModel, savedStore: SavedSearchStore,
            keyBridge: SearchWindowKeyBridge? = nil,
            onNewWindow: @escaping () -> Void = {},
            onTitleChange: @escaping (String) -> Void = { _ in }
        ) {
            self.model = model
            self.savedStore = savedStore
            self.keyBridge = keyBridge
            self.onNewWindow = onNewWindow
            self.onTitleChange = onTitleChange
            _state = State(initialValue: SearchWindowState())
        }
    #endif

    private struct SearchTrigger: Equatable {
        let query: String
        let mode: SearchMode
        let options: SearchMatchOptions
        let chips: [SearchFilterChip]
    }

    private var selectedRows: [SearchWindowRow] {
        guard !state.selection.isEmpty else { return [] }
        return model.rows.filter { state.selection.contains($0.id) }
    }

    var body: some View {
        let selected = selectedRows
        VStack(spacing: 0) {
            topSearchBar
            Divider()
            filterChipsBar
            Divider()
            HStack(spacing: 0) {
                if state.showSidebar {
                    sidebar
                    Divider()
                }
                resultsArea
                if state.showPreview {
                    Divider()
                    SearchPreviewPane(
                        selected: selected,
                        onOpen: openExplicitly,
                        onReveal: revealSelected,
                        onCopyPath: copySelectedPaths
                    )
                }
            }
            Divider()
            statusBar(selected: selected)
        }
        .background {
            ZStack {
                HostWindowReader(host: state.host)
                    .frame(width: 0, height: 0)
                keyboardShortcutsLayer(selected: selected)
                SearchWindowIndexingObserver(
                    model: model, daemon: app.daemon, pollInterval: indexingPollInterval,
                    onRefreshed: {
                        let valid = Set(model.rows.map(\.id))
                        state.selection = state.selection.intersection(valid)
                    })
            }
        }
        .respectingReduceMotion(a11y.suppressesAnimations)
        .onAppear {
            state.savedSearches = savedStore.load()
            state.columnCustomization = Self.loadColumnCustomization(from: app.defaults)
            state.tableSortOrder = SearchWindowComparator.from(model.sort)
            keyBridge?.togglePreview = { state.showPreview.toggle() }
            keyBridge?.focusSearch = { DispatchQueue.main.async { searchFocused = true } }
            keyBridge?.onTableFocusChanged = { allows in
                DispatchQueue.main.async {
                    if state.tableHasFocus != allows { state.tableHasFocus = allows }
                }
            }
            DispatchQueue.main.async { searchFocused = true }
        }
        .onDisappear {
            keyBridge?.clear()
            state.errorClearTask?.cancel()
            state.errorClearTask = nil
        }
        .onChange(of: app.savedSearchesGeneration) { _, _ in
            state.savedSearches = savedStore.load()
        }
        .onChange(of: model.query) { _, newValue in
            onTitleChange(newValue)
        }
        .onChange(of: selected.first?.path) { _, newPath in
            followQuickLookIfOwned(path: newPath)
        }
        .onChange(of: state.tableSortOrder) { _, newOrder in
            guard let first = newOrder.first else { return }
            let next = SearchWindowSort(column: first.column, direction: first.direction)
            if model.sort != next { model.sort = next }
        }
        .onChange(of: model.sort) { _, newSort in
            let next = SearchWindowComparator.from(newSort)
            if state.tableSortOrder != next { state.tableSortOrder = next }
        }
        .task(id: SearchTrigger(query: model.query, mode: model.mode, options: model.options, chips: model.chips)) {
            if !model.query.isEmpty {
                try? await Task.sleep(for: .milliseconds(60))
                if Task.isCancelled { return }
            }
            if model.query != "" || !model.chips.isEmpty { clearWindowError() }
            await model.refresh()
            let valid = Set(model.rows.map(\.id))
            state.selection = state.selection.intersection(valid)
        }
    }

    private var topSearchBar: some View {
        HStack(spacing: 6) {
            Button {
                state.showSidebar.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help("Toggle Sidebar")
            .accessibilityLabel("Toggle Sidebar")
            .accessibilityIdentifier("searchWindowToggleSidebar")

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search files, filters, or contents…", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityIdentifier("searchWindowField")
                if !model.query.isEmpty {
                    Button {
                        model.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minWidth: 140)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(a11y.increasedContrast ? a11y.surfaceStrokeOpacity : 0.16))
            )

            Picker("Mode", selection: $model.mode) {
                Text("Names").tag(SearchMode.names)
                Text("Inside Files").tag(SearchMode.content)
                Text("Definitions").tag(SearchMode.symbols)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("searchWindowModePicker")

            matchToggle(label: "Aa", help: "Match Case", isOn: $model.options.matchCase, id: "toggleMatchCase")
                .disabled(model.mode == .symbols)
            matchToggle(label: "W", help: "Whole Word", isOn: $model.options.wholeWord, id: "toggleWholeWord")
                .disabled(model.mode == .symbols)
            matchToggle(label: ".*", help: "Regular Expression", isOn: $model.options.regex, id: "toggleRegex")
                .disabled(model.mode == .symbols)
            matchToggle(label: "/", help: "Search in Path", isOn: $model.options.searchInPath, id: "toggleSearchInPath")
                .disabled(model.mode != .names)

            Button {
                state.showPreview.toggle()
            } label: {
                Image(systemName: "sidebar.right")
            }
            .help("Toggle Preview Pane")
            .accessibilityLabel("Toggle Preview Pane")
            .accessibilityIdentifier("searchWindowTogglePreview")

            Button(action: copySearchLink) {
                Image(systemName: "link")
            }
            .help("Copy Search Link")
            .accessibilityLabel("Copy Search Link")
            .accessibilityIdentifier("searchWindowCopyLink")

            Button(action: openLauncherPanel) {
                Image(systemName: "rectangle.topthird.inset.filled")
            }
            .help("Open Launcher Panel")
            .accessibilityLabel("Open Launcher Panel")
            .accessibilityIdentifier("searchWindowOpenPanel")

            Button(action: onNewWindow) {
                Image(systemName: "plus.rectangle.on.rectangle")
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("New Search Window")
            .accessibilityLabel("New Search Window")
            .accessibilityIdentifier("searchWindowNew")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func matchToggle(label: String, help: LocalizedStringKey, isOn: Binding<Bool>, id: String) -> some View {
        let base = Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(verbatim: label)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .frame(minWidth: 20, minHeight: 16)
        }
        .controlSize(.small)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(isOn.wrappedValue ? Text("On") : Text("Off"))
        .accessibilityIdentifier(id)

        if isOn.wrappedValue {
            base.buttonStyle(.borderedProminent)
        } else {
            base.buttonStyle(.bordered)
        }
    }

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chipMenu("Type", presets: SearchFilterChip.typePresets)
                chipMenu("Kind", presets: SearchFilterChip.kindPresets)
                chipMenu("Size", presets: SearchFilterChip.sizePresets)
                chipMenu("Modified", presets: SearchFilterChip.modifiedPresets)

                Menu("Folder") {
                    ForEach(SearchFilterChip.folderPresets) { chip in
                        chipMenuButton(chip)
                    }
                    Divider()
                    Button("Choose Folder…", action: chooseFolder)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button("Extension…") {
                    state.extensionInput = ""
                    state.showExtensionPopover = true
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("searchWindowExtensionButton")
                .popover(isPresented: Self.popoverBinding($state.showExtensionPopover)) {
                    SearchWindowInputPopover(
                        heading: "Filter by extension",
                        placeholder: "swift, md, pdf",
                        actionTitle: "Add",
                        text: $state.extensionInput,
                        canSubmit: SearchFilterChip.extensionChip(state.extensionInput) != nil,
                        onSubmit: applyExtensionInput
                    )
                }

                if !model.chips.isEmpty {
                    Divider().frame(height: 14)
                    ForEach(model.chips) { chip in
                        HStack(spacing: 4) {
                            Text(verbatim: chip.title)
                                .font(.caption)
                            Button {
                                model.removeChip(id: chip.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(chip.title)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(a11y.increasedContrast ? 0.24 : 0.14), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(a11y.chipStrokeOpacity > 0 ? Color.primary.opacity(a11y.chipStrokeOpacity) : .clear)
                        )
                        .accessibilityIdentifier("chip-\(chip.id)")
                    }
                }

                if !model.chips.isEmpty || model.options.hasAnyOption {
                    Button("Clear Filters") {
                        model.clearFilters()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("searchWindowClearFilters")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private func chipMenu(_ title: LocalizedStringKey, presets: [SearchFilterChip]) -> some View {
        Menu(title) {
            ForEach(presets) { chip in
                chipMenuButton(chip)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    func chipMenuButton(_ chip: SearchFilterChip) -> some View {
        let active = model.chips.contains { $0.id == chip.id }
        Button {
            model.toggleChip(chip)
        } label: {
            if active {
                Label(chip.title, systemImage: "checkmark")
            } else {
                Text(verbatim: chip.title)
            }
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Quick Filters")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(SavedSearch.builtInPresets) { preset in
                        Button {
                            applySavedSearch(preset)
                        } label: {
                            Label(preset.name, systemImage: preset.symbol)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 2)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Saved Searches")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    if state.savedSearches.isEmpty {
                        Text("No saved searches")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(state.savedSearches) { saved in
                            HStack(spacing: 4) {
                                Button {
                                    applySavedSearch(saved)
                                } label: {
                                    Label(saved.name, systemImage: saved.symbol)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    deleteSavedSearch(id: saved.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete \(saved.name)")
                            }
                            .padding(.vertical, 2)
                            .contextMenu {
                                savedSearchContextMenu(for: saved)
                            }
                            .popover(
                                isPresented: Self.popoverBinding(
                                    Binding(
                                        get: { state.renamingSavedID == saved.id },
                                        set: { if !$0 { state.renamingSavedID = nil } }
                                    ))
                            ) {
                                renameSavedSearchPopover
                            }
                        }
                    }
                    Button {
                        state.saveName = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
                        state.showSavePopover = true
                    } label: {
                        Label("Save Current Search…", systemImage: "plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 4)
                    .accessibilityIdentifier("searchWindowSaveButton")
                    .popover(isPresented: Self.popoverBinding($state.showSavePopover)) {
                        SearchWindowInputPopover(
                            heading: "Save Search",
                            placeholder: "Name",
                            actionTitle: "Save",
                            text: $state.saveName,
                            canSubmit: !state.saveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            onSubmit: saveCurrentSearch
                        )
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 195)
        .background(Color(nsColor: .controlBackgroundColor).opacity(a11y.usesOpaqueSurface ? 1 : 0.35))
        .accessibilityIdentifier("searchWindowSidebar")
    }

    private var resultsArea: some View {
        ZStack {
            Table(
                of: SearchWindowRow.self, selection: $state.selection, sortOrder: $state.tableSortOrder,
                columnCustomization: columnCustomizationBinding
            ) {
                TableColumn("Name", sortUsing: SearchWindowComparator(.name)) { row in
                    SearchWindowNameCell(row: row)
                }
                .width(min: 130, ideal: 175)
                .customizationID("name")

                TableColumn("Folder", sortUsing: SearchWindowComparator(.folder)) { row in
                    Text(verbatim: row.folder)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .width(min: 100, ideal: 145)
                .customizationID("folder")

                TableColumn("Size", sortUsing: SearchWindowComparator(.size)) { row in
                    Text(verbatim: row.sizeFormatted)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 55, ideal: 65)
                .customizationID("size")

                TableColumn("Kind", sortUsing: SearchWindowComparator(.kind)) { row in
                    Text(verbatim: row.kindLabel)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 50, ideal: 65)
                .customizationID("kind")

                TableColumn("Date Modified", sortUsing: SearchWindowComparator(.modified)) { row in
                    Text(verbatim: row.modifiedFormatted)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .width(min: 100, ideal: 115)
                .customizationID("modified")
            } rows: {
                ForEach(model.rows) { row in
                    TableRow(row)
                        .draggable(FileActions.url(row.path))
                }
            }
            .contextMenu(forSelectionType: SearchWindowRow.ID.self) { ids in
                tableContextMenu(for: ids)
            } primaryAction: { ids in
                handlePrimaryAction(ids: ids)
            }
            .accessibilityIdentifier("searchWindowTable")

            if model.rows.isEmpty {
                emptyResultsOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var emptyResultsOverlay: some View {
        VStack(spacing: 8) {
            switch model.phase {
            case .idle:
                Text("Type a query or choose a filter to search your Mac")
                    .foregroundStyle(.secondary)
            case .loading:
                ProgressView()
                    .controlSize(.small)
                Text("Searching…")
                    .foregroundStyle(.secondary)
            case .results:
                Text("No matching files")
                    .foregroundStyle(.secondary)
            case .indexing:
                ProgressView()
                    .controlSize(.small)
                Text("Indexing your disk… results will appear shortly")
                    .foregroundStyle(.secondary)
            case let .failed(error):
                SearchWindowPhaseErrorView(error: error, daemon: app.daemon)
            }
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("searchWindowEmptyOverlay")
    }

    private func statusBar(selected: [SearchWindowRow]) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: SearchWindowStatus.resultSummary(count: model.rows.count, hitCap: model.hitCap))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("searchWindowResultCount")

            if let selSummary = SearchWindowStatus.selectionSummary(selected: selected) {
                Text(verbatim: "· \(selSummary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("searchWindowSelectionSummary")
            }

            if let windowError = state.windowError {
                Text(verbatim: windowError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .accessibilityIdentifier("searchWindowError")
            }

            Spacer(minLength: 8)

            if let tookUs = model.lastTookUs {
                Text(verbatim: DebugFormat.daemonMs(tookUs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("searchWindowTiming")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// True when `responder` belongs to the results table (`NSTableView`/`NSOutlineView`),
    /// rejecting text fields/selectable preview text (`NSTextView`), Quick Look previews, and focused controls.
    static func firstResponderAllowsRowShortcuts(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        var current: NSView? = view
        while let v = current {
            if v is NSTableView { return true }
            if v is NSTextView || v is NSButton || v is NSSegmentedControl { return false }
            current = v.superview
        }
        return false
    }

    /// Suppresses real AppKit `_NSPopoverWindow` presentation while the inert unit-test host is active (ADR 0007).
    static func popoverBinding(_ value: Binding<Bool>, inert: Bool = Presentation.inert) -> Binding<Bool> {
        Binding(get: { !inert && value.wrappedValue }, set: { value.wrappedValue = $0 })
    }

    /// Row-level shortcuts (`↵`, `⌘↵`, `⌘C`, `⌘⇧C`, `⌘Y`, `⌘⌫`) stay disabled unless focus is in the results table
    /// (never while editing text, in popovers, in preview-pane selectable text / Quick Look, or on toolbar buttons).
    static func rowShortcutsEnabled(
        searchFocused: Bool, popoverOpen: Bool, hasSelection: Bool, tableFocused: Bool = true
    ) -> Bool {
        !searchFocused && !popoverOpen && hasSelection && tableFocused
    }

    private func keyboardShortcutsLayer(selected: [SearchWindowRow]) -> some View {
        let rowEnabled = Self.rowShortcutsEnabled(
            searchFocused: searchFocused,
            popoverOpen: state.showSavePopover || state.showExtensionPopover || state.renamingSavedID != nil,
            hasSelection: !selected.isEmpty,
            tableFocused: state.tableHasFocus)
        return Group {
            Button("Focus Search") { searchFocused = true }.keyboardShortcut("l", modifiers: .command)
            Button("Open Selected", action: openSelected).keyboardShortcut(.return, modifiers: []).disabled(!rowEnabled)
            Button("Reveal Selected", action: revealSelected).keyboardShortcut(.return, modifiers: .command).disabled(!rowEnabled)
            Button("Copy Paths", action: copySelectedPaths).keyboardShortcut("c", modifiers: .command).disabled(!rowEnabled)
            Button("Copy Files", action: copySelectedFiles).keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!rowEnabled)
            Button("Quick Look", action: toggleQuickLook).keyboardShortcut("y", modifiers: .command).disabled(!rowEnabled)
            Button("Trash Selected", action: trashSelected).keyboardShortcut(KeyEquivalent("\u{7f}"), modifiers: .command).disabled(
                !rowEnabled)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .focusable(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    func savedSearchContextMenu(for saved: SavedSearch) -> some View {
        Button("Rename…") {
            beginRenamingSavedSearch(saved)
        }
        Button("Delete", role: .destructive) {
            deleteSavedSearch(id: saved.id)
        }
    }

    var renameSavedSearchPopover: some View {
        SearchWindowInputPopover(
            heading: "Rename Search",
            placeholder: "Name",
            actionTitle: "Rename",
            text: $state.renameInput,
            canSubmit: !state.renameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            onSubmit: commitRenameSavedSearch
        )
    }

    @ViewBuilder
    func tableContextMenu(for ids: Set<SearchWindowRow.ID>) -> some View {
        let menuRows = rowsForAction(ids: ids)
        if !menuRows.isEmpty {
            SearchWindowContextMenu(
                rows: menuRows,
                app: app,
                onError: showWindowError,
                onTrash: { await trashRows(menuRows) }
            )
        }
    }

    func handlePrimaryAction(ids: Set<SearchWindowRow.ID>) {
        let actionRows = rowsForAction(ids: ids)
        if !actionRows.isEmpty {
            SearchWindowActions.openSelected(actionRows, app: app, onError: showWindowError)
        }
    }

    func rowsForAction(ids: Set<SearchWindowRow.ID>) -> [SearchWindowRow] {
        guard !ids.isEmpty else { return [] }
        return model.rows.filter { ids.contains($0.id) }
    }

    func followQuickLookIfOwned(path: String?) {
        guard let win = state.host.window,
            QuickLookSource.shared.isOwned(by: win),
            QuickLookSource.shared.isPreviewing
        else { return }
        QuickLookSource.shared.follow(path.map(FileActions.url))
    }

    private func applySavedSearch(_ saved: SavedSearch) {
        model.apply(saved)
        onTitleChange(model.query)
    }

    func saveCurrentSearch() {
        guard state.showSavePopover else { return }
        let trimmed = state.saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.showSavePopover = false
        state.savedSearches = savedStore.add(model.snapshot(name: trimmed))
        app.savedSearchesChanged()
    }

    func beginRenamingSavedSearch(_ saved: SavedSearch) {
        state.renameInput = saved.name
        state.renamingSavedID = saved.id
    }

    func commitRenameSavedSearch() {
        guard let id = state.renamingSavedID else { return }
        let trimmed = state.renameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.renamingSavedID = nil
        renameSavedSearch(id: id, to: trimmed)
    }

    func renameSavedSearch(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.savedSearches = savedStore.rename(id: id, to: trimmed)
        app.savedSearchesChanged()
    }

    func deleteSavedSearch(id: UUID) {
        state.savedSearches = savedStore.delete(id: id)
        app.savedSearchesChanged()
    }

    func applyExtensionInput() {
        guard state.showExtensionPopover, let chip = SearchFilterChip.extensionChip(state.extensionInput) else { return }
        state.showExtensionPopover = false
        model.addChip(chip)
    }

    func chooseFolder() {
        let picked = Self.pickFolder(
            override: {
                #if DEBUG
                    pickFolderOverride
                #else
                    nil
                #endif
            }())
        if let picked, let chip = SearchFilterChip.folderChip(picked) {
            model.addChip(chip)
        }
    }

    static func pickFolder(override: (() -> String?)? = nil, inert: Bool = Presentation.inert) -> String? {
        if let override { return override() }
        guard !inert else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func openSelected() { SearchWindowActions.openSelected(selectedRows, app: app, onError: showWindowError) }
    func openExplicitly() {
        SearchWindowActions.openSelected(selectedRows, app: app, respectLaunchableReveal: false, onError: showWindowError)
    }
    func revealSelected() { SearchWindowActions.revealSelected(selectedRows, onError: showWindowError) }
    func copySelectedPaths() { SearchWindowActions.copyPaths(selectedRows) }
    func copySelectedFiles() { SearchWindowActions.copyFiles(selectedRows, onError: showWindowError) }
    func copySearchLink() {
        let link = SearchURL.fromSearchWindow(query: model.query, mode: model.mode, options: model.options, chips: model.chips).url
            .absoluteString
        FileActions.copyPath(link)
    }
    func openLauncherPanel() {
        if !model.query.isEmpty || model.mode != .names {
            app.panel.show(app: app, search: SearchURL(query: model.query, mode: model.mode, interface: .panel))
        } else {
            app.panel.show(app: app)
        }
    }
    func toggleQuickLook() { SearchWindowActions.toggleQuickLook(selectedRows, onError: showWindowError) }
    func showQuickLook() { SearchWindowActions.showQuickLook(selectedRows, onError: showWindowError) }
    func trashSelected() {
        let rows = selectedRows
        Task { await trashRows(rows) }
    }
    func trashRows(_ rows: [SearchWindowRow]) async {
        var trashedPaths = Set<String>()
        await SearchWindowActions.trashSelected(
            rows, app: app, onError: showWindowError,
            onTrashed: { trashed in
                trashedPaths = trashed
                if let previewPath = QuickLookSource.shared.item?.path, trashed.contains(previewPath) {
                    QuickLookSource.shared.close()
                }
                model.removeRows(matchingPaths: trashed)
                let valid = Set(model.rows.map(\.id))
                state.selection = state.selection.intersection(valid)
            },
            refresh: {
                await model.refresh()
                // Strip paths that are already gone on disk so a pre-FSEvents refresh doesn't flash them back.
                let stillMissing = Set(trashedPaths.filter { FileActions.workspace.fileInfo(atPath: $0) == nil })
                model.removeRows(matchingPaths: stillMissing)
                let valid = Set(model.rows.map(\.id))
                state.selection = state.selection.intersection(valid)
            })
    }
    func showWindowError(_ message: String) {
        state.windowError = message
        state.errorClearTask?.cancel()
        let duration = app.actionErrorDuration
        let windowState = state
        state.errorClearTask = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { windowState.windowError = nil }
        }
    }

    func clearWindowError() {
        state.errorClearTask?.cancel()
        state.errorClearTask = nil
        state.windowError = nil
    }
}
