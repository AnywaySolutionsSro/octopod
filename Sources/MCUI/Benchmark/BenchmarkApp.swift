import AppKit
import MCProtocol

/// What a benchmark run asks of the app. It only reads and looks: it opens a session's
/// conversation, hides and shows panels, and moves its own window. It never sends a
/// message, approves, answers, starts or ends a session, or saves a setting.
@MainActor
protocol BenchmarkApp: AnyObject {
    /// nil once the window shows a connected, unlocked Studio with its sessions; otherwise
    /// what the run still waits for.
    var waitingFor: String? { get }
    /// The live conversations (not terminal sessions) worth looking at for the longest.
    var sessionCandidates: [String] { get }
    /// Opens the session's conversation on the Sessions page.
    func open(session id: String)
    /// The rows held for the session's conversation, once it has loaded; nil before.
    func loadedRows(of id: String) -> Int?
    func toggleSessionList()
    /// Pins or unpins the sidebar without saving the choice.
    func toggleSidebarPin()
    /// Shows or hides the open session's inspector (⌃⌘I) without saving the choice.
    func toggleInspector()
    /// Slides the Supervisor panel in or out without saving the choice.
    func toggleSupervisorPanel()
    /// The projects, for the project page's tabs.
    var projectPaths: [String] { get }
    /// Opens the project's page.
    func openProject(_ path: String)
    /// Shows the project page's tab number `index` (wrapping round).
    func showProjectTab(_ index: Int)
    /// Turns the diagnostics' probe on for the run (or back to the setting), with a call
    /// each second before the probe starts the next.
    func runDiagnostics(_ on: Bool, onSecond: (@MainActor (RenderProbe) -> Void)?)
    var link: String { get }
    var versionLabel: String { get }
    func mainWindow() -> NSWindow?
    /// Opens the main window and brings the app forward (a launch that did not open it).
    func showWindow()
    var screens: [BenchmarkScreen] { get }
    /// The pointer, in screen coordinates.
    var pointer: NSPoint { get }
    func quit()
}

/// The running app as a benchmark sees it.
@MainActor
final class ShellBenchmarkApp: BenchmarkApp {
    private let shell: AppShell
    private let windows: () -> [NSWindow]
    private let quitApp: () -> Void
    private let screenList: () -> [NSScreen]
    private let pointerLocation: () -> NSPoint

    init(launch: BenchmarkLaunch, shell: AppShell) {
        self.shell = shell
        windows = launch.windows
        screenList = launch.screens
        pointerLocation = launch.pointer
        quitApp = launch.quit
    }

    var screens: [BenchmarkScreen] { screenList().map(BenchmarkScreen.init) }

    private var model: AppModel { shell.model }

    var waitingFor: String? {
        if shell.role == nil { return "a role" }
        if shell.lock.isLocked { return "the app to be unlocked" }
        if model.connection != .connected { return "the connection" }
        if model.sessions.isEmpty { return "sessions" }
        return nil
    }

    /// The three newest conversations, then the three dearest (`costUSD`), each once.
    var sessionCandidates: [String] {
        let conversations = model.sessions.filter { $0.drive != .terminal }
        // Cycle through more sessions than the cache can retain, even when the
        // newest three are also the most expensive three.
        if shell.benchmarkFixture != nil { return conversations.map(\.id).sorted() }
        let newest = conversations.sorted { $0.lastActivity > $1.lastActivity }.prefix(3)
        let dearest = conversations.sorted { ($0.costUSD ?? 0) > ($1.costUSD ?? 0) }.prefix(3)
        var seen = Set<String>()
        return (newest + dearest).map(\.id).filter { seen.insert($0).inserted }
    }

    func startPagedReplay() async {
        guard let fixture = shell.benchmarkFixture else { return }
        await fixture.prepareReplay()
        model.apply(hostFeatures: [.timelinePages])
    }

