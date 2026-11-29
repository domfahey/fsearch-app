import AppKit
import FSearchKit
import Foundation
import SwiftUI
import Testing

@testable import FSearch

extension AppTests {
    @Suite @MainActor
    struct PanelControllerTests {
        @Test func theTestHostsPanelCanNeverBecomeKey() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            #expect(pc.panel?.canBecomeKey == false)
            #expect(pc.panel?.isKeyWindow == false)
            #expect(pc.panel?.alphaValue == 0)
        }

        @Test func showHideResumesTheSession() async {
            let env = TestEnv()
            defer { env.tearDown() }
            env.daemon.onSearch = { q in SearchReply(tookUs: 500, hits: [Wire.hit("/p/\(q).txt"), Wire.hit("/p/\(q)2.txt")]) }
            let pc = PanelController()
            #expect(!pc.isVisible)
            pc.show(app: env.app)
            #expect(pc.isVisible)
            #expect(pc.panel?.isFloatingPanel == true)
            #expect(pc.panel?.canBecomeKey == false)  // inert host
            #expect(env.app.search.query == "")
            env.app.search.query = "heron"
            env.app.search.mode = .content
            pc.hide(returnFocus: false)
            #expect(!pc.isVisible)
            pc.hide(returnFocus: false)  // already hidden: no-op
            // Reopening within a minute resumes the query and mode.
            pc.toggle(app: env.app)
            #expect(pc.isVisible)
            #expect(env.app.search.query == "heron")
            #expect(env.app.search.mode == .content)
            pc.toggle(app: env.app)
            #expect(!pc.isVisible)
        }

