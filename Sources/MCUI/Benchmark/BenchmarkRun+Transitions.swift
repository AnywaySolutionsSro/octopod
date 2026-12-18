import AppKit
import Foundation

/// The `transitions` scenario (PERF2): after the scroll, each transition runs `repeats` times
/// (an even number, so every panel ends as it began), then the window resizes live, then the
/// leak check switches sessions and toggles panels `leakCycles` times each. Every phase ends
/// with a quiet tail (`BenchmarkPhaseSummary.idleAfter`). Between phases, what only gets the
/// app back to the conversation is not measured (`BenchmarkPhase.setup`).
extension BenchmarkRun {
    func transitions(_ options: BenchmarkOptions, window: BenchmarkWindow) async throws(BenchmarkStop) {
        let repeats = Self.evenRepeats(options.repeats)
        let home = result.scroll.sessionId
        try await transition(.sidebar, count: repeats, app.toggleSidebarPin)
        try await transition(.sessionList, count: repeats, app.toggleSessionList)
        try await transition(.inspector, count: repeats, app.toggleInspector)
        try await transition(.supervisor, count: repeats, app.toggleSupervisorPanel)
        if options.fixture {
            enter(.setup)
            await (app as? ShellBenchmarkApp)?.startPagedReplay()
        }
        let others = app.sessionCandidates.filter { $0 != home }
        let switches = Self.switches(count: repeats, others: others, home: home)
        try await steps(.sessionSwitch, switches.map { id in { self.app.open(session: id) } })
        try await projectTabs(repeats: repeats, home: home)
        try await steps(.liveResize, (0..<repeats).map { index in
            let delta = index.isMultiple(of: 2) ? -timing.liveResizeWidth : timing.liveResizeWidth
            return { window.animateResize(widthBy: delta, duration: self.timing.liveResize) }
        }, gap: timing.liveResize + timing.liveResizeGap)
        guard options.leakCycles > 0 else { return }
        try await leak(.leakSwitch, Self.switches(count: options.leakCycles, others: others, home: home).map { id in
            { self.app.open(session: id) }
        })
        let panels: [() -> Void] = [app.toggleSessionList, app.toggleInspector, app.toggleSupervisorPanel]
        try await leak(.leakPanels, (0..<options.leakCycles * 2).map { panels[$0 / 2 % panels.count] })
    }

    func recordConversationFrame(at timestamp: Double) {
        guard result.fixture, recorder.phase == .sessionSwitch || recorder.phase == .liveResize,
              let frame = (app as? ShellBenchmarkApp)?.conversationFrame(at: timestamp, phase: recorder.phase)
        else { return }
        if result.conversationFrames == nil { result.conversationFrames = [] }
        result.conversationFrames?.append(frame)
        observeEndOfTurn()
    }

    /// Display links can fire before AppKit lays out this turn's changes. Sample
    /// again at the end of the turn, after layout observers have had their chance.
    /// Never ask for a layout or assume that this is a compositor acknowledgement.
    /// Multiple callbacks in one turn share a single observation at its end.
    private func observeEndOfTurn() {
        guard turnObserver == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.recordEndOfTurn() }
        }
        turnObserver = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func recordEndOfTurn() {
        turnObserver = nil
        guard let tick = result.conversationFrames?.indices.last,
              let phase = result.conversationFrames?[tick].phase, recorder.phase == phase,
              let frame = (app as? ShellBenchmarkApp)?.conversationFrame(at: MonotonicClock.seconds(), phase: phase)
        else { return }
        if result.conversationEndOfTurn == nil { result.conversationEndOfTurn = [] }
        result.conversationEndOfTurn?.append(.init(tick: tick, frame: frame))
    }

    /// At least two, and even.
    static func evenRepeats(_ count: Int) -> Int {
        max(2, count / 2 * 2)
    }

    /// `count` switches through `others` in turn, the last one back to `home`.
    static func switches(count: Int, others: [String], home: String) -> [String] {
        guard !others.isEmpty else { return Array(repeating: home, count: count) }
        return (0..<count).map { $0 == count - 1 ? home : others[$0 % others.count] }
    }

    /// The same action `count` times, `toggleGap` apart.
    private func transition(_ phase: BenchmarkPhase, count: Int, _ action: @escaping () -> Void) async throws(BenchmarkStop) {
        try await steps(phase, Array(repeating: action, count: count))
    }

    /// A measured phase: each step, then `gap`; then the quiet tail.
    private func steps(_ phase: BenchmarkPhase, _ actions: [() -> Void], gap: Double? = nil) async throws(BenchmarkStop) {
        try checkUnlocked()
        enter(phase)
        for action in actions {
            action()
            await sleep(gap ?? timing.toggleGap)
        }
        recorder.beginTail(transitions: actions.count)
        let trace = result.fixture && (phase == .sessionSwitch || phase == .liveResize)
        await sleep(trace ? max(2, timing.idleTail) : timing.idleTail)
    }

    /// The first project's page, its tabs in turn, back to Overview; then (not measured) the
    /// conversation again.
    private func projectTabs(repeats: Int, home: String) async throws(BenchmarkStop) {
        guard let project = app.projectPaths.first else { return }
        var actions: [() -> Void] = [{ self.app.openProject(project) }]
        actions += (1...repeats).map { index in { self.app.showProjectTab(index) } }
        actions.append { self.app.showProjectTab(0) }
        try await steps(.projectTabs, actions)
        enter(.setup)
        app.open(session: home)
        _ = try await waitForRows(of: home)
        await sleep(timing.settle)
    }

    /// The leak check: the memory after settling, the actions at `leakGap`, and the memory
    /// after settling again.
    private func leak(_ phase: BenchmarkPhase, _ actions: [() -> Void]) async throws(BenchmarkStop) {
        try checkUnlocked()
        enter(.setup)
        await sleep(timing.leakSettle)
        let before = recorder.memoryNow()
        try await steps(phase, actions, gap: timing.leakGap)
        await sleep(timing.leakSettle)
        result.leaks.append(BenchmarkLeak(phase: phase, cycles: actions.count, before: before, after: recorder.memoryNow()))
    }
}