    /// Only the isolated fixture can contribute synthetic row IDs to a report.
    func conversationFrame(at timestamp: Double, phase: BenchmarkPhase) -> BenchmarkResult.ConversationFrame? {
        guard shell.benchmarkFixture != nil, let store = model.selectedTimeline else { return nil }
        let probe = shell.diagnostics.probe
        let snapshot = probe?.conversation?.snapshot()
        return .init(timestamp: timestamp, phase: phase, session: store.sessionId,
                     state: ConversationPhase.of(store).benchmarkState,
                     newest: store.visibleRows.last?.id, visible: snapshot?.visible ?? [],
                     moves: snapshot?.moves ?? 0, layouts: probe?.rootLayouts ?? 0,
                     watch: store.watchID, displayed: snapshot?.pages, anchorOffset: snapshot?.anchorOffset,
                     mountedRows: snapshot?.mountedRows, rootNeedsLayout: snapshot?.rootNeedsLayout)
    }

    func open(session id: String) {
        model.openLiveView(sessionId: id)
    }

    func loadedRows(of id: String) -> Int? {
        guard let store = model.timelines[id], store.state == .ready else { return nil }
        return store.rowCount
    }

    func toggleSessionList() {
        model.toggleSessionList()
    }

    func toggleSidebarPin() {
        shell.sidebar.setPinned(!shell.sidebar.isPinned, saving: false)
    }

    /// What ⌃⌘I does (`AppModel.toggleInspector`), less saving the column's choice.
    func toggleInspector() {
        let store = model.sessionInspector
        guard model.canToggleInspector else { return }
        if store.widthClass?.isWide == true {
            store.state.isShown.toggle()
        } else {
            store.state.isOverlaid.toggle()
        }
    }

    /// What ⌘J does away from Home, less saving it and taking the keyboard.
    func toggleSupervisorPanel() {
        model.supervisorPanel.isOpen.toggle()
        model.syncSupervisorSubscription()
    }

    var projectPaths: [String] { model.projects.map(\.path) }

    func openProject(_ path: String) {
        model.openProject(path)
    }

    func showProjectTab(_ index: Int) {
        let tabs = ProjectTab.allCases
        model.selectProjectTab(tabs[index % tabs.count])
    }

    func runDiagnostics(_ on: Bool, onSecond: (@MainActor (RenderProbe) -> Void)?) {
        let diagnostics: PerfDiagnostics = shell.diagnostics
        diagnostics.onSecond = onSecond
        // Restarted either way: a run's own probe never writes the diagnostics log, even when
        // the owner's setting had the log going before the run; off puts the setting back.
        diagnostics.set(on: false)
        if on {
            diagnostics.set(on: true, writesLog: false)
            if shell.benchmarkFixture != nil { diagnostics.probe?.conversation = BenchmarkConversation() }
        } else {
            diagnostics.set(on: shell.settings.performanceDiagnostics)
        }
    }

    var link: String { PerfDiagnostics.linkName(isRemote: shell.terminalHost != nil) }
    var versionLabel: String { shell.versionLabel }

    func mainWindow() -> NSWindow? {
        BenchmarkWindow.main(among: windows())
    }

    func showWindow() {
        shell.openWindow()
    }

    var pointer: NSPoint { pointerLocation() }

    func quit() {
        quitApp()
    }
}

/// How the app starts a benchmark: the parsed launch arguments, where the result goes, and
/// the app's windows, screens, pointer and quit (tests give their own).
@MainActor
public struct BenchmarkLaunch {
    public var options: Result<BenchmarkOptions, BenchmarkOptionsError>
    public var directory: URL
    public var windows: @MainActor () -> [NSWindow]
    public var screens: @MainActor () -> [NSScreen]
    public var pointer: @MainActor () -> NSPoint
    public var quit: @MainActor () -> Void
    var timing = BenchmarkRun.Timing()
    /// How a scroll event reaches the conversation (`ScrollDriver.wheel`, AppKit's own).
    var deliver: @MainActor (NSScrollView, NSEvent) -> Void = ScrollDriver.wheel
    /// This process's memory now (`ProcessMemory.sample`).
    var memory: () -> BenchmarkMemory = ProcessMemory.sample

    public init(
        options: Result<BenchmarkOptions, BenchmarkOptionsError>, directory: URL,
        windows: @escaping @MainActor () -> [NSWindow], screens: @escaping @MainActor () -> [NSScreen],
        pointer: @escaping @MainActor () -> NSPoint, quit: @escaping @MainActor () -> Void
    ) {
        self.options = options
        self.directory = directory
        self.windows = windows
        self.screens = screens
        self.pointer = pointer
        self.quit = quit
    }
}
