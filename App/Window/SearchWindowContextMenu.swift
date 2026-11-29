import FSearchKit
import Foundation
import SwiftUI

/// Context menu items for selected rows in the search window table.
struct SearchWindowContextMenu: View {
    let rows: [SearchWindowRow]
    let app: AppState
    let onError: @MainActor (String) -> Void
    let onTrash: @MainActor () async -> Void

    init(
        rows: [SearchWindowRow], app: AppState,
        onError: @escaping @MainActor (String) -> Void,
        onTrash: (@MainActor () async -> Void)? = nil,
        refresh: (@MainActor () async -> Void)? = nil
    ) {
        self.rows = rows
        self.app = app
        self.onError = onError
        self.onTrash =
            onTrash ?? {
                await SearchWindowActions.trashSelected(rows, app: app, onError: onError, refresh: refresh ?? {})
            }
    }

    /// Up to 12 applications capable of opening the first selected row.
    static func openWithApps(for rows: [SearchWindowRow]) -> [URL] {
        guard let first = rows.first else { return [] }
        return Array(FileActions.workspace.urlsForApplications(toOpen: FileActions.url(first.path)).prefix(12))
    }

    var body: some View {
        let apps = Self.openWithApps(for: rows)
        Button("Open") { SearchWindowActions.openSelected(rows, app: app, respectLaunchableReveal: false, onError: onError) }
        Menu("Open With") {
            openWithMenuButtons(apps)
        }
        .disabled(apps.isEmpty)
        Button("Reveal in Finder") { SearchWindowActions.revealSelected(rows, onError: onError) }
        Button("Quick Look") { SearchWindowActions.showQuickLook(rows, onError: onError) }
        Divider()
        Button("Copy Path") { SearchWindowActions.copyPaths(rows) }
        Button("Copy File") { SearchWindowActions.copyFiles(rows, onError: onError) }
        Button("Open Folder in Terminal") { SearchWindowActions.openTerminal(rows, onError: onError) }
        Divider()
        Button("Move to Trash", role: .destructive) {
            Task { await onTrash() }
        }
    }

    @ViewBuilder
    func openWithMenuButtons(_ apps: [URL]) -> some View {
        ForEach(apps, id: \.self) { appURL in
            Button(FileManager.default.displayName(atPath: appURL.path)) {
                SearchWindowActions.openWith(rows, appURL: appURL, app: app, onError: onError)
            }
        }
    }
}
