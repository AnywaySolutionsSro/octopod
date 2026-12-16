import AppKit
import Foundation
import MCClient
import MCHost
import MCProtocol
import Testing
@testable import MCUI

/// PERF2: the Studio loop's launch options, fixture, isolation, memory and leak results.
@MainActor
struct BenchmarkTransitionOptionsTests {
    static let app = BenchmarkOptionsTests.app

    @Test func theTransitionsScenarioAndItsOptions() throws {
        let plain = try #require(try BenchmarkOptions.parse([Self.app, "--octopod-benchmark", "transitions"])?.get())
        #expect(plain.scenario == .transitions && !plain.fixture)
        #expect(plain.repeats == 6 && plain.leakCycles == 50 && plain.outputDirectory == nil)
        let full = try #require(try BenchmarkOptions.parse([
            Self.app, "--octopod-benchmark", "transitions", "--benchmark-fixture", "--benchmark-repeats", "100",
            "--benchmark-leak-cycles", "0", "--benchmark-out", "/tmp/octopod/loop", "--benchmark-tag", "t",
        ])?.get())
        #expect(full.fixture && full.repeats == 100 && full.leakCycles == 0 && full.tag == "t")
        #expect(full.outputDirectory == URL(fileURLWithPath: "/tmp/octopod/loop", isDirectory: true))
    }

    @Test(arguments: [
        (["--benchmark-repeats", "0"], BenchmarkOptionsError.invalid("--benchmark-repeats")),
        (["--benchmark-repeats", "101"], .invalid("--benchmark-repeats")),
        (["--benchmark-leak-cycles", "501"], .invalid("--benchmark-leak-cycles")),
        (["--benchmark-leak-cycles", "-1"], .invalid("--benchmark-leak-cycles")),
        (["--benchmark-out", "relative/folder"], .invalid("--benchmark-out")),
        (["--benchmark-out", "/a/../b"], .invalid("--benchmark-out")),
        (["--benchmark-out"], .invalid("--benchmark-out")),
    ])
    func badValuesAreNamed(arguments: [String], error: BenchmarkOptionsError) {
        #expect(BenchmarkOptions.parse([Self.app, "--octopod-benchmark", "transitions"] + arguments) == .failure(error))
    }

    @Test func foldersArePlainAndAbsolute() {
        #expect(BenchmarkOptions.plainFolder("/Users/x/.build/studio-loop")?.path == "/Users/x/.build/studio-loop")
        for bad in ["", "x", "/a/./b", "/a/..", "/a\nb", "/a\0b", "/" + String(repeating: "a", count: 1_024)] {
            #expect(BenchmarkOptions.plainFolder(bad) == nil, "\(bad)")
        }
    }

    @Test func aFixtureRunIsKnownBeforeTheAppStarts() {
        #expect(BenchmarkOptions.wantsFixture([Self.app, "--octopod-benchmark", "transitions", "--benchmark-fixture"]))
        #expect(!BenchmarkOptions.wantsFixture([Self.app, "--octopod-benchmark", "transitions"]))
        #expect(!BenchmarkOptions.wantsFixture([Self.app, "--benchmark-fixture"]), "only with a benchmark")
        #expect(!BenchmarkOptions.wantsFixture(["--benchmark-fixture", "--octopod-benchmark"]), "arguments[0] is the program")
    }
}

@MainActor
struct BenchmarkFixtureTests {
    @Test func theFixtureIsFixed() throws {
        let sessions = BenchmarkFixture.sessions
        #expect(sessions.count == BenchmarkFixture.lengths.count)
        #expect(sessions.allSatisfy { $0.drive == .structured && $0.status == .idle })
        #expect(Set(sessions.map(\.projectPath)) == Set(BenchmarkFixture.projectPaths))
        #expect(BenchmarkFixture.projects.map(\.name) == ["octopod", "website", "tools"])
        let longest = try #require(BenchmarkFixture.timeline(of: "bench-0"))
        #expect(longest.count == 600 && Set(longest.map(\.id)).count == 600)
        #expect(longest == BenchmarkFixture.timeline(of: "bench-0"), "the same on every run")
        var kinds = Set<String>()
        for item in longest {
            switch item.kind {
            case .userMessage: kinds.insert("user")
            case .assistantText(let text): kinds.insert(text.contains("```") ? "markdown" : "text")
            case .toolCall(let call): kinds.insert(call.name)
            case .plan: kinds.insert("plan")
            case .notice: kinds.insert("notice")
            case .unknown: kinds.insert("unknown")
            }
        }
        #expect(kinds == ["user", "text", "markdown", "Read", "Bash", "Edit", "plan", "notice"])
        for unknown in ["bench-99", "bench-x", "other-0"] {
            #expect(BenchmarkFixture.timeline(of: unknown) == nil)
        }
        #expect(BenchmarkFixture.supervisorThread.count == 12)
        #expect(BenchmarkFixture.projectState("/p").thread.count == 8)
        #expect(BenchmarkFixture.uuid(3, salt: 4) == BenchmarkFixture.uuid(3, salt: 4))
        #expect(BenchmarkFixture.uuid(3, salt: 4) != BenchmarkFixture.uuid(4, salt: 4))
    }

