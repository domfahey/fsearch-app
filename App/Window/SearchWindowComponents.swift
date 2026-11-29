import AppKit
import FSearchKit
import SwiftUI

/// Bridges SwiftUI `Table` column headers directly onto ``SearchWindowSort`` / ``SearchWindowRow/sort(_:by:)``.
struct SearchWindowComparator: SortComparator, Sendable {
    var column: SearchWindowColumn
    var order: SortOrder = .forward

    init(_ column: SearchWindowColumn, order: SortOrder = .forward) {
        self.column = column
        self.order = order
    }

    func compare(_ lhs: SearchWindowRow, _ rhs: SearchWindowRow) -> ComparisonResult {
        let sorted = SearchWindowRow.sort([lhs, rhs], by: SearchWindowSort(column: column, direction: direction))
        if sorted.first?.id == lhs.id && sorted.last?.id == rhs.id && lhs.id != rhs.id { return .orderedAscending }
        if sorted.first?.id == rhs.id && sorted.last?.id == lhs.id && lhs.id != rhs.id { return .orderedDescending }
        return .orderedSame
    }

    var direction: SortDirection { order == .forward ? .ascending : .descending }

    static func from(_ sort: SearchWindowSort) -> [SearchWindowComparator] {
        [SearchWindowComparator(sort.column, order: sort.direction == .ascending ? .forward : .reverse)]
    }
}

/// Mutable UI state for a ``SearchWindowView`` instance, stored as a reference type so both hosted SwiftUI updates
/// and direct action tests operate on the same state.
@MainActor @Observable
final class SearchWindowState {
    var selection: Set<SearchWindowRow.ID>
    var tableSortOrder: [SearchWindowComparator] = SearchWindowComparator.from(.defaultSort)
    var columnCustomization = TableColumnCustomization<SearchWindowRow>()
    var showSidebar: Bool
    var showPreview: Bool
    var savedSearches: [SavedSearch] = []
    var showSavePopover = false
    var saveName = ""
    var showExtensionPopover = false
    var extensionInput = ""
    var renamingSavedID: UUID?
    var renameInput = ""
    var windowError: String?
    var tableHasFocus = false
    @ObservationIgnored var errorClearTask: Task<Void, Never>?
    @ObservationIgnored let host = HostWindow()

    init(
        selection: Set<SearchWindowRow.ID> = [],
        showSidebar: Bool = true,
        showPreview: Bool = true,
        windowError: String? = nil
    ) {
        self.selection = selection
        self.showSidebar = showSidebar
        self.showPreview = showPreview
        self.windowError = windowError
    }
}

/// Name cell for a search window table row, showing the file icon, display-safe name, and optional matching line.
struct SearchWindowNameCell: View {
    let row: SearchWindowRow

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.shared.icon(for: row.path, isDirectory: row.isDirectory))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.name).lineLimit(1)
                if let line = row.lineNumber, let match = row.matchText {
                    Text(verbatim: "\(line) · \(match)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Compact text-input popover shared by **Filter by extension**, **Save Search**, and **Rename Search**.
///
/// Auto-focuses its field on appear, disables submission on blank/invalid input, and relies solely on
/// `TextField.onSubmit` for Return (preventing double-submission from a competing `.defaultAction` shortcut).
struct SearchWindowInputPopover: View {
    let heading: LocalizedStringKey
    let placeholder: LocalizedStringKey
    let actionTitle: LocalizedStringKey
    @Binding var text: String
    var canSubmit: Bool = true
    let onSubmit: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.headline)
            TextField(placeholder, text: $text)
                .frame(width: 190)
                .focused($fieldFocused)
                .onSubmit {
                    if canSubmit { onSubmit() }
                }
                .accessibilityIdentifier("searchWindowPopoverField")
            HStack {
                Spacer()
                Button(actionTitle, action: onSubmit)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding(12)
        .onAppear {
            DispatchQueue.main.async { fieldFocused = true }
        }
    }
}

/// Observes `DaemonManager` directly so transient `"Starting search…"` updates to
/// `"The background helper isn't answering"` as soon as restarts run out.
struct SearchWindowPhaseErrorView: View {
    let error: DaemonError
    @ObservedObject var daemon: DaemonManager

    var body: some View {
        let transient = error == .disconnected && !daemon.isUnresponsive
        Text(verbatim: UserMessage.forPhase(.failed(error), helperGaveUp: daemon.isUnresponsive) ?? error.description)
            .foregroundStyle(transient ? Color.secondary : Color.red)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
    }
}

/// Polls while a search window is visible and either the model or daemon reports `.indexing`,
/// re-running the window's query once indexing completes without requiring another edit.
struct SearchWindowIndexingObserver: View {
    @Bindable var model: SearchWindowModel
    @ObservedObject var daemon: DaemonManager
    let pollInterval: Duration
    let onRefreshed: () -> Void
    @State private var host = HostWindow()
    @State private var shown = 0

    private var isIndexing: Bool {
        if daemon.state == .indexing { return true }
        switch model.phase {
        case .indexing, .failed(.indexing): return true
        default: return false
        }
    }

    private struct PollKey: Equatable {
        let indexing: Bool
        let shown: Int
    }

    var body: some View {
        HostWindowReader(host: host)
            .frame(width: 0, height: 0)
            .task(id: PollKey(indexing: isIndexing, shown: shown)) {
                let host = host
                let interval = pollInterval
                await DaemonMessageLine.pollWhileIndexing(
                    isIndexing: { isIndexing },
                    visible: { host.window?.isVisible == true },
                    sleep: { try await Task.sleep(for: interval) },
                    step: {
                        await daemon.refresh()
                        // Run refresh in an uncancelled task so flipping from `.indexing` -> `.running` + `.loading`
                        // doesn't cancel the final fetch mid-flight once indexing finishes.
                        let refreshTask = Task { @MainActor in
                            await model.refresh()
                            onRefreshed()
                        }
                        await refreshTask.value
                    })
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                guard let w = note.object as? NSWindow, w === host.window, w.occlusionState.contains(.visible) else { return }
                shown &+= 1
            }
    }
}
