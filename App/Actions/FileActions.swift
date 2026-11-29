import AppKit
import FSearchKit
import Quartz
import os

/// Everything the panel does to a file, routed through ``workspace`` so test mode can record instead of act.
@MainActor
enum FileActions {
    /// Where actions go: the real workspace; in test mode one that only records
    /// (UI tests can press ↵ safely); a fake in unit tests.
    static var workspace: Workspace = {
        #if DEBUG
            if LaunchOptions.current.testMode {
                return TestModeWorkspace(log: TestModeWorkspace.logFile(socketPath: LaunchOptions.current.socketPath))
            }
        #endif
        return SystemWorkspace()
    }()
    /// ⌘⇧C and "Copy File" write here: the general pasteboard, or a private one under test.
    static var pasteboard: NSPasteboard = defaultPasteboard(for: .current)

    /// A private pasteboard in the unit-test host, so a copy made before a test
    /// swaps in its own never reaches the user's clipboard. UI tests (test mode
    /// in the app's own process) read the general pasteboard from the test
    /// runner and restore the user's afterwards, so they keep it.
    static func defaultPasteboard(for options: LaunchOptions) -> NSPasteboard {
        options.unitTestHost ? NSPasteboard(name: NSPasteboard.Name("com.domfahey.fsearch.apptests.host")) : .general
    }

    /// The file URL for a path.
    static func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    /// The chosen editor's app, if it is installed and the item is a content hit it opens.
    /// Not yet checked: any app can claim an editor's bundle id.
    private static func installedEditorApp(for item: ResultItem, editor: Editor?) -> URL? {
        guard case .line = item, let e = editor else { return nil }
        return workspace.urlForApplication(withBundleIdentifier: e.bundleId)
    }

    /// Whether `app` is the genuine `editor`: valid signature, Apple-anchored, its own identifier and its developer's
    /// pinned team (see ``Editor/codeRequirement``).
    private static func isGenuine(_ app: URL, _ editor: Editor) -> Bool {
        let ok = workspace.isTrustedApp(at: app, requirement: editor.codeRequirement)
        if !ok {
            Log.actions.error("\(editor.bundleId, privacy: .public) at \(app.path, privacy: .private) failed its code signature check")
        }
        return ok
    }

    /// The chosen editor's app if it is installed, the item is a content hit and the app is the genuine editor.
    private static func editorApp(for item: ResultItem, editor: Editor?) -> URL? {
        guard let e = editor, let app = installedEditorApp(for: item, editor: e), isGenuine(app, e) else { return nil }
        return app
    }

    /// What opens a content hit in the chosen editor, if it is installed: its
    /// open-at-line URL, handed to that app by LaunchServices. Never the
    /// editor's CLI as our child process, which would inherit FSearch's Full
    /// Disk Access. The file itself, without the line, when the editor has no
    /// such URL (Xcode) or doesn't register its scheme: LaunchServices would
    /// drop the URL without an error, so the fallback below would never run.
    static func editorTarget(for item: ResultItem, editor: Editor?) -> (url: URL, app: URL)? {
        guard case let .line(path, match) = item, let e = editor, let appURL = editorApp(for: item, editor: e) else { return nil }
        return editorTarget(for: path, match: match, editor: e, appURL: appURL)
    }

    private static func editorTarget(for path: String, match: Match, editor: Editor, appURL: URL) -> (url: URL, app: URL) {
        guard let lineURL = editor.openURL(path: path, line: match.line),
            workspace.urlsForApplications(toOpen: lineURL).contains(where: { $0.path == appURL.path })
        else { return (url(path), appURL) }
        return (lineURL, appURL)
    }

    /// Whether `path` should be revealed rather than executed (by extension, symlink target, Finder alias, or executable bit).
    private static func isLaunchable(_ path: String) -> Bool {
        if Launchable.revealsOnReturn(path: path, isDirectory: false, isExecutable: false) { return true }
        guard let info = workspace.fileInfo(atPath: path) else { return false }
        return Launchable.revealsOnReturn(
            path: path, isDirectory: info.isDirectory, isExecutable: info.isExecutable,
            resolvedPath: info.resolvedPath, isAlias: info.isAlias)
    }

