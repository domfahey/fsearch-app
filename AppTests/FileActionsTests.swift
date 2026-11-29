import AppKit
import FSearchKit
import Foundation
import Quartz
import Testing

@testable import FSearch

extension AppTests {
    @Suite @MainActor
    struct FileActionsTests {
        private let line = ResultItem.line(path: "/p/main.swift", match: Match(line: 12, text: "func main()"))
        private let file = ResultItem.file(Wire.hit("/p/readme.md"))

        private let vscodeApp = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        private func noErrors(_ m: String) { Issue.record("unexpected action error: \(m)") }

        @Test func editorTargetOnlyForInstalledEditorsAndLines() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(FileActions.editorTarget(for: file, editor: .vscode) == nil)
            #expect(FileActions.editorTarget(for: line, editor: nil) == nil)
            #expect(FileActions.editorTarget(for: line, editor: .vscode) == nil)  // not installed
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            let t = try #require(FileActions.editorTarget(for: line, editor: .vscode))
            #expect(t.url == Editor.vscode.openURL(path: "/p/main.swift", line: 12))
            #expect(t.app == vscodeApp)
            // Xcode has no open-at-line URL: the file, opened with Xcode.
            let xcode = URL(fileURLWithPath: "/Applications/Xcode.app")
            env.workspace.apps[Editor.xcode.bundleId] = xcode
            let x = try #require(FileActions.editorTarget(for: line, editor: .xcode))
            #expect(x.url == URL(fileURLWithPath: "/p/main.swift"))
            #expect(x.app == xcode)
        }

        @Test func openUsesTheDefaultApp() {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(FileActions.open(file, editor: nil, onError: noErrors))
            #expect(env.workspace.opened == [URL(fileURLWithPath: "/p/readme.md")])
            #expect(env.workspace.openedWith.isEmpty)
        }

        @Test func footerMessagesShowNoBidiControlsInNames() {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(FileActions.missingMessage("/p/invoice\u{202E}fdp.exe") == "“invoice\u{FFFD}fdp.exe” is gone: moved or deleted")
            env.workspace.defaultOpenSucceeds = false
            var errors: [String] = []
            #expect(!FileActions.open(.file(Wire.hit("/p/invoice\u{202E}fdp.exe")), editor: nil) { errors.append($0) })
            #expect(errors == ["Couldn't open “invoice\u{FFFD}fdp.exe”"])
        }

        @Test func defaultOpenRefusalReportsAnErrorAndReturnsFalse() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.defaultOpenSucceeds = false
            var errors: [String] = []

