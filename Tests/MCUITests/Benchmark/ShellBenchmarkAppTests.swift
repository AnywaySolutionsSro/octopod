import AppKit
import Foundation
import MCProtocol
import Testing
@testable import MCUI

/// LOOP1: the running app as the benchmark sees it, and the app starting a benchmark only
/// when launched with one.
@MainActor
@Suite(.serialized)
struct ShellBenchmarkAppTests {
    static func session(_ id: String, cost: Double?, drive: SessionDrive? = .structured, at seconds: TimeInterval = 0) -> SessionInfo {
        SessionInfo(
            id: id, name: id, projectPath: "/nonexistent/p", status: .idle, lastActivity: Date(timeIntervalSince1970: seconds),
            task: nil, costUSD: cost, drive: drive)
    }

    static func launch(_ options: Result<BenchmarkOptions, BenchmarkOptionsError>, folder: URL, quits: @escaping @MainActor () -> Void) -> BenchmarkLaunch {
        var launch = BenchmarkLaunch(
            options: options, directory: folder, windows: { [] }, screens: { NSScreen.screens }, pointer: { NSPoint(x: 4, y: 5) },
            quit: quits)
        launch.timing.ready = 0.2
        launch.timing.poll = 0.02
        return launch
    }

    @Test func withoutTheFlagNoBenchmarkStarts() throws {
        let rig = try ShellRig()
        let shell = AppShell(environment: rig.environment())
        #expect(shell.benchmarkRun == nil)
    }

    /// Launched with the flag before a role is chosen: the run waits, gives up, writes why,
    /// and quits the app.
    @Test(.timeLimit(.minutes(15))) func aLaunchWithTheFlagRunsAndQuits() async throws {
        let rig = try ShellRig()
        let folder = rig.root.base.appendingPathComponent("octopod-loop")
        var quits = 0
        var environment = rig.environment()
        environment.benchmark = Self.launch(.success(BenchmarkOptions(tag: "shell")), folder: folder) { quits += 1 }
        let shell = AppShell(environment: environment)
        let result = try #require(await shell.benchmarkRun?.value)
        #expect(result.error == "gave up waiting for a role")
        #expect(quits == 1)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("result-shell.json").path))
        let failed = AppShell(environment: { () -> AppEnvironment in
            var bad = rig.environment()
            bad.benchmark = Self.launch(.failure(.invalid("--benchmark-tag")), folder: folder) {}
            return bad
        }())
        #expect(await failed.benchmarkRun?.value.error == "--benchmark-tag has a missing or invalid value")
    }