    /// The stand-in host answers as a host would: all of a conversation, or what follows the
    /// item the client already holds; a project page; the Supervisor thread; nothing else.
    @Test func theHostAnswersWhatTheViewsAskFor() async throws {
        let items = try #require(BenchmarkFixture.timeline(of: "bench-7"))
        #expect(BenchmarkFixtureHost.answer(to: .watchTimeline(sessionId: "bench-7", after: nil))
            == .timeline(sessionId: "bench-7", items: items, reset: true))
        #expect(BenchmarkFixtureHost.answer(to: .watchTimeline(sessionId: "bench-7", after: items.last?.id))
            == .timeline(sessionId: "bench-7", items: [], reset: false))
        #expect(BenchmarkFixtureHost.answer(to: .watchTimeline(sessionId: "bench-7", after: items[20].id))
            == .timeline(sessionId: "bench-7", items: Array(items[21...]), reset: false))
        #expect(BenchmarkFixtureHost.answer(to: .watchTimeline(sessionId: "bench-7", after: "gone"))
            == .timeline(sessionId: "bench-7", items: items, reset: true))
        #expect(BenchmarkFixtureHost.answer(to: .watchTimeline(sessionId: "nobody", after: nil)) == nil)
        #expect(BenchmarkFixtureHost.answer(to: .openProject(projectPath: "/p")) == .projectState(BenchmarkFixture.projectState("/p")))
        #expect(BenchmarkFixtureHost.answer(to: .openSupervisor) == .supervisorThread(BenchmarkFixture.supervisorThread))
        #expect(BenchmarkFixtureHost.answer(to: .listProjects) == nil)
        var delivered: [ServerMessage] = []
        let host = BenchmarkFixtureHost { delivered.append($0) }
        #expect(host.opening.count == 2)
        host.receive(.listProjects)
        host.receive(.openSupervisor)
        #expect(delivered.isEmpty, "answers come on a later turn, as over a link")
        #expect(await eventually { delivered.count == 1 })
        #expect(host.received == 2)
    }
}

@MainActor
@Suite(.serialized)
struct BenchmarkIsolationTests {
    @Test func theFixtureRunHasSettingsOfItsOwnAndNoSystemParts() throws {
        let suite = "octopod-benchmark-test-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let first = BenchmarkIsolation.freshDefaults(suite: suite)
        first.set(true, forKey: "left")
        #expect(BenchmarkIsolation.freshDefaults(suite: suite).object(forKey: "left") == nil, "emptied at launch")
        #expect(BenchmarkIsolation.defaultsSuite != "app.missioncontrol.MissionControl")
        let root = URL(fileURLWithPath: "/nonexistent/bench")
        let options = BenchmarkIsolation.launchOptions(root: root)
        #expect(!options.hostOnly && options.paths.root == root)
        #expect(BenchmarkIsolation.temporaryRoot(processId: 42).lastPathComponent == "octopod-benchmark-42")
        let rig = try ShellRig()
        var environment = rig.environment()
        environment.offlineCache = OfflineCache(directory: rig.root.base)
        environment.userLogs = rig.root.base
        environment.relaunchAgent = RelaunchAgent(directory: rig.root.base, bundleIdentifier: "a.b")
        let isolated = environment.isolatedForBenchmark(defaults: first)
        #expect(isolated.notificationCenter == nil && isolated.loginService == nil && isolated.relaunchAgent == nil)
        #expect(isolated.offlineCache == nil && isolated.access == nil && isolated.userLogs == nil && isolated.revealer == nil)
        #expect(isolated.makeUpdater { nil } == nil && isolated.sshControlDirectory() == nil && isolated.reconnectTriggers() == nil)
        isolated.sweepOrphanedForwards()
        #expect(isolated.installUndoKey(AppModel()) == nil)
        isolated.store.save(role: .both, clientConfig: nil)
        #expect(RoleStore(defaults: first).role == .both, "the role goes to the run's own settings")
    }

    @Test func memoryIsRead() {
        let memory = ProcessMemory.sample()
        #expect(memory.residentMB > 0 && memory.peakResidentMB >= memory.residentMB && memory.footprintMB > 0)
        #expect(ProcessMemory.megabytes(3 * 1_048_576) == 3)
        #expect(ProcessMemory.reading(KERN_SUCCESS, 2 * 1_048_576) == 2 && ProcessMemory.reading(KERN_FAILURE, 1 << 30) == 0)
    }