    /// What ↵ does on `item`: reveals launchables, or opens content hits at a line when the chosen editor supports it.
    /// Does at most one LaunchServices app lookup for both answers.
    static func returnBehavior(_ item: ResultItem, editor: Editor?) -> (reveals: Bool, opensAtLine: Bool) {
        if case let .line(path, match) = item, let e = editor, let appURL = editorApp(for: item, editor: e) {
            let lineJump =
                if let lineURL = e.openURL(path: path, line: match.line) {
                    workspace.urlsForApplications(toOpen: lineURL).contains(where: { $0.path == appURL.path })
                } else {
                    false
                }
            return (reveals: false, opensAtLine: lineJump)
        }
        return (reveals: isLaunchable(item.path), opensAtLine: false)
    }

    /// True when opening `item` with `editor` will jump directly to a line via the editor's URL scheme.
    static func opensAtLine(_ item: ResultItem, editor: Editor?) -> Bool {
        returnBehavior(item, editor: editor).opensAtLine
    }

    /// The footer line for a result that is no longer on disk.
    static func missingMessage(_ path: String) -> String {
        String(localized: "“\(DisplaySafe.name((path as NSString).lastPathComponent))” is gone: moved or deleted")
    }

    /// False, after reporting it, if `path` is gone (moved or deleted since the search).
    private static func exists(_ path: String, _ onError: @MainActor (String) -> Void) -> Bool {
        if workspace.fileInfo(atPath: path) != nil { return true }
        Log.actions.error("action on a missing file: \(path, privacy: .private)")
        onError(missingMessage(path))
        return false
    }

    /// Default app; content hits open at their line in the chosen editor if it
    /// is installed. False (reported through `onError`) if the file is gone or couldn't be opened.
    @discardableResult
    static func open(_ item: ResultItem, editor: Editor?, onError: @escaping @MainActor (String) -> Void) -> Bool {
        guard exists(item.path, onError) else { return false }
        let file = url(item.path)
        guard case let .line(path, match) = item, let e = editor, let app = installedEditorApp(for: item, editor: e) else {
            return openInDefaultApp(file, onError: onError)
        }
        guard isGenuine(app, e) else {
            if isLaunchable(item.path) {
                workspace.activateFileViewerSelecting([file])
                onError(
                    String(
                        localized:
                            "Not opening in \(e.displayName): its code signature isn’t the genuine app’s. Revealed in Finder instead."
                    ))
                return false
            }
            let opened = openInDefaultApp(file, onError: onError)
            // The editor is installed but isn't the genuine app: say so (unless the open itself failed, which says more).
            if opened {
                onError(
                    String(
                        localized:
                            "Not opening in \(e.displayName): its code signature isn’t the genuine app’s. Opened with the default app."))
            }
            return opened
        }
        let target = editorTarget(for: path, match: match, editor: e, appURL: app)
        let editorName = e.displayName
        // The editor may fail to take the URL (no handler, editor damaged): fall back to the default app,
        // unless the file is launchable — reveal in Finder instead of executing it.
        workspace.open([target.url], withApplicationAt: target.app) { error in
            guard let error else { return }
            Log.actions.error("editor open failed: \(error.localizedDescription, privacy: .private)")
            Task { @MainActor in
                if FileActions.isLaunchable(item.path) {
                    _ = FileActions.reveal(item.path, onError: onError)
                    onError(
                        String(
                            localized:
                                "Couldn't open “\(DisplaySafe.name(file.lastPathComponent))” in \(editorName); revealed in Finder instead."
                        ))
                } else {
                    _ = FileActions.openInDefaultApp(file, onError: onError)
                }
            }
        }
        return true
    }

    /// Reports a refused LaunchServices request. `NSWorkspace.open` has no error value to pass along.
    private static func openInDefaultApp(_ file: URL, onError: @escaping @MainActor (String) -> Void) -> Bool {
        guard workspace.open(file) else {
            let message = String(localized: "Couldn't open “\(DisplaySafe.name(file.lastPathComponent))”")
            Log.actions.error("default app refused to open file: \(file.path, privacy: .private)")
            onError(message)
            return false
        }
        return true
    }