    @Test(.timeLimit(.minutes(15))) func theAppSaysWhatItWaitsForAndOpensConversations() async throws {
        let rig = try ShellRig()
        var quits = 0
        let launch = Self.launch(.success(BenchmarkOptions()), folder: rig.root.base) { quits += 1 }
        let shell = AppShell(environment: rig.environment())
        let app = ShellBenchmarkApp(launch: launch, shell: shell)
        #expect(app.waitingFor == "a role")
        shell.setup.role = .both
        shell.choose()
        #expect(await eventually { app.waitingFor != "the connection" && app.waitingFor != "a role" })
        shell.model.sessions = []
        #expect(app.waitingFor == "sessions")
        shell.model.sessions = [
            Self.session("cheap", cost: 1, at: 1), Self.session("terminal", cost: 9, drive: .terminal, at: 9),
            Self.session("dear", cost: 5, at: 2), Self.session("new", cost: nil, at: 10), Self.session("newer", cost: nil, at: 11),
            Self.session("old", cost: 0.5, at: 0), Self.session("older", cost: nil, at: -1),
        ]
        #expect(app.waitingFor == nil)
        #expect(app.sessionCandidates == ["newer", "new", "dear", "cheap", "old"], "the newest three, then the dearest three")
        app.open(session: "dear")
        #expect(shell.model.selection.area == .sessions && shell.model.selection.sessionId == "dear")
        #expect(app.loadedRows(of: "nobody") == nil)
        let store = shell.model.timeline(for: "dear")
        await app.startPagedReplay()
        #expect(app.conversationFrame(at: 1, phase: .sessionSwitch) == nil)
        store.state = .loading
        #expect(app.loadedRows(of: "dear") == nil)
        store.state = .ready
        #expect(app.loadedRows(of: "dear") == 0)
        #expect(app.link == "local" && app.versionLabel == shell.versionLabel)
        #expect(app.pointer == NSPoint(x: 4, y: 5))
        #expect(app.mainWindow() == nil)
        #expect(app.screens.count == NSScreen.screens.count)
        app.quit()
        #expect(quits == 1)
        // The app's scroll events go to AppKit's own handling (a windowless view: nothing moves).
        let view = NSScrollView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        launch.deliver(view, try #require(ScrollDriver.event(pixels: 3, at: .zero)))
        #expect(view.contentView.bounds.origin == .zero)
        #expect(launch.memory().footprintMB > 0, "the run reads this process's memory")
        shell.lock.activate()
        #expect(app.waitingFor == "the app to be unlocked", "never measured behind the lock")
        await shell.shutdown()
    }

    /// The panels move without the sidebar's choice being saved, and the diagnostics' probe
    /// is on for the run only: the setting is never written, and off is the setting again.
    @Test func panelsAndDiagnosticsChangeNoSetting() throws {
        let rig = try ShellRig()
        let shell = AppShell(environment: rig.environment())
        let app = ShellBenchmarkApp(launch: Self.launch(.success(BenchmarkOptions()), folder: rig.root.base) {}, shell: shell)
        let pinned = shell.sidebar.isPinned
        app.toggleSidebarPin()
        #expect(shell.sidebar.isPinned != pinned)
        #expect(SidebarPreferences(defaults: rig.scratch.defaults).keepsSidebarOpen == false)
        #expect(rig.scratch.defaults.object(forKey: SidebarPreferences.keepOpenKey) == nil, "nothing saved")
        app.toggleSidebarPin()
        #expect(shell.sidebar.isPinned == pinned)
        app.toggleSessionList()
        #expect(!shell.model.isSessionListShown)
        app.toggleSessionList()
        var seconds = 0
        app.runDiagnostics(true) { _ in seconds += 1 }
        #expect(shell.diagnostics.isOn && shell.diagnostics.onSecond != nil)
        #expect(!shell.settings.performanceDiagnostics)
        #expect(rig.scratch.defaults.object(forKey: AppPreferences.performanceDiagnosticsKey) == nil)
        app.runDiagnostics(false, onSecond: nil)
        #expect(!shell.diagnostics.isOn && shell.diagnostics.onSecond == nil)
        shell.settings.performanceDiagnostics = true
        app.runDiagnostics(false, onSecond: nil)
        #expect(shell.diagnostics.isOn, "back to the setting, which is on")
        #expect(shell.diagnostics.writesLog, "the owner's setting writes the log")
        app.runDiagnostics(true) { _ in }
        #expect(shell.diagnostics.isOn && !shell.diagnostics.writesLog, "a run's probe never writes the log, even with the setting on")
        app.runDiagnostics(false, onSecond: nil)
        #expect(shell.diagnostics.writesLog)
    }

    /// PERF2: the inspector and the Supervisor panel move without saving either choice; the
    /// project page and its tabs open as by hand; asking for the window goes to the shell.
    @Test func theNewTransitionsSaveNothing() throws {
        let rig = try ShellRig()
        let shell = AppShell(environment: rig.environment())
        let app = ShellBenchmarkApp(launch: Self.launch(.success(BenchmarkOptions()), folder: rig.root.base) {}, shell: shell)
        let model = shell.model
        let before = model.sessionInspector.state
        app.toggleInspector()
        #expect(model.sessionInspector.state == before, "no session shown")
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: [Self.session("s", cost: nil)], pending: [])))
        app.open(session: "s")
        #expect(model.canToggleInspector)
        model.sessionResized(to: SessionWidthClass(width: 2_000, windowWidth: 3_000))
        let shown = model.sessionInspector.state.isShown
        app.toggleInspector()
        #expect(model.sessionInspector.state.isShown != shown)
        model.sessionResized(to: SessionWidthClass(width: 300, windowWidth: 400))
        app.toggleInspector()
        #expect(model.sessionInspector.state.isOverlaid)
        #expect(rig.scratch.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.contains("nspector") }, "nothing saved")
        app.toggleSupervisorPanel()
        #expect(model.supervisorPanel.isOpen && !model.supervisorPanel.isFocused)
        app.toggleSupervisorPanel()
        #expect(!model.supervisorPanel.isOpen)
        #expect(rig.scratch.defaults.object(forKey: SupervisorPanelMemory.openKey) == nil, "nothing saved")
        model.apply(.projects([ProjectInfo(name: "p", path: "/nonexistent/p")]))
        #expect(app.projectPaths == ["/nonexistent/p"])
        app.openProject("/nonexistent/p")
        #expect(model.selection.projectPath == "/nonexistent/p")
        app.showProjectTab(ProjectTab.allCases.count + 1)
        #expect(model.projectPage?.tab == .sessions, "wraps round")
        var opened = 0
        shell.windowOpener = { opened += 1 }
        app.showWindow()
        #expect(opened == 1)
    }

    /// PERF2: a fixture launch starts no role. The shell runs as the Studio with the fixture's
    /// stand-in host: connected, with its projects and sessions, and a conversation that loads
    /// when opened. The result goes to the folder the options name.
    @Test(.timeLimit(.minutes(15))) func aFixtureLaunchStartsNoRole() async throws {
        let rig = try ShellRig()
        let folder = rig.root.base.appendingPathComponent("studio-loop")
        var options = BenchmarkOptions(scenario: .transitions, tag: "fixture")
        options.fixture = true
        options.outputDirectory = folder
        var environment = rig.environment()
        environment.benchmark = Self.launch(.success(options), folder: rig.root.base.appendingPathComponent("unused")) {}
        let shell = AppShell(environment: environment)
        #expect(shell.benchmarkUsesFixture)
        #expect(shell.role == .both && shell.coordinator == nil && shell.benchmarkFixture != nil)
        let model = shell.model
        #expect(model.connection == .connected && model.sessions.count == BenchmarkFixture.lengths.count)
        #expect(model.projects.count == BenchmarkFixture.projectPaths.count)
        let app = ShellBenchmarkApp(launch: Self.launch(.success(options), folder: folder) {}, shell: shell)
        let others = app.sessionCandidates.filter { $0 != "bench-0" }
        let sequence = BenchmarkRun.switches(count: 100, others: others, home: "bench-0")
        #expect(Set(sequence.prefix(10)).count > AppModel.timelineCacheSize)
        model.openLiveView(sessionId: "bench-2")
        #expect(await eventually { model.timelines["bench-2"]?.state == .ready })
        let result = try #require(await shell.benchmarkRun?.value)
        #expect(result.error == "no window" && result.fixture)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("result-fixture.json").path))
        #expect(!FileManager.default.fileExists(atPath: rig.root.base.appendingPathComponent("unused").path))
        let idle = try #require(app.conversationFrame(at: 0, phase: .liveResize))
        #expect(idle.displayed == nil && idle.visible.isEmpty && idle.moves == 0 && idle.layouts == 0)
        app.runDiagnostics(true, onSecond: nil)
        // A ready model is not evidence that the view has presented anything.
        let frame = try #require(app.conversationFrame(at: 1, phase: .sessionSwitch))
        #expect(frame.state == "rows" && frame.session == model.selection.sessionId)
        #expect(frame.displayed == [] && frame.visible.isEmpty && frame.anchorOffset == nil)
        #expect(frame.newest == model.selectedTimeline?.visibleRows.last?.id)
        #expect(ConversationPhase.empty.benchmarkState == "empty")
        #expect(ConversationPhase.unavailable("private error").benchmarkState == "unavailable")

        await app.startPagedReplay()
        app.open(session: "bench-2")
        #expect(await eventually { model.selectedTimeline?.visibleRows.last?.id == "s2-i4999" })
        let output = BenchmarkOutput(directory: folder, tag: "trace", date: Fixtures.now) { _ in }
        let trace = BenchmarkRun(options: .success(options), app: app, output: output,
                                 memory: ProcessMemory.sample, deliver: { _, _ in })
        trace.result.fixture = true
        trace.recorder.enter(.sessionSwitch)
        trace.recordConversationFrame(at: 2)
        #expect(trace.result.conversationEndOfTurn == nil)
        // A change later in the turn must be sampled afresh while keeping the raw tick.
        let watch = try #require(model.selectedTimeline?.watchID)
        let extra = TimelineItem(id: "s2-i5000", at: BenchmarkFixture.epoch, kind: .assistantText(text: "Next"))
        model.apply(.timelinePage(sessionId: "bench-2", watch: watch, page: .delta([extra])))
        #expect(await eventually { trace.result.conversationEndOfTurn?.count == 1 })
        trace.recorder.enter(.liveResize)
        trace.recordConversationFrame(at: 3)
        trace.recordConversationFrame(at: 4)
        #expect(await eventually { trace.result.conversationEndOfTurn?.count == 2 })
        let decoded = try JSONDecoder().decode(BenchmarkResult.self, from: trace.result.encoded())
        let frames = try #require(decoded.conversationFrames)
        #expect(frames.map(\.phase) == [.sessionSwitch, .liveResize, .liveResize])
        #expect(frames.map(\.timestamp) == [2, 3, 4])
        let late = try #require(decoded.conversationEndOfTurn)
        #expect(late.map(\.tick) == [0, 2])
        #expect(late.map(\.frame.phase) == [.sessionSwitch, .liveResize])
        #expect(late.allSatisfy { $0.frame.newest == extra.id && $0.frame.displayed == [] })
        #expect(frames.allSatisfy { $0.watch != nil && $0.watch == model.selectedTimeline?.watchID })
        #expect(frames.map(\.newest) == ["s2-i4999", extra.id, extra.id])
        #expect(frames.allSatisfy { $0.displayed == [] && $0.visible.isEmpty })
        // A sample begun before a phase change is still raw evidence. Its
        // end-of-turn sample no longer describes the phase that scheduled it.
        trace.recordConversationFrame(at: 5)
        trace.recorder.enter(.setup)
        #expect(await eventually { trace.turnObserver == nil })
        #expect(trace.result.conversationFrames?.count == 4 && trace.result.conversationEndOfTurn?.count == 2)
        app.runDiagnostics(false, onSecond: nil)
        await shell.shutdown()
    }
}