    @Test func aLeakSaysHowMuchItGrew() throws {
        let leak = BenchmarkLeak(
            phase: .leakSwitch, cycles: 50, before: BenchmarkMemory(residentMB: 100, peakResidentMB: 110, footprintMB: 60),
            after: BenchmarkMemory(residentMB: 101, peakResidentMB: 112, footprintMB: 62.5))
        #expect(leak.growthMB == 2.5)
        let data = try JSONEncoder().encode(leak)
        #expect(String(decoding: data, as: UTF8.self).contains("\"growthMB\":2.5"))
        #expect(try JSONDecoder().decode(BenchmarkLeak.self, from: data) == leak)
    }
}

@MainActor
struct BenchmarkTailTests {
    /// After a phase's transitions, its quiet tail is kept apart: its time, CPU and awake time
    /// are `idleAfter`, its frames count nowhere, and the transitions share the phase's CPU.
    @Test func theQuietAfterTransitionsIsKeptApart() throws {
        let clock = BenchmarkRecorderTests.Clock()
        var footprint = 50.0
        let recorder = BenchmarkRecorder(now: { clock.wall }, cpu: { clock.cpu }) {
            BenchmarkMemory(residentMB: footprint + 50, peakResidentMB: footprint + 60, footprintMB: footprint)
        }
        let budget = 1.0 / 100
        recorder.beginTail(transitions: 3)
        #expect(recorder.inTail, "setup has no tail, but the mark is harmless")
        recorder.enter(.sidebar)
        #expect(!recorder.inTail)
        recorder.noteFrame(at: 1, budget: budget)
        recorder.noteFrame(at: 1 + budget, budget: budget)
        recorder.noteBusy(0.4)
        clock.wall += 2
        clock.cpu += 0.6
        recorder.beginTail(transitions: 3)
        recorder.noteBusy(0.01)
        recorder.noteFrame(at: 2, budget: budget)
        recorder.noteFrame(at: 2 + 5 * budget, budget: budget)
        clock.wall += 1
        clock.cpu += 0.02
        footprint = 52
        recorder.enter(.inspector)
        clock.wall += 1
        #expect(recorder.memoryNow().footprintMB == 52)
        let phases = recorder.summaries()
        let sidebar = try #require(phases.first)
        #expect(sidebar.seconds == 2 && sidebar.cpuPercent == 30 && sidebar.mainBusyMsPerSecond == 200)
        #expect(sidebar.frames.frames == 1 && sidebar.frames.overBudget == 0, "the tail's frames count nowhere")
        #expect(sidebar.transitions == 3 && sidebar.cpuMsPerTransition == 200)
        #expect(sidebar.idleAfter == BenchmarkIdle(seconds: 1, cpuPercent: 2, mainBusyMsPerSecond: 10))
        #expect(sidebar.memory?.footprintMB == 52)
        #expect(phases[1].idleAfter == nil && phases[1].transitions == nil && phases[1].cpuMsPerTransition == nil)
    }

    @Test func noTransitionsNoShare() throws {
        let clock = BenchmarkRecorderTests.Clock()
        let recorder = BenchmarkRecorder(now: { clock.wall }, cpu: { clock.cpu })
        recorder.enter(.leakPanels)
        recorder.beginTail(transitions: 0)
        clock.wall += 1
        let phase = try #require(recorder.summaries().first)
        #expect(phase.transitions == nil && phase.idleAfter?.seconds == 1)
    }
}

/// PERF2: a `transitions` run against the pretend app.
@MainActor
@Suite(.testWindows, .serialized)
struct BenchmarkTransitionsRunTests {
    typealias FakeApp = BenchmarkRunTests.FakeApp

    static func options(repeats: Int = 3, leak: Int = 4) -> BenchmarkOptions {
        var options = BenchmarkOptions(scenario: .transitions, seconds: 5)
        options.repeats = repeats
        options.leakCycles = leak
        options.fixture = true
        return options
    }