    /// ↵ reveals, rather than opens, a result that would launch something (an
    /// app, a script, an installer, a symlink/alias to one: see `Launchable`). A
    /// content hit that the chosen editor opens runs nothing, so it opens.
    static func revealsOnReturn(_ item: ResultItem, editor: Editor?) -> Bool {
        if editorApp(for: item, editor: editor) != nil { return false }
        return isLaunchable(item.path)
    }

    /// Shows the file in Finder. False (reported through `onError`) if the file is gone.
    @discardableResult
    static func reveal(_ path: String, onError: @MainActor (String) -> Void) -> Bool {
        guard exists(path, onError) else { return false }
        workspace.activateFileViewerSelecting([url(path)])
        return true
    }

    /// Puts the path on the pasteboard as text.
    static func copyPath(_ path: String) {
        pasteboard.clearContents()
        pasteboard.setString(path, forType: .string)
    }

    /// Puts the file itself on the pasteboard, so Finder can paste it. False (reported via `onError`) if gone.
    @discardableResult
    static func copyFile(_ path: String, onError: @MainActor (String) -> Void = { _ in }) -> Bool {
        guard exists(path, onError) else { return false }
        pasteboard.clearContents()
        pasteboard.writeObjects([url(path) as NSURL])
        return true
    }

    /// Opens the file in a chosen app; a missing file or a launch error goes to `onError`.
    static func openWith(_ path: String, app: URL, onError: @escaping @MainActor (String) -> Void) {
        guard exists(path, onError) else { return }
        let name = DisplaySafe.name(app.deletingPathExtension().lastPathComponent)
        workspace.open([url(path)], withApplicationAt: app) { error in
            guard let error else { return }
            Log.actions.error("Open With failed: \(error.localizedDescription, privacy: .private)")
            let message = String(localized: "Couldn't open with \(name): \(error.localizedDescription)")
            Task { @MainActor in onError(message) }
        }
    }

    /// The folder Terminal opens for a result: itself if a plain folder, else
    /// its parent. A package (an app, an .rtfd) is a file here: never its insides.
    static func terminalFolder(for path: String) -> String {
        let info = workspace.fileInfo(atPath: path)
        return info?.isDirectory == true && info?.isPackage == false ? path : (path as NSString).deletingLastPathComponent
    }

    /// Opens Terminal in the folder for `path`.
    ///
    /// - Parameters:
    ///   - path: A result's path.
    ///   - onError: Called on the main actor with a message if the file is gone, Terminal is missing or can't open it.
    static func openTerminal(at path: String, onError: @escaping @MainActor (String) -> Void) {
        guard exists(path, onError) else { return }
        let folder = terminalFolder(for: path)
        guard let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            Log.actions.error("Terminal not found")
            onError(String(localized: "Couldn't find Terminal"))
            return
        }
        guard workspace.isTrustedApp(at: terminal, requirement: #"anchor apple and identifier "com.apple.Terminal""#) else {
            Log.actions.error("Terminal at \(terminal.path, privacy: .private) failed its code signature check")
            onError(String(localized: "Not opening Terminal: its code signature isn’t Apple’s."))
            return
        }
        workspace.open([url(folder)], withApplicationAt: terminal) { error in
            guard let error else { return }
            Log.actions.error("open Terminal failed: \(error.localizedDescription, privacy: .private)")
            let message = String(localized: "Couldn't open Terminal: \(error.localizedDescription)")
            Task { @MainActor in onError(message) }
        }
    }

    /// Moves the file to the Trash.
    ///
    /// - Throws: The workspace's error, after logging it (privately).
    static func trash(_ path: String) throws {
        do { try workspace.trash(url(path)) } catch {
            Log.actions.error("trash failed: \(error.localizedDescription, privacy: .private)")
            throw error
        }
    }

    /// ⌘Y: show the preview, or close it if it is already up. Reports missing files when opening a preview.
    @discardableResult
    static func quickLook(_ path: String, onError: @MainActor (String) -> Void = { _ in }) -> Bool {
        if QuickLookSource.shared.isPreviewing {
            QuickLookSource.shared.close()
            return true
        }
        guard exists(path, onError) else { return false }
        QuickLookSource.shared.toggle(url(path))
        return true
    }

    /// Context-menu Quick Look: opens the preview if closed, or switches an already-open preview to `path` without closing it.
    @discardableResult
    static func showQuickLook(_ path: String, onError: @MainActor (String) -> Void = { _ in }) -> Bool {
        guard exists(path, onError) else { return false }
        if QuickLookSource.shared.isPreviewing {
            QuickLookSource.shared.follow(url(path), previewing: true)
        } else {
            QuickLookSource.shared.toggle(url(path))
        }
        return true
    }
}