        @Test func showReusesHostingViewAcrossReopens() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            pc.show(app: env.app)
            let first = pc.panel?.contentView
            #expect(first != nil)
            pc.hide(returnFocus: false)
            pc.show(app: env.app)
            #expect(pc.panel?.contentView === first)
            pc.hide(returnFocus: false)
        }

        @Test func hidingThePanelDropsAHeldKey() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            pc.show(app: env.app)
            env.app.search.query = "slow"  // its search hasn't answered
            #expect(PanelInput.gate(.enter, held: &pc.held.key, model: env.app.search) == nil)
            #expect(pc.held.key.held == .enter)
            pc.hide(returnFocus: false)
            #expect(pc.held.key.held == nil)
        }

        /// `-UITestShowPanel` is read from the app's own options, not the process's.
        @Test func thePanelFollowsTheAppsShowPanelOption() {
            let env = TestEnv()
            defer { env.tearDown() }
            let plain = PanelController()
            plain.install(app: env.app)
            #expect(!plain.isVisible)
            plain.show(app: env.app)
            #expect(plain.panel?.staysUpWithoutKey == false)
            plain.hide(returnFocus: false)
            var options = env.app.options
            options.showPanel = true
            let app = AppState(
                options: options, defaults: env.defaults, helper: nil,
                names: env.daemon, content: env.daemon, control: env.daemon, clock: env.clock.clock,
                cliAgentInstalled: { false })
            app.panel = env.panel
            let pc = PanelController()
            pc.install(app: app)
            defer { pc.hide(returnFocus: false) }
            #expect(pc.isVisible)
            // It stays up when it loses key, as UI tests need.
            #expect(pc.panel?.staysUpWithoutKey == true)
        }

        @Test func effectsRunTheirActions() async {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            let path = env.file("x.txt")
            let items: [ResultItem] = [.file(Wire.hit(path))]
            pc.perform(.none, items)  // no app yet: ignored
            pc.show(app: env.app)
            pc.perform(.copyPath(0), items)
            #expect(env.pasteboard.string(forType: .string) == path)
            #expect(pc.isVisible)  // copying stays in the launcher
            let count = env.pasteboard.changeCount
            pc.perform(.copyPath(3), items)  // no such row
            #expect(env.pasteboard.changeCount == count)
            #expect(pc.isVisible)
            pc.perform(.reveal(0), items)
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: path)]])
            #expect(!pc.isVisible)
            pc.show(app: env.app)
            pc.perform(.open(0), items)
            #expect(env.workspace.opened == [URL(fileURLWithPath: path)])
            #expect(env.app.recents.paths == [path])
            #expect(!pc.isVisible)
            pc.show(app: env.app)
            pc.perform(.none, items)
            #expect(pc.isVisible)
            pc.perform(.hide, items)
            #expect(!pc.isVisible)
        }

        /// Item 9: ↵ or ⌘↵ on a result that is gone: an error, the launcher stays, no recent.
        @Test func missingFileKeepsTheLauncherUp() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            env.workspace.missing = ["/p/gone.txt"]
            let items: [ResultItem] = [.file(Wire.hit("/p/gone.txt"))]
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            let g = env.app.recentsGeneration
            pc.perform(.open(0), items)
            #expect(env.app.actionError == "“gone.txt” is gone: moved or deleted")
            #expect(pc.isVisible)
            #expect(env.app.recentsGeneration == g)  // nothing recorded
            pc.perform(.reveal(0), items)
            #expect(pc.isVisible)
            #expect(env.workspace.opened.isEmpty && env.workspace.revealed.isEmpty)
        }

        @Test func refusedDefaultOpenKeepsTheLauncherUpAndDoesNotRecordARecent() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            let path = env.file("refused.txt")
            env.workspace.defaultOpenSucceeds = false
            let items: [ResultItem] = [.file(Wire.hit(path))]
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            let generation = env.app.recentsGeneration

            pc.perform(.open(0), items)

            #expect(env.app.actionError == "Couldn't open “refused.txt”")
            #expect(pc.isVisible)
            #expect(env.app.recentsGeneration == generation)
            #expect(env.app.recents.paths.isEmpty)
        }

        /// A-M2: ↵ on an app reveals it in Finder instead of launching it.
        @Test func returnOnALaunchableFileReveals() {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            let items: [ResultItem] = [.file(Wire.hit("/p/Tool.app"))]
            pc.show(app: env.app)
            pc.perform(.open(0), items)
            #expect(env.workspace.revealed == [[URL(fileURLWithPath: "/p/Tool.app")]])
            #expect(env.workspace.opened.isEmpty)
            #expect(!pc.isVisible)
        }

        /// Item 5: the panel lands inside the screen's visible frame.
        @Test func panelFitsTheScreen() throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let pc = PanelController()
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            let frame = try #require(pc.panel?.frame)
            // A host with no screen (headless CI) places nothing to check.
            guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(frame) }) ?? NSScreen.main else { return }
            #expect(screen.visibleFrame.contains(frame), "\(frame) outside \(screen.visibleFrame)")
        }

        /// Render smoke test: the search view in every state the panel can
        /// show (for coverage); each query's model state is checked.
        @Test func searchViewStatesRenderSmoke() async {
            let env = TestEnv()
            defer { env.tearDown() }
            let app = env.app
            env.daemon.onSearch = { q in
                if q.hasPrefix("re:(") { throw DaemonError.daemon("regex parse error") }
                return SearchReply(tookUs: 500, hits: [Wire.hit("/p/\(q).txt"), Wire.hit("/p/folder")])
            }
            env.daemon.onGrep = { _, pattern, _ in Wire.grep([("/p/main.swift", [(3, "  func \(pattern)() {}")])]) }
            let pc = PanelController()
            pc.show(app: app)
            app.openedRecent(env.file("recent.txt"))
            try? await Task.sleep(for: .milliseconds(100))

            app.debugMode = true
            for (q, mode) in [
                ("heron", SearchMode.names), ("re:(", .names), ("?", .names), ("needle", .content),
                ("handler", .symbols), ("grep:needle", .names), ("ext:swift", .content),
            ] {
                app.search.mode = mode
                app.search.query = q
                await app.search.refresh()
                // The view's own refresh (on the query change) may still be in flight.
                let settled = await eventually {
                    switch q {
                    case "re:(": app.search.phase == .failed(.daemon("regex parse error"))
                    case "?", "ext:swift": app.search.phase == .idle  // cheat sheet; filter-only content query waits
                    default: app.search.phase == .results && !app.search.items.isEmpty
                    }
                }
                #expect(settled, "\(q): \(app.search.phase)")
                try? await Task.sleep(for: .milliseconds(60))
            }
            app.showActionError("Couldn't open")
            #expect(app.actionError == "Couldn't open")
            try? await Task.sleep(for: .milliseconds(60))
            pc.hide(returnFocus: false)
            app.debugMode = false
        }

        @Test func indexingPhaseShowsAndPolls() async {
            let env = TestEnv()
            defer { env.tearDown() }
            env.daemon.onSearch = { _ in throw DaemonError.indexing("indexing 5%") }
            env.daemon.onStatus = { _ in throw DaemonError.indexing("indexing 5%") }
            let pc = PanelController()
            pc.show(app: env.app)
            env.app.search.query = "x"
            await env.app.search.refresh()
            #expect(await eventually { env.app.search.phase == .indexing })
            // The message line polls the daemon (every ~2 s) while the panel is up.
            let polled = await eventually(.seconds(5)) { env.daemon.statuses >= 1 }
            #expect(polled, "the message line never polled: phase=\(env.app.search.phase)")
            pc.hide(returnFocus: false)
        }

        /// Not a view behaviour: AppState reacts to every finished search, so a
        /// repeated .failed(.disconnected) (which a phase-change observer in
        /// the view could miss when .loading is never rendered) spends the
        /// budget each time.
        @Test func resultsAndDisconnectsDriveTheRestartBudget() async {
            let env = TestEnv()
            defer { env.tearDown() }
            let status = MenuBarStatus(defaults: env.defaults)
            status.restartBudget = RestartBudget(max: 2)
            status.recoveryCheck = RecoveryCheck(interval: 0)
            env.app.status = status
            // A daemon marked failed while searches work gets re-checked.
            env.daemon.onStatus = { n in
                if n <= 50 { throw DaemonError.disconnected }; return Wire.status()
            }
            await env.app.daemon.refresh()
            #expect(env.app.daemon.state == .failed("The background helper isn't answering."))

            // Results while it is marked failed: re-checked, and it is back.
            env.daemon.onSearch = { _ in SearchReply(tookUs: 1, hits: [Wire.hit("/p/a")]) }
            env.app.search.query = "a"
            await env.app.search.refresh()
            #expect(await eventually { env.app.daemon.state == .running(Wire.status()) })

            // A dropped connection restarts (each restart re-searches, which
            // fails again) until the outage's budget is spent, then stops.
            let statusCalls = env.daemon.statuses
            let searches = env.daemon.searches.count
            env.daemon.onSearch = { _ in throw DaemonError.disconnected }
            env.app.search.query = "ab"
            await env.app.search.refresh()
            let spent = await eventually { status.restartBudget.used == 2 && env.daemon.searches.count == searches + 3 }
            #expect(spent, "used=\(status.restartBudget.used) searches=\(env.daemon.searches.count - searches)")
            // In test mode a restart only re-checks the daemon: one status call each.
            #expect(await eventually { env.daemon.statuses == statusCalls + 2 })
            let afterBudget = (env.daemon.statuses, env.daemon.searches.count)
            try? await Task.sleep(for: .milliseconds(200))
            #expect(status.restartBudget.used == 2)
            #expect(env.daemon.statuses == afterBudget.0, "no restart once the budget is spent")
            #expect(env.daemon.searches.count == afterBudget.1)

            // Results again refill it.
            env.daemon.onSearch = { _ in SearchReply(tookUs: 1, hits: [Wire.hit("/p/a")]) }
            env.app.search.query = "abc"
            await env.app.search.refresh()
            #expect(status.restartBudget.used == 0)
        }

        @Test func shouldRefreshOnPresentAvoidsDuplicateOnlyWhenReusingViewWithChangedQuery() {
            // !reusingView (first mount or different app): always refreshes on present.
            #expect(PanelController.shouldRefreshOnPresent(reusingView: false, previousQuery: "", nextQuery: ""))
            #expect(PanelController.shouldRefreshOnPresent(reusingView: false, previousQuery: "", nextQuery: "needle"))
            #expect(PanelController.shouldRefreshOnPresent(reusingView: false, previousQuery: "old", nextQuery: "new"))
            // Reusing view with same query: .onChange(of: model.query) won't fire, so present must refresh.
            #expect(PanelController.shouldRefreshOnPresent(reusingView: true, previousQuery: "needle", nextQuery: "needle"))
            // Reusing view with changed query: .onChange(of: model.query) will fire, so present skips duplicate refresh.
            #expect(!PanelController.shouldRefreshOnPresent(reusingView: true, previousQuery: "", nextQuery: "needle"))
            #expect(!PanelController.shouldRefreshOnPresent(reusingView: true, previousQuery: "old", nextQuery: "new"))
        }

        @Test func runSearchWindowOpensEmptyWhileAppMenuCarriesOverQueryAndMode() {
            let env = TestEnv()
            defer { env.tearDown() }
            let savedOpen = SearchWindowManager.open
            let savedOpenWithMode = SearchWindowManager.openWithMode
            var openQueries: [String] = []
            var carryCalls: [(query: String, mode: SearchMode)] = []
            SearchWindowManager.open = { _, query in openQueries.append(query) }
            SearchWindowManager.openWithMode = { _, query, mode in carryCalls.append((query, mode)) }
            defer {
                SearchWindowManager.open = savedOpen
                SearchWindowManager.openWithMode = savedOpenWithMode
            }

            let pc = PanelController()
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            // Typing "window" to surface AppCommand.searchWindow must not pre-fill "window" into the new window.
            env.app.search.query = "window"
            env.app.search.mode = .names
            pc.run(.searchWindow)

            #expect(openQueries == [""])
            #expect(carryCalls.isEmpty)
            #expect(!pc.isVisible)

            // Opening Search Window from the FSearch menu (⌘/) still carries over query and non-names mode.
            env.app.search.query = "needle"
            env.app.search.mode = .content
            AppMenuActions.run(.searchWindow, app: env.app)
            #expect(carryCalls.count == 1)
            #expect(carryCalls.first?.query == "needle")
            #expect(carryCalls.first?.mode == .content)
        }

        @Test func searchViewHandlePrecedence() {
            let env = TestEnv()
            defer { env.tearDown() }
            let recent = env.file("recent.txt")
            env.app.openedRecent(recent)

            let held = HeldKeyBox()
            let t0 = ContinuousClock.now
            var now = t0
            held.uptime = { now }
            let menu = AppMenuState(held: held)
            let viewState = PanelViewState()
            var effects: [(PanelEffect, [String])] = []
            var commands: [AppCommand] = []
            let view = SearchView(
                model: env.app.search, viewState: viewState, held: held, keys: PanelKeyFeed(),
                geometry: PanelGeometry(), menu: menu, isVisible: { true },
                onEffect: { e, items in effects.append((e, items.map(\.path))) },
                onSelect: { _ in },
                onCommand: { commands.append($0) },
                app: env.app
            )

            // 1. FSearch menu takes precedence: ⌘/ opens it, typing goes to filter (.ignored), ↵ runs menu action.
            #expect(view.handle(PanelInput.Press(key: "/", characters: "/", command: true)) == .handled)
            #expect(menu.isOpen)
            #expect(view.handle(PanelInput.Press(key: "g", characters: "g")) == .ignored)
            menu.model.filter = "github"
            #expect(view.handle(PanelInput.Press(key: .return)) == .handled)
            #expect(!menu.isOpen)
            #expect(env.workspace.opened.last?.absoluteString == "https://github.com/domfahey/fsearch-app")
            #expect(effects.isEmpty)

            // 2. PanelInput.key & swallows when menu is closed.
            #expect(view.handle(PanelInput.Press(key: "a", characters: "a")) == .ignored)
            #expect(view.handle(PanelInput.Press(key: .return, option: true)) == .handled)
            #expect(view.handle(PanelInput.Press(key: .return, isRepeat: true)) == .handled)
            #expect(effects.isEmpty && held.key.held == nil)

            // 3. ExternalOpenGuard blocks activation keys during the guard window, while allowing navigation.
            held.external.arm(at: t0)
            now = t0.advanced(by: .milliseconds(100))
            #expect(view.handle(PanelInput.Press(key: .return)) == .handled)
            #expect(effects.isEmpty && held.key.held == nil)
            #expect(view.handle(PanelInput.Press(key: .downArrow)) == .handled)
            #expect(viewState.state.selection == 0)  // 1 recent row -> clamped to 0, didn't activate
            #expect(effects.allSatisfy { $0.0 == .none })
            effects.removeAll()

            // 4. After the guard window expires, PanelInput.gate holds when results aren't current, and acts when current.
            now = t0.advanced(by: ExternalOpenGuard.window)
            env.app.search.query = "pending"
            #expect(view.handle(PanelInput.Press(key: .return)) == .handled)
            #expect(held.key.held == .enter)
            #expect(effects.isEmpty)

            held.key.cancel()
            env.app.search.query = ""
            #expect(view.handle(PanelInput.Press(key: .return)) == .handled)
            #expect(held.key.held == nil)
            #expect(effects.count == 1)
            #expect(effects.first?.0 == .open(0))
            #expect(effects.first?.1 == [recent])
            #expect(commands.isEmpty)
        }

        @Test func returnOnSelectedSavedSearchRunsOnSavedSearchAndRendersSection() async throws {
            let env = TestEnv()
            defer { env.tearDown() }
            let saved = SavedSearch(name: "Swift Docs", query: "doc", mode: .content)
            _ = env.app.savedSearches.add(saved)
            env.daemon.onSearch = { _ in SearchReply(tookUs: 1, hits: []) }
            env.app.search.query = "swift"
            await env.app.search.refresh()

            let viewState = PanelViewState(state: PanelState(selection: 0), savedSearches: [saved])
            var ran: [SavedSearch] = []
            let view = SearchView(
                model: env.app.search, viewState: viewState, held: HeldKeyBox(), keys: PanelKeyFeed(),
                geometry: PanelGeometry(), menu: AppMenuState(), isVisible: { true },
                onEffect: { _, _ in }, onSelect: { _ in }, onCommand: { _ in },
                onSavedSearch: { ran.append($0) }, app: env.app
            )

            #expect(view.handle(PanelInput.Press(key: .return)) == .handled)
            #expect(ran == [saved])

            let hosted = SearchView(
                model: env.app.search, viewState: PanelViewState(savedSearches: []), held: HeldKeyBox(), keys: PanelKeyFeed(),
                geometry: PanelGeometry(), menu: AppMenuState(), isVisible: { true },
                onEffect: { _, _ in }, onSelect: { _ in }, onCommand: { _ in },
                onSavedSearch: { ran.append($0) }
            ).environmentObject(env.app)
            let w = await render(hosted)
            defer { w.close() }
            NotificationCenter.default.post(name: SavedSearchStore.didChangeNotification, object: env.app.savedSearches)
            #expect(await axWait("Saved Searches", in: w) != nil)
            try #require(await axWait(id: "saved-\(saved.id.uuidString)", in: w)).press()
            #expect(ran == [saved, saved])
        }

        @Test func panelControllerLoadsSavedSearchesAndRunsSavedSearchThroughSeam() {
            let env = TestEnv()
            defer { env.tearDown() }
            let saved = SavedSearch(name: "Project Notes", query: "notes")
            _ = env.app.savedSearches.add(saved)

            var opened: [SavedSearch] = []
            let prev = SearchWindowManager.openSavedSearch
            SearchWindowManager.openSavedSearch = { _, s in opened.append(s) }
            defer { SearchWindowManager.openSavedSearch = prev }

            let pc = PanelController()
            pc.show(app: env.app)
            defer { pc.hide(returnFocus: false) }
            #expect(pc.viewState.savedSearches == [saved])

            pc.run(saved)
            #expect(opened == [saved])
            #expect(!pc.isVisible)
        }
    }
}