    /// Every transition runs an even number of times, the switches end on the scrolled
    /// conversation, the project page goes through its tabs and back to the conversation,
    /// the window resizes live and comes back, and the leak check reads the memory around
    /// each of its phases. Every transition phase has a quiet tail.
    @Test(.timeLimit(.minutes(15))) func everyTransitionIsMeasured() async throws {
        let folder = BenchmarkRunTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (window, _) = BenchmarkWindowTests.window()
        let app = FakeApp()
        app.hiddenWindow = window
        app.screens = [BenchmarkWindowTests.laptop]
        var footprint = 60.0
        let result = await BenchmarkRunTests.run(app, options: .success(Self.options()), folder: folder) {
            footprint += 0.5
            return BenchmarkMemory(residentMB: footprint + 80, peakResidentMB: footprint + 90, footprintMB: footprint)
        }
        #expect(result.error == nil)
        #expect(result.fixture && result.scenario == "transitions")
        #expect(app.windowRequests == 1, "asked once for the window, which then showed")
        #expect(result.phases.map(\.phase) == [
            .idle, .scroll, .sidebar, .sessionList, .inspector, .supervisor, .sessionSwitch, .projectTabs, .liveResize,
            .leakSwitch, .leakPanels,
        ])
        // Two repeats each, then the leak check's: 4 cycles of each of the three panels' pairs.
        #expect(app.pinToggles == 2)
        #expect(app.listToggles == 2 + 2 * 2 && app.inspectorToggles == 2 + 2 * 1 && app.supervisorToggles == 2 + 2 * 1)
        #expect(app.projectsOpened == ["/p/one"] && app.tabs == [1, 2, 0])
        // Two switches back home, the way back from the project page, and four leak switches.
        #expect(result.scroll.sessionId == "b")
        #expect(Array(app.opened.suffix(7)) == ["a", "b", "b", "a", "c", "a", "b"])
        let transitions = result.phases.filter { $0.phase != .idle && $0.phase != .scroll }
        #expect(transitions.allSatisfy { $0.idleAfter != nil && $0.memory != nil })
        #expect(transitions.first { $0.phase == .projectTabs }?.transitions == 4)
        #expect(transitions.first { $0.phase == .leakPanels }?.transitions == 8)
        #expect(result.leaks.map(\.phase) == [.leakSwitch, .leakPanels])
        #expect(result.leaks.map(\.cycles) == [4, 8])
        #expect(result.leaks.allSatisfy { $0.growthMB > 0 })
        #expect(window.contentRect(forFrameRect: window.frame).size == CGSize(width: 900, height: 600), "the window is put back")
    }

    /// A run with no leak cycles and no projects: no leak phases and no project page.
    @Test(.timeLimit(.minutes(15))) func theLeakCheckAndProjectsAreOptional() async throws {
        let folder = BenchmarkRunTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (window, _) = BenchmarkWindowTests.window()
        let app = FakeApp()
        app.window = window
        app.screens = [BenchmarkWindowTests.laptop]
        app.projectPaths = []
        let result = await BenchmarkRunTests.run(app, options: .success(Self.options(repeats: 1, leak: 0)), folder: folder)
        #expect(result.error == nil && result.leaks.isEmpty && app.windowRequests == 0)
        #expect(!result.phases.contains { $0.phase == .projectTabs || $0.phase == .leakSwitch })
        #expect(app.pinToggles == 2, "one repeat is two toggles, so the sidebar ends as it began")
    }

    @Test func repeatsAreEvenAndSwitchesEndAtHome() {
        #expect(BenchmarkRun.evenRepeats(1) == 2 && BenchmarkRun.evenRepeats(5) == 4 && BenchmarkRun.evenRepeats(6) == 6)
        #expect(BenchmarkRun.switches(count: 4, others: ["a", "b"], home: "h") == ["a", "b", "a", "h"])
        #expect(BenchmarkRun.switches(count: 2, others: [], home: "h") == ["h", "h"])
    }

    /// A launch whose window never shows stops with "no window", after asking for it.
    @Test(.timeLimit(.minutes(15))) func aWindowThatNeverShowsStopsTheRun() async throws {
        let folder = BenchmarkRunTests.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = FakeApp()
        let result = await BenchmarkRunTests.run(app, options: .success(Self.options()), folder: folder)
        #expect(result.error == "no window" && app.windowRequests > 1 && app.quits == 1)
    }

    /// The live resize animates the window's frame, never below its minimum.
    @Test(.timeLimit(.minutes(15))) func theLiveResizeAnimatesTheFrame() async throws {
        let (window, _) = BenchmarkWindowTests.window()
        window.contentMinSize = CGSize(width: 800, height: 400)
        let bench = BenchmarkWindow(window: window)
        let start = window.frame.width
        var notes: [Notification.Name] = []
        let names = [NSWindow.willStartLiveResizeNotification, NSWindow.didEndLiveResizeNotification]
        let observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { notes.append($0.name) }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        bench.animateResize(widthBy: -300, duration: 0.05)
        #expect(await eventually { window.frame.width == window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 800, height: 400)).width })
        // AppKit runs it as a live resize: the window's notifications, as for a drag of its edge.
        #expect(await eventually { notes == names }, "\(notes)")
        bench.animateResize(widthBy: 300, duration: 0.05)
        #expect(await eventually { window.frame.width > start })
    }
}