/// Feeds the shared Quick Look panel. The launcher panel takes control of it
/// (`acceptsPreviewPanelControl`) and hands it this object as data source.
@MainActor
final class QuickLookSource: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = QuickLookSource()
    /// What the preview shows (or would show, in the unit-test host).
    private(set) var item: URL?
    /// True while the preview is being brought up, before it is visible.
    private(set) var opening = false
    #if DEBUG
        /// Lets unit tests exercise the "already previewing" path without showing a real QLPreviewPanel.
        var previewingForTesting = false
    #endif

    /// Whether Quick Look is up or coming up, so the launcher keeps itself open behind it.
    var isPreviewing: Bool {
        #if DEBUG
            if previewingForTesting { return true }
        #endif
        if opening || NSApp.keyWindow is QLPreviewPanel { return true }
        return QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Shows the preview for a file, or closes it if it is already up.
    func toggle(_ u: URL, inert: Bool = Presentation.inert) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { return close() }
        item = u
        // The unit-test host never brings the preview up: it would take the keyboard.
        guard !inert, let p = QLPreviewPanel.shared() else { return }
        opening = true
        defer { opening = false }
        p.makeKeyAndOrderFront(nil)
        p.reloadData()
    }

    /// Closes the preview if it is up.
    func close() {
        #if DEBUG
            previewingForTesting = false
        #endif
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    /// The launcher's selection moved: while the preview is up it shows the
    /// newly selected file. Nil (a command or fallback row) keeps the last one.
    func follow(_ u: URL?, previewing: Bool? = nil, inert: Bool = Presentation.inert) {
        guard let u, u != item, previewing ?? isPreviewing else { return }
        item = u
        guard !inert, QLPreviewPanel.sharedPreviewPanelExists() else { return }
        QLPreviewPanel.shared().reloadData()
    }

    /// What a key pressed in the preview does.
    enum PreviewKey: Equatable {
        /// ⌘Y: close the preview, as ⌘Y toggles it.
        case close
        /// ↑/↓: move the launcher's selection; the preview follows.
        case up, down
    }

    /// The preview's keys, with no extra modifiers: ⌘⌃Y is not ⌘Y.
    nonisolated static func previewKey(characters: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16) -> PreviewKey? {
        let mods = modifiers.intersection([.command, .shift, .control, .option])
        switch keyCode {
        case 126 where mods.isEmpty: return .up
        case 125 where mods.isEmpty: return .down
        default:
            // By key code too: on a non-Latin layout ⌘Y types "н".
            let cmdY = mods == .command && PanelKey.commandLetter(characters, shift: false, keyCode: keyCode) == .cmdY
            return cmdY ? .close : nil
        }
    }

    /// Holding ⌘Y must not open and immediately close the preview; holding ↑/↓ keeps moving.
    nonisolated static func shouldHandle(_ key: PreviewKey, isRepeat: Bool) -> Bool {
        !isRepeat || key != .close
    }

    /// Moves the launcher's selection (↑/↓ in the preview); tests replace it.
    var move: @MainActor (PanelKey) -> Void = { PanelController.shared.keys.send($0) }

    /// Does what a key pressed in the preview asks.
    func handle(_ k: PreviewKey) {
        switch k {
        case .close: close()
        case .up: move(.up)
        case .down: move(.down)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { item as NSURL? }

    /// The window currently controlling the shared Quick Look panel (the launcher panel or a search window).
    private(set) weak var owner: NSWindow?
    /// True when `window` currently owns the shared Quick Look preview control.
    func isOwned(by window: NSWindow) -> Bool { owner === window }
    /// A local key monitor, held while the preview is attached so it is installed once.
    private var keyMonitor: Any?

    /// Handles ⌘Y and (when owned by the launcher panel) ↑/↓ while Quick Look is key,
    /// returning true when the event should be swallowed.
    nonisolated func handleKeyDown(
        characters: String, modifiers: NSEvent.ModifierFlags, keyCode: UInt16, isRepeat: Bool, inPreviewPanel: Bool
    ) -> Bool {
        let key = Self.previewKey(characters: characters, modifiers: modifiers, keyCode: keyCode)
        guard let key, inPreviewPanel else { return false }
        if key == .up || key == .down {
            let routesToPanel = MainActor.assumeIsolated { self.owner == nil || self.owner is PanelController.Panel }
            guard routesToPanel else { return false }
        }
        if Self.shouldHandle(key, isRepeat: isRepeat) {
            MainActor.assumeIsolated { self.handle(key) }
        }
        return true
    }

    /// Filters a keyDown event from the local event monitor while Quick Look is attached.
    nonisolated func filterKeyDown(_ event: NSEvent, inPreviewPanel: Bool? = nil) -> NSEvent? {
        let inPanel = inPreviewPanel ?? (event.window is QLPreviewPanel)
        return handleKeyDown(
            characters: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags,
            keyCode: event.keyCode, isRepeat: event.isARepeat, inPreviewPanel: inPanel) ? nil : event
    }

    /// Builds the local keyDown monitor closure, preserving `nil` when a handled event is swallowed
    /// and passing events through unchanged once the source is deallocated.
    nonisolated static func makeKeyMonitorHandler(
        for source: QuickLookSource, inPreviewPanel: Bool? = nil
    ) -> (NSEvent) -> NSEvent? {
        { [weak source] event in
            guard let source else { return event }
            return source.filterKeyDown(event, inPreviewPanel: inPreviewPanel)
        }
    }

    /// A window took control of the preview.
    func attach(_ panel: QLPreviewPanel, owner: NSWindow? = nil) {
        self.owner = owner
        panel.dataSource = self
        // The preview is key while it is up, so its keys (⌘Y, and ↑/↓ for the launcher) go to it: handle them here.
        keyMonitor =
            keyMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: Self.makeKeyMonitorHandler(for: self))
    }

    /// A window gave up control of the preview. Only tears down when `owner` is still the active controller
    /// (so handing off directly from the panel to a Search Window doesn't strip the new controller's dataSource).
    func detach(_ panel: QLPreviewPanel, owner: NSWindow? = nil) {
        guard owner == nil || self.owner == nil || self.owner === owner else { return }
        self.owner = nil
        panel.dataSource = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }
}

/// What ↵ does on the selected row, worked out once per row and editor: the
/// footer asks on every redraw, and the answer may need LaunchServices and the disk.
@MainActor
final class RevealCache {
    private var key: (id: String, editor: Editor?)?
    private var value = (reveals: false, opensAtLine: false)

    private func compute(_ item: ResultItem, editor: Editor?) -> (reveals: Bool, opensAtLine: Bool) {
        if let key, key.id == item.id, key.editor == editor { return value }
        value = FileActions.returnBehavior(item, editor: editor)
        key = (item.id, editor)
        return value
    }

    /// ``FileActions/revealsOnReturn(_:editor:)``, remembered for the last row and editor asked about.
    func revealsOnReturn(_ item: ResultItem, editor: Editor?) -> Bool {
        compute(item, editor: editor).reveals
    }

    /// ``FileActions/opensAtLine(_:editor:)``, remembered for the last row and editor asked about.
    func opensAtLine(_ item: ResultItem, editor: Editor?) -> Bool {
        compute(item, editor: editor).opensAtLine
    }
}