            #expect(!FileActions.open(file, editor: nil) { errors.append($0) })
            #expect(errors == ["Couldn't open “readme.md”"])
            #expect(env.workspace.opened == [URL(fileURLWithPath: "/p/readme.md")])
        }

        @Test func opensAtLineReflectsEditorSchemeSupport() {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(!FileActions.opensAtLine(file, editor: .vscode))
            #expect(!FileActions.opensAtLine(line, editor: nil))
            #expect(!FileActions.opensAtLine(line, editor: .vscode))  // not installed
            env.workspace.apps[Editor.xcode.bundleId] = URL(fileURLWithPath: "/Applications/Xcode.app")
            #expect(!FileActions.opensAtLine(line, editor: .xcode))
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            #expect(!FileActions.opensAtLine(line, editor: .vscode))  // scheme not registered
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            #expect(FileActions.opensAtLine(line, editor: .vscode))
        }

        /// A-H1: the editor is opened by LaunchServices with its URL, so it
        /// never runs as FSearch's child (with FSearch's Full Disk Access).
        @Test func openLineInEditorThroughLaunchServices() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            #expect(FileActions.open(line, editor: .vscode, onError: noErrors))
            #expect(env.workspace.openedWith.count == 1)
            #expect(env.workspace.openedWith.first?.app == vscodeApp)
            #expect(env.workspace.openedWith.first?.urls.map(\.absoluteString) == ["vscode://file/p/main.swift:12"])
            #expect(env.workspace.opened.isEmpty)
        }

        /// An editor that doesn't register its open-at-line scheme would never get the URL (and no error says so):
        /// it gets the file instead, without the line.
        @Test func anEditorWithoutItsSchemeGetsTheFile() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            let fileURL = URL(fileURLWithPath: "/p/main.swift")
            for handlers in [[], [URL(fileURLWithPath: "/Applications/Other.app")]] {
                env.workspace.schemeHandlers["vscode"] = handlers
                let t = try #require(FileActions.editorTarget(for: line, editor: .vscode))
                #expect(t.url == fileURL && t.app == vscodeApp, "\(handlers)")
            }
            // The same app, spelled with a trailing slash, still counts.
            env.workspace.schemeHandlers["vscode"] = [URL(fileURLWithPath: vscodeApp.path + "/", isDirectory: true)]
            #expect(try #require(FileActions.editorTarget(for: line, editor: .vscode)).url.scheme == "vscode")
            #expect(FileActions.open(line, editor: .vscode, onError: noErrors))
            #expect(env.workspace.openedWith.first?.urls.first?.scheme == "vscode")
        }

        /// The footer asks what ↵ does on every redraw; the answer (LaunchServices, maybe the disk) is worked out once
        /// per selected row and editor.
        @Test func returnsActionIsCachedPerRowAndEditor() {
            let env = TestEnv()
            defer { env.tearDown() }
            let cache = RevealCache()
            #expect(!cache.revealsOnReturn(line, editor: .vscode))
            #expect(!cache.revealsOnReturn(line, editor: .vscode))
            #expect(env.workspace.appLookups == 1)
            #expect(!cache.revealsOnReturn(line, editor: .zed))
            #expect(env.workspace.appLookups == 2)
            #expect(cache.revealsOnReturn(.file(Wire.hit("/p/Tool.app")), editor: .zed))
            #expect(cache.revealsOnReturn(.file(Wire.hit("/p/Tool.app")), editor: .zed))
            #expect(!cache.revealsOnReturn(line, editor: nil))
        }

        @Test func editorThatFailsFallsBackToTheDefaultApp() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.openWithError = TestError("no handler")
            #expect(FileActions.open(line, editor: .vscode, onError: noErrors))
            #expect(await eventually { env.workspace.opened == [URL(fileURLWithPath: "/p/main.swift")] })
        }

        /// An app squatting an editor's bundle id must not receive file paths: untrusted means default app plus an error.
        @Test func untrustedEditorIsNeverOpenedAndFallsBackWithAnError() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            env.workspace.untrustedApps = [vscodeApp]
            #expect(FileActions.editorTarget(for: line, editor: .vscode) == nil)
            #expect(!FileActions.opensAtLine(line, editor: .vscode))
            var errors: [String] = []
            #expect(FileActions.open(line, editor: .vscode) { errors.append($0) })
            #expect(env.workspace.openedWith.isEmpty)
            #expect(env.workspace.opened == [URL(fileURLWithPath: "/p/main.swift")])
            #expect(
                errors == ["Not opening in Visual Studio Code: its code signature isn’t the genuine app’s. Opened with the default app."])
            #expect(!env.workspace.checkedRequirements.isEmpty)
            #expect(env.workspace.checkedRequirements.allSatisfy { $0 == Editor.vscode.codeRequirement })
        }

        @Test func untrustedEditorWithRefusingDefaultReportsOnlyTheOpenFailure() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.untrustedApps = [vscodeApp]
            env.workspace.defaultOpenSucceeds = false
            var errors: [String] = []
            #expect(!FileActions.open(line, editor: .vscode) { errors.append($0) })
            #expect(errors == ["Couldn't open “main.swift”"])
        }

        @Test func editorFallbackRefusalReportsAnError() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.openWithError = TestError("no handler")
            env.workspace.defaultOpenSucceeds = false
            var errors: [String] = []

            #expect(FileActions.open(line, editor: .vscode) { errors.append($0) })
            #expect(await eventually { errors == ["Couldn't open “main.swift”"] })
            #expect(env.workspace.opened == [URL(fileURLWithPath: "/p/main.swift")])
        }

        /// Item 9: a result that is gone says so, and opens nothing.
        @Test func missingFileReportsAndOpensNothing() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.missing = ["/p/readme.md", "/p/main.swift"]
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            var errors: [String] = []
            #expect(!FileActions.open(file, editor: nil) { errors.append($0) })
            #expect(!FileActions.open(line, editor: .vscode) { errors.append($0) })
            #expect(!FileActions.reveal("/p/readme.md") { errors.append($0) })
            FileActions.openWith("/p/readme.md", app: URL(fileURLWithPath: "/Applications/X.app")) { errors.append($0) }
            let readme = "“readme.md” is gone: moved or deleted", main = "“main.swift” is gone: moved or deleted"
            #expect(errors == [readme, main, readme, readme])
            #expect(env.workspace.opened.isEmpty)
            #expect(env.workspace.openedWith.isEmpty)
            #expect(env.workspace.revealed.isEmpty)
        }

        @Test func revealCopyAndOpenWith() {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(FileActions.reveal("/p/a b.txt", onError: noErrors))
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: "/p/a b.txt")]])
            FileActions.copyPath("/p/🏡 a b.txt")
            #expect(env.pasteboard.string(forType: .string) == "/p/🏡 a b.txt")
            FileActions.copyFile("/p/a.txt")
            #expect(env.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] == [URL(fileURLWithPath: "/p/a.txt")])
            FileActions.openWith("/p/a.txt", app: URL(fileURLWithPath: "/Applications/X.app"), onError: noErrors)
            #expect(env.workspace.openedWith.first?.app == URL(fileURLWithPath: "/Applications/X.app"))
            #expect(env.workspace.openedWith.first?.urls == [URL(fileURLWithPath: "/p/a.txt")])
        }

        /// Item 10: Open With reports a launch error, as Terminal does.
        @Test func openWithReportsErrors() async {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.openWithError = TestError("damaged")
            var errors: [String] = []
            FileActions.openWith("/p/a.txt", app: URL(fileURLWithPath: "/Applications/X.app")) { errors.append($0) }
            #expect(await eventually { errors == ["Couldn't open with X: damaged"] })
        }

        @Test func terminalOpensTheFolder() {
            let env = TestEnv()
            defer { env.tearDown() }
            let f = env.file("sub/x.txt")
            #expect(FileActions.terminalFolder(for: f) == env.dir.appendingPathComponent("sub").path)
            #expect(FileActions.terminalFolder(for: env.dir.path) == env.dir.path)
        }

        /// Item 11: a package (an app, an .rtfd) is a file to Terminal: its folder, not its insides.
        @Test func terminalTreatsAPackageAsAFile() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            for name in ["Tool.app", "Notes.rtfd"] {
                let pkg = env.dir.appendingPathComponent("sub/\(name)")
                try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
                #expect(FileActions.terminalFolder(for: pkg.path) == env.dir.appendingPathComponent("sub").path, "\(name)")
            }
            let dotted = env.dir.appendingPathComponent("v1.2")
            try FileManager.default.createDirectory(at: dotted, withIntermediateDirectories: true)
            #expect(FileActions.terminalFolder(for: dotted.path) == dotted.path)
        }

        @Test func terminalErrors() async {
            let env = TestEnv()
            defer { env.tearDown() }
            var errors: [String] = []
            FileActions.openTerminal(at: "/p/x.txt") { errors.append($0) }
            #expect(errors == ["Couldn't find Terminal"])

            env.workspace.apps["com.apple.Terminal"] = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            FileActions.openTerminal(at: "/p/x.txt") { errors.append($0) }
            #expect(env.workspace.openedWith.first?.urls == [URL(fileURLWithPath: "/p")])
            #expect(errors.count == 1)

            env.workspace.openWithError = TestError("denied")
            FileActions.openTerminal(at: "/p/x.txt") { errors.append($0) }
            #expect(await eventually { errors.last == "Couldn't open Terminal: denied" })
        }

        /// A-M2: ↵ reveals what it would launch; documents open.
        @Test func returnRevealsLaunchableFiles() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            #expect(FileActions.revealsOnReturn(.file(Wire.hit("/p/Installer.pkg")), editor: nil))
            #expect(FileActions.revealsOnReturn(.file(Wire.hit("/p/run.command")), editor: nil))
            #expect(!FileActions.revealsOnReturn(file, editor: nil))
            // An extensionless file reveals only if it is executable.
            let tool = env.file("bin/tool", "#!/bin/sh\n")
            #expect(!FileActions.revealsOnReturn(.file(Wire.hit(tool)), editor: nil))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
            #expect(FileActions.revealsOnReturn(.file(Wire.hit(tool)), editor: nil))
            // A line in a script opens in the chosen editor, which runs nothing;
            // without an installed editor the default app would run it.
            let script = ResultItem.line(path: "/p/run.command", match: Match(line: 2, text: "echo"))
            #expect(FileActions.revealsOnReturn(script, editor: .vscode))
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            #expect(!FileActions.revealsOnReturn(script, editor: .vscode))
        }

        @Test func symlinksAndAliasesToLaunchablesReveal() throws {
            let env = TestEnv()
            defer { env.tearDown() }

            let commandTarget = env.file("run.command", "#!/bin/sh\necho hi\n")
            let linkToCommand = env.dir.appendingPathComponent("readme.txt").path
            try FileManager.default.createSymbolicLink(atPath: linkToCommand, withDestinationPath: commandTarget)
            #expect(FileActions.revealsOnReturn(.file(Wire.hit(linkToCommand)), editor: nil))
            #expect(FileActions.returnBehavior(.file(Wire.hit(linkToCommand)), editor: nil) == (reveals: true, opensAtLine: false))

            let plainTarget = env.file("plain.md", "# plain\n")
            let linkToPlain = env.dir.appendingPathComponent("alias.txt").path
            try FileManager.default.createSymbolicLink(atPath: linkToPlain, withDestinationPath: plainTarget)
            #expect(!FileActions.revealsOnReturn(.file(Wire.hit(linkToPlain)), editor: nil))
            #expect(FileActions.returnBehavior(.file(Wire.hit(linkToPlain)), editor: nil) == (reveals: false, opensAtLine: false))

            let execTarget = env.file("bin/tool", "#!/bin/sh\n")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execTarget)
            let linkToExec = env.dir.appendingPathComponent("doc.txt").path
            try FileManager.default.createSymbolicLink(atPath: linkToExec, withDestinationPath: execTarget)
            #expect(FileActions.revealsOnReturn(.file(Wire.hit(linkToExec)), editor: nil))
            #expect(FileActions.returnBehavior(.file(Wire.hit(linkToExec)), editor: nil) == (reveals: true, opensAtLine: false))

            env.workspace.fileInfos["/p/readme.txt"] = FileInfo(isAlias: true)
            #expect(FileActions.revealsOnReturn(.file(Wire.hit("/p/readme.txt")), editor: nil))
            #expect(FileActions.returnBehavior(.file(Wire.hit("/p/readme.txt")), editor: nil) == (reveals: true, opensAtLine: false))
        }

        @Test func editorFailureOnLaunchableContentHitRevealsInsteadOfDefaultOpen() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.openWithError = TestError("no handler")
            let script = ResultItem.line(path: "/p/run.command", match: Match(line: 1, text: "echo"))
            var errors: [String] = []

            #expect(FileActions.open(script, editor: .vscode) { errors.append($0) })
            #expect(
                await eventually {
                    errors == ["Couldn't open “run.command” in Visual Studio Code; revealed in Finder instead."]
                })
            #expect(env.workspace.opened.isEmpty)
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: "/p/run.command")]])
        }

        @Test func editorFailureOnSymlinkToLaunchableRevealsInsteadOfDefaultOpen() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let commandTarget = env.file("run.command", "#!/bin/sh\necho hi\n")
            let symlink = env.dir.appendingPathComponent("notes.txt").path
            try FileManager.default.createSymbolicLink(atPath: symlink, withDestinationPath: commandTarget)
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.openWithError = TestError("no handler")
            let hit = ResultItem.line(path: symlink, match: Match(line: 1, text: "echo"))
            var errors: [String] = []

            #expect(FileActions.open(hit, editor: .vscode) { errors.append($0) })
            #expect(
                await eventually {
                    errors == ["Couldn't open “notes.txt” in Visual Studio Code; revealed in Finder instead."]
                })
            #expect(env.workspace.opened.isEmpty)
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: symlink)]])
        }

        @Test func symlinkToFinderAliasIsDetectedAsAliasAndRevealsOnReturn() throws {
            let env = TestEnv()
            defer { env.tearDown() }

            let target = env.file("run.command", "#!/bin/sh\necho hi\n")
            let targetURL = URL(fileURLWithPath: target)
            let aliasURL = env.dir.appendingPathComponent("alias-to-script")
            let bookmark = try targetURL.bookmarkData(
                options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            try URL.writeBookmarkData(bookmark, to: aliasURL)

            let symlinkURL = env.dir.appendingPathComponent("readme.txt")
            try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: aliasURL.path)

            let info = try #require(FileInfo.onDisk(symlinkURL.path))
            #expect(info.isAlias)
            #expect(FileActions.revealsOnReturn(.file(Wire.hit(symlinkURL.path)), editor: nil))

            // macOS system symlinks (/tmp, /var, /etc) keep symlink identity after resolvingSymlinksInPath()
            // and must not be misclassified as Finder aliases.
            #expect(FileInfo.onDisk("/tmp")?.isAlias == false)
            #expect(FileInfo.onDisk("/var")?.isAlias == false)
            let linkToTmp = env.dir.appendingPathComponent("link-to-tmp")
            try FileManager.default.createSymbolicLink(atPath: linkToTmp.path, withDestinationPath: "/tmp")
            #expect(FileInfo.onDisk(linkToTmp.path)?.isAlias == false)
            #expect(!FileActions.revealsOnReturn(.file(Wire.hit(linkToTmp.path)), editor: nil))
        }

        @Test func danglingSymlinkExistsOnDiskForRevealTerminalAndCopyFile() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.allowSyntheticFiles = false
            env.workspace.apps["com.apple.Terminal"] = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

            let missingTarget = env.dir.appendingPathComponent("does-not-exist.txt")
            let dangling = env.dir.appendingPathComponent("dangling-link.txt")
            try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: missingTarget.path)

            #expect(FileInfo.onDisk(missingTarget.path) == nil)
            let info = try #require(FileInfo.onDisk(dangling.path))
            #expect(!info.isDirectory)
            #expect(!info.isExecutable)
            #expect(!info.isPackage)
            #expect(!info.isAlias)
            #expect(info.resolvedPath == nil)

            var errors: [String] = []
            #expect(FileActions.reveal(dangling.path) { errors.append($0) })
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: dangling.path)]])

            FileActions.openTerminal(at: dangling.path) { errors.append($0) }
            #expect(env.workspace.openedWith.first?.app == URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
            #expect(env.workspace.openedWith.first?.urls.map(\.path) == [env.dir.path])

            #expect(FileActions.copyFile(dangling.path) { errors.append($0) })
            #expect(env.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] == [URL(fileURLWithPath: dangling.path)])

            #expect(errors.isEmpty)
        }

        @Test func untrustedEditorOnLaunchableContentHitRevealsAndChecksSignatureOnce() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            env.workspace.untrustedApps = [vscodeApp]

            let script = ResultItem.line(path: "/tmp/script.command", match: Match(line: 1, text: "echo hi"))
            var errors: [String] = []
            #expect(!FileActions.open(script, editor: .vscode) { errors.append($0) })
            #expect(env.workspace.opened.isEmpty)
            #expect(env.workspace.openedWith.isEmpty)
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: "/tmp/script.command")]])
            #expect(
                errors == ["Not opening in Visual Studio Code: its code signature isn’t the genuine app’s. Revealed in Finder instead."])
            #expect(env.workspace.checkedRequirements == [Editor.vscode.codeRequirement])
        }

        @Test func untrustedEditorOnNonLaunchableContentHitChecksSignatureOnceAndOpensDefault() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.apps[Editor.vscode.bundleId] = vscodeApp
            env.workspace.schemeHandlers["vscode"] = [vscodeApp]
            env.workspace.untrustedApps = [vscodeApp]

            let textHit = ResultItem.line(path: "/tmp/notes.txt", match: Match(line: 3, text: "hello"))
            var errors: [String] = []
            #expect(FileActions.open(textHit, editor: .vscode) { errors.append($0) })
            #expect(env.workspace.opened == [URL(fileURLWithPath: "/tmp/notes.txt")])
            #expect(env.workspace.openedWith.isEmpty)
            #expect(env.workspace.revealed.isEmpty)
            #expect(
                errors == ["Not opening in Visual Studio Code: its code signature isn’t the genuine app’s. Opened with the default app."])
            #expect(env.workspace.checkedRequirements == [Editor.vscode.codeRequirement])
        }

        @Test func openTerminalRejectsUntrustedTerminalApp() {
            let env = TestEnv()
            defer { env.tearDown() }
            let fakeTerminal = URL(fileURLWithPath: "/Applications/FakeTerminal.app")
            env.workspace.apps["com.apple.Terminal"] = fakeTerminal
            env.workspace.untrustedApps = [fakeTerminal]

            var errors: [String] = []
            FileActions.openTerminal(at: "/p/x.txt") { errors.append($0) }

            #expect(env.workspace.openedWith.isEmpty)
            #expect(env.workspace.opened.isEmpty)
            #expect(env.workspace.checkedRequirements == [#"anchor apple and identifier "com.apple.Terminal""#])
            #expect(errors == ["Not opening Terminal: its code signature isn’t Apple’s."])
        }

        @Test func trashGoesThroughTheWorkspace() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            try FileActions.trash("/p/x.txt")
            #expect(env.workspace.trashed == [URL(fileURLWithPath: "/p/x.txt")])
            env.workspace.trashError = TestError()
            #expect(throws: TestError.self) { try FileActions.trash("/p/y.txt") }
        }

        /// UI tests' workspace: records every action, performs none.
        @Test func testModeWorkspaceOnlyRecords() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let log = TestModeWorkspace.logFile(socketPath: env.dir.path + "/sub/fsearch.sock")
            #expect(log.path == env.dir.path + "/sub/actions.log")
            let ws = TestModeWorkspace(log: log)
            let f = env.file("keep.txt")
            ws.open(URL(fileURLWithPath: f))
            ws.activateFileViewerSelecting([URL(fileURLWithPath: f)])
            ws.open([URL(fileURLWithPath: f)], withApplicationAt: URL(fileURLWithPath: "/Applications/X.app"), completion: nil)
            try ws.trash(URL(fileURLWithPath: f))
            ws.open(URL(string: "x-apple.systempreferences:x")!)
            let want = [
                "open \(f)", "reveal \(f)", "openWith X.app \(f)", "trash \(f)", "open x-apple.systempreferences:x",
            ]
            #expect(ws.actions == want)
            #expect(try String(contentsOf: log, encoding: .utf8) == want.joined(separator: "\n") + "\n")
            #expect(FileManager.default.fileExists(atPath: f))  // not trashed
            // File checks and app lookups are real and read-only.
            #expect(ws.fileInfo(atPath: f) == FileInfo())
            #expect(ws.fileInfo(atPath: env.dir.path)?.isDirectory == true)
            #expect(ws.fileInfo(atPath: env.dir.path + "/nope") == nil)
            #expect(ws.urlForApplication(withBundleIdentifier: "com.apple.finder") != nil)
            _ = ws.urlsForApplications(toOpen: URL(fileURLWithPath: f))
        }

        /// In this host toggling only sets the item (no preview comes up); the
        /// data source then serves it.
        @Test func quickLookDataSource() {
            let q = QuickLookSource.shared
            let u = URL(fileURLWithPath: "/p/a b.txt")
            FileActions.quickLook(u.path)
            #expect(q.item == u)
            #expect(!q.isPreviewing)
            #expect(!QLPreviewPanel.sharedPreviewPanelExists() || !QLPreviewPanel.shared().isVisible)
            #expect(q.numberOfPreviewItems(in: nil) == 1)
            #expect((q.previewPanel(nil, previewItemAt: 0) as? URL) == u)
            q.close()  // nothing up: no-op
        }

        /// In the preview, ⌘Y closes it and ↑/↓ move the launcher's selection; extra modifiers make it no binding.
        @Test func previewKeys() {
            typealias Q = QuickLookSource
            #expect(Q.previewKey(characters: "y", modifiers: .command, keyCode: 0x10) == .close)
            #expect(Q.previewKey(characters: "Y", modifiers: .command, keyCode: 0x10) == .close)
            #expect(Q.previewKey(characters: "н", modifiers: .command, keyCode: 0x10) == .close)
            #expect(Q.previewKey(characters: "y", modifiers: [.command, .control], keyCode: 0x10) == nil)
            #expect(Q.previewKey(characters: "y", modifiers: [.command, .option], keyCode: 0x10) == nil)
            #expect(Q.previewKey(characters: "y", modifiers: [.command, .shift], keyCode: 0x10) == nil)
            #expect(Q.previewKey(characters: "y", modifiers: [], keyCode: 0x10) == nil)
            // Arrow keys carry the function and numeric-pad flags.
            let arrow: NSEvent.ModifierFlags = [.function, .numericPad]
            #expect(Q.previewKey(characters: "\u{F700}", modifiers: arrow, keyCode: 126) == .up)
            #expect(Q.previewKey(characters: "\u{F701}", modifiers: arrow, keyCode: 125) == .down)
            #expect(Q.previewKey(characters: "\u{F701}", modifiers: arrow.union(.command), keyCode: 125) == nil)
            #expect(Q.previewKey(characters: "\u{F701}", modifiers: arrow.union(.shift), keyCode: 125) == nil)
            #expect(Q.previewKey(characters: "\u{F702}", modifiers: arrow, keyCode: 123) == nil)  // ←
            #expect(Q.previewKey(characters: " ", modifiers: [], keyCode: 49) == nil)
        }

        /// ↑/↓ in the preview move the launcher's selection; ⌘Y closes.
        @Test func previewArrowsMoveTheLaunchersSelection() {
            let q = QuickLookSource.shared
            var moved: [PanelKey] = []
            let saved = q.move
            q.move = { moved.append($0) }
            defer { q.move = saved }
            q.handle(.down)
            q.handle(.up)
            q.handle(.close)  // nothing up: no-op
            #expect(moved == [.down, .up])
        }

        /// The preview follows the launcher's selection while it is up, and only then.
        @Test func previewFollowsTheSelection() {
            let q = QuickLookSource.shared
            let a = URL(fileURLWithPath: "/p/a.txt"), b = URL(fileURLWithPath: "/p/b.txt")
            q.toggle(a)
            q.follow(b)  // not previewing in this host: unchanged
            #expect(q.item == a)
            q.follow(b, previewing: true)
            #expect(q.item == b)
            q.follow(nil, previewing: true)  // a command or fallback row: keep the last file
            #expect(q.item == b)
            #expect(!QLPreviewPanel.sharedPreviewPanelExists() || !QLPreviewPanel.shared().isVisible)
        }

        /// Sent keys are numbered, so the same key twice is still a change the view sees.
        @Test func keyFeedNumbersEachKey() {
            let feed = PanelKeyFeed()
            #expect(feed.last == nil)
            feed.send(.down)
            feed.send(.down)
            #expect(feed.last == PanelKeyFeed.Sent(key: .down, n: 2))
        }

        /// The Quick Look key monitor swallows ⌘Y and ↑/↓ only when the preview panel holds key.
        @Test func quickLookKeyMonitorHandlesPreviewEvents() throws {
            let q = QuickLookSource()
            var moved: [PanelKey] = []
            q.move = { moved.append($0) }

            func keyEvent(_ chars: String, mods: NSEvent.ModifierFlags, code: UInt16, repeat isRepeat: Bool = false) throws -> NSEvent {
                try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: code))
            }

            let letter = try keyEvent("a", mods: [], code: 0)
            #expect(q.filterKeyDown(letter, inPreviewPanel: true) === letter)

            let down = try keyEvent("\u{F701}", mods: [.function, .numericPad], code: 125)
            #expect(q.filterKeyDown(down) === down, "other windows keep their arrows")
            #expect(q.filterKeyDown(down, inPreviewPanel: true) == nil)
            let up = try keyEvent("\u{F700}", mods: [.function, .numericPad], code: 126)
            #expect(q.filterKeyDown(up, inPreviewPanel: true) == nil)
            #expect(moved == [.down, .up])

            // Holding ⌘Y swallows the repeat without closing; a fresh press closes.
            q.previewingForTesting = true
            let repeatCmdY = try keyEvent("y", mods: .command, code: 0x10, repeat: true)
            #expect(q.filterKeyDown(repeatCmdY, inPreviewPanel: true) == nil)
            #expect(q.isPreviewing)
            let freshCmdY = try keyEvent("y", mods: .command, code: 0x10, repeat: false)
            #expect(q.filterKeyDown(freshCmdY, inPreviewPanel: true) == nil)
            #expect(!q.isPreviewing)

            // The monitor closure preserves nil when swallowing events and passes through once deallocated.
            var weakSource: QuickLookSource? = QuickLookSource()
            weakSource?.move = { moved.append($0) }
            let handler = QuickLookSource.makeKeyMonitorHandler(for: try #require(weakSource), inPreviewPanel: true)
            #expect(handler(down) == nil, "monitor closure must return nil when swallowing a key")
            #expect(handler(repeatCmdY) == nil, "monitor closure must swallow ⌘Y repeats")
            #expect(handler(letter) === letter)
            weakSource = nil
            #expect(handler(down) === down, "deallocated source passes events through unchanged")
        }

        @Test func quickLookClosesWhenPreviewingAndDefaultErrorHandlersHandleMissingFiles() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.missing = ["/p/gone.txt"]
            #expect(!FileActions.copyFile("/p/gone.txt"))
            #expect(!FileActions.quickLook("/p/gone.txt"))

            QuickLookSource.shared.previewingForTesting = true
            defer { QuickLookSource.shared.previewingForTesting = false }
            #expect(FileActions.quickLook("/p/gone.txt"))
            #expect(!QuickLookSource.shared.isPreviewing)
        }
    }

    @Suite @MainActor
    struct ActionsMenuTests {
        private func run(_ item: NSMenuItem?) {
            (item?.representedObject as? ActionsMenu.Target)?.run(nil)
        }

        @Test func itemsWithoutOpenWithApps() {
            let env = TestEnv()
            defer { env.tearDown() }
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/x.txt")), app: env.app)
            #expect(
                menu.items.map(\.title) == [
                    "Open", "Open With", "Reveal in Finder", "Quick Look", "Copy Path", "Copy File", "Open Folder in Terminal", "",
                    "Move to Trash",
                ])
            #expect(menu.items[7].isSeparatorItem)
            #expect(!menu.autoenablesItems)
            #expect(menu.item(withTitle: "Open With")?.isEnabled == false)
            #expect(menu.item(withTitle: "Open With")?.submenu == nil)
            let others = menu.items.filter { !$0.isSeparatorItem && $0.title != "Open With" }
            #expect(others.allSatisfy { $0.isEnabled })
        }

        @Test func openWithListsUpToTwelveApps() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.appsToOpen = (0..<15).map { URL(fileURLWithPath: "/Applications/App\($0).app") }
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/x.txt")), app: env.app)
            let with = menu.item(withTitle: "Open With")
            #expect(with?.isEnabled == true)
            #expect(with?.submenu?.items.count == 12)
            run(with?.submenu?.items.first)
            #expect(env.workspace.openedWith.first?.app == URL(fileURLWithPath: "/Applications/App0.app"))
        }

        @Test func eachItemRunsItsAction() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let path = env.file("x.txt")
            let menu = ActionsMenu.build(for: .file(Wire.hit(path)), app: env.app)
            let g = env.app.recentsGeneration
            run(menu.item(withTitle: "Open"))
            #expect(env.workspace.opened == [URL(fileURLWithPath: path)])
            #expect(env.app.recents.paths == [path])
            #expect(env.app.recentsGeneration == g + 1)
            run(menu.item(withTitle: "Reveal in Finder"))
            #expect(env.workspace.revealed.count == 1)
            run(menu.item(withTitle: "Copy Path"))
            #expect(env.pasteboard.string(forType: .string) == path)
            run(menu.item(withTitle: "Copy File"))
            #expect(env.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] == [URL(fileURLWithPath: path)])
        }

        /// Item 9: Open on a file that is gone reports it, records no recent and keeps the launcher up.
        @Test func openOnAMissingFile() {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.missing = ["/p/gone.txt"]
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/gone.txt")), app: env.app)
            let g = env.app.recentsGeneration
            run(menu.item(withTitle: "Open"))
            #expect(env.app.actionError == "“gone.txt” is gone: moved or deleted")
            #expect(env.app.recentsGeneration == g)  // nothing recorded
            #expect(env.panel.hides == 0)
            run(menu.item(withTitle: "Reveal in Finder"))
            #expect(env.workspace.revealed.isEmpty)
            #expect(env.panel.hides == 0)
            env.app.actionError = nil
            run(menu.item(withTitle: "Copy File"))
            #expect(env.app.actionError == "“gone.txt” is gone: moved or deleted")
            #expect((env.pasteboard.readObjects(forClasses: [NSURL.self]) ?? []).isEmpty)
            env.app.actionError = nil
            run(menu.item(withTitle: "Quick Look"))
            #expect(env.app.actionError == "“gone.txt” is gone: moved or deleted")
            env.app.actionError = nil
            env.workspace.apps["com.apple.Terminal"] = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            run(menu.item(withTitle: "Open Folder in Terminal"))
            #expect(env.app.actionError == "“gone.txt” is gone: moved or deleted")
            #expect(env.workspace.openedWith.isEmpty)
        }

        /// Item 10: an Open With launch error reaches the footer.
        @Test func openWithFailureShowsTheError() async {
            let env = TestEnv()
            defer { env.tearDown() }
            env.workspace.appsToOpen = [URL(fileURLWithPath: "/Applications/Preview.app")]
            env.workspace.openWithError = TestError("damaged")
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/x.txt")), app: env.app)
            run(menu.item(withTitle: "Open With")?.submenu?.items.first)
            #expect(await eventually { env.app.actionError == "Couldn't open with Preview: damaged" })
        }

        @Test func terminalFailureShowsTheError() {
            let env = TestEnv()
            defer { env.tearDown() }
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/x.txt")), app: env.app)
            run(menu.item(withTitle: "Open Folder in Terminal"))
            #expect(env.app.actionError == "Couldn't find Terminal")
            #expect(env.panel.shows == 1)
        }

        @Test func trash() async {
            let env = TestEnv()
            defer { env.tearDown() }
            let menu = ActionsMenu.build(for: .file(Wire.hit("/p/x.txt")), app: env.app)
            let g = env.app.recentsGeneration
            run(menu.item(withTitle: "Move to Trash"))
            #expect(env.workspace.trashed == [URL(fileURLWithPath: "/p/x.txt")])
            #expect(env.app.recentsGeneration == g + 1)

            env.workspace.trashError = TestError("locked")
            run(menu.item(withTitle: "Move to Trash"))
            #expect(env.app.actionError == "Couldn't move to Trash: locked")
        }

        @Test func showPopsUpOnlyOverAPanel() {
            let env = TestEnv()
            defer { env.tearDown() }
            var shown: [[String]] = []
            let saved = ActionsMenu.popUp
            ActionsMenu.popUp = { menu, _, _ in shown.append(menu.items.map(\.title)) }
            defer { ActionsMenu.popUp = saved }
            ActionsMenu.show(for: .file(Wire.hit("/p/x.txt")), in: nil, app: env.app)
            #expect(shown.isEmpty)
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
            panel.contentView = NSView()
            ActionsMenu.show(for: .file(Wire.hit("/p/x.txt")), in: panel, app: env.app)
            #expect(shown.first?.first == "Open")
            #expect(shown.first?.last == "Move to Trash")
        }

        /// ⌘K's menu opens under the selected row, or under the search field when the row is out of view.
        @Test func menuAnchorsAtTheSelectedRow() {
            let field = CGRect(x: 0, y: 0, width: 680, height: 50)
            let list = CGRect(x: 0, y: 60, width: 680, height: 360)
            let row = CGRect(x: 4, y: 100, width: 672, height: 34)
            let i = PanelGeometry.inset
            #expect(PanelGeometry.menuAnchor(row: row, list: list, field: field) == CGPoint(x: 4 + i, y: 134))
            // Cut off at the bottom of the list: the list's bottom edge.
            let low = CGRect(x: 4, y: 400, width: 672, height: 34)
            #expect(PanelGeometry.menuAnchor(row: low, list: list, field: field) == CGPoint(x: 4 + i, y: 420))
            // Scrolled out of view, or never laid out: under the search field.
            let gone = CGRect(x: 4, y: 500, width: 672, height: 34)
            #expect(PanelGeometry.menuAnchor(row: gone, list: list, field: field) == CGPoint(x: i, y: 50))
            #expect(PanelGeometry.menuAnchor(row: nil, list: list, field: field) == CGPoint(x: i, y: 50))

            let g = PanelGeometry()
            g.field = field
            g.list = list
            g.rows["/p/x.txt"] = row
            #expect(g.menuAnchor(rowID: "/p/x.txt") == CGPoint(x: 4 + i, y: 134))
            #expect(g.menuAnchor(rowID: "/p/other") == CGPoint(x: i, y: 50))
        }

        /// New rows keep the frames of rows still shown (a row that didn't move
        /// never reports again) and drop the rest, so the map stays small.
        @Test func newRowsKeepFramesOfRowsStillShown() {
            let g = PanelGeometry()
            g.list = CGRect(x: 0, y: 60, width: 680, height: 360)
            let top = CGRect(x: 4, y: 100, width: 672, height: 34)
            g.rows = ["/p/plover.txt": top, "/p/plum.txt": CGRect(x: 4, y: 134, width: 672, height: 34)]
            g.rowsChanged(keeping: ["/p/plover.txt", "/p/new.txt"])
            #expect(g.rows == ["/p/plover.txt": top])
            #expect(g.menuAnchor(rowID: "/p/plover.txt") == CGPoint(x: 4 + PanelGeometry.inset, y: 134))
            // The dropped row (and one not laid out yet) opens under the field.
            #expect(g.menuAnchor(rowID: "/p/plum.txt") == CGPoint(x: PanelGeometry.inset, y: 50))
            #expect(g.menuAnchor(rowID: "/p/new.txt") == CGPoint(x: PanelGeometry.inset, y: 50))
        }

        /// The anchor is measured from the top left; an unflipped view counts from the bottom.
        @Test func menuAnchorInViewCoordinates() {
            final class Flipped: NSView { override var isFlipped: Bool { true } }
            let plain = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 460))
            let flipped = Flipped(frame: plain.frame)
            #expect(PanelGeometry.viewPoint(CGPoint(x: 10, y: 100), in: flipped) == NSPoint(x: 10, y: 100))
            #expect(PanelGeometry.viewPoint(CGPoint(x: 10, y: 100), in: plain) == NSPoint(x: 10, y: 360))
        }

        @Test func showPopsUpAtTheSelectedRow() {
            let env = TestEnv()
            defer { env.tearDown() }
            var at: [NSPoint] = []
            let saved = ActionsMenu.popUp
            ActionsMenu.popUp = { _, p, _ in at.append(p) }
            defer { ActionsMenu.popUp = saved }
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 460), styleMask: [.borderless], backing: .buffered, defer: true)
            panel.contentView = NSView()
            let g = PanelGeometry()
            g.list = CGRect(x: 0, y: 60, width: 680, height: 360)
            g.rows["/p/x.txt"] = CGRect(x: 4, y: 100, width: 672, height: 34)
            ActionsMenu.show(for: .file(Wire.hit("/p/x.txt")), in: panel, app: env.app, geometry: g)
            #expect(at == [NSPoint(x: 4 + PanelGeometry.inset, y: 460 - 134)])
        }

        /// Like ↵, an action that sends you to another app puts the launcher
        /// away, unless it failed at once and its error line needs reading.
        @Test func erroredActionKeepsTheLauncherUp() {
            let env = TestEnv()
            defer { env.tearDown() }
            let path = env.file("x.txt")
            let menu = ActionsMenu.build(for: .file(Wire.hit(path)), app: env.app)
            run(menu.item(withTitle: "Copy Path"))
            #expect(env.panel.hides == 0)  // copying stays in the launcher
            run(menu.item(withTitle: "Open"))
            #expect(env.panel.hides == 1)
            run(menu.item(withTitle: "Open Folder in Terminal"))  // no Terminal: errors
            #expect(env.app.actionError == "Couldn't find Terminal")
            #expect(env.panel.hides == 1)
        }

        // Real Security framework, read-only: a system app nothing launches.
        @Test func codeSignatureAnswersFromTheIdentityCheckThenFullValidationOffTheMainThread() async {
            let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
            CodeSignature.reset()
            defer { CodeSignature.reset() }
            #expect(CodeSignature.identityFlags.contains(SecCSFlags(rawValue: kSecCSDoNotValidateResources)))
            #expect(!CodeSignature.fullFlags.contains(SecCSFlags(rawValue: kSecCSDoNotValidateResources)))
            #expect(CodeSignature.satisfies(calculator, requirement: "anchor apple"))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full], "the full check, resources included, runs once in the background")
            #expect(CodeSignature.satisfies(calculator, requirement: "anchor apple"))
            #expect(CodeSignature.checks == [.identity, .full], "then the answer is cached")
            #expect(!CodeSignature.satisfies(calculator, requirement: "identifier \"com.example.nope\""))
            await CodeSignature.settle()
            #expect(CodeSignature.checks == [.identity, .full, .identity], "a failed identity check needs no full one")
            #expect(!CodeSignature.satisfies(URL(fileURLWithPath: "/nonexistent/Nope.app"), requirement: "anchor apple"))
        }

        /// An app whose identity checks out but whose resources were changed (an Electron editor's
        /// JavaScript, say) stops being trusted once the full check finishes.
        @Test func codeSignatureDistrustsAnAppWhoseResourcesFailTheFullCheck() async {
            let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
            CodeSignature.reset()
            defer { CodeSignature.reset() }
            CodeSignature.validator = { _, _, flags in flags == CodeSignature.identityFlags }
            #expect(CodeSignature.satisfies(calculator, requirement: "anchor apple"), "identity only so far")
            await CodeSignature.settle()
            #expect(!CodeSignature.satisfies(calculator, requirement: "anchor apple"))
        }
    }
}
