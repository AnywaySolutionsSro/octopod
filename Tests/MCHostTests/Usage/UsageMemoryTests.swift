import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// USG1 fix round 2: each agent's last windows are kept in `usage.json` and come back after a
/// restart with their true time, until the agent's sign-in changes.
@Suite(.timeLimit(.minutes(1))) struct UsageMemoryTests {
    static func window(
        _ percent: Double, minutes: Int = 10_080, model: String? = nil, resets: Date?, at now: Date, early: Date? = nil
    ) throws -> UsageWindow {
        try #require(UsageWindow(
            usedPercent: percent, resetsAt: resets, windowMinutes: minutes, observedAt: now, model: model, resetEarlyAt: early))
    }

    static func folder() throws -> URL {
        let url = URL(fileURLWithPath: realTemporaryDirectory()).appendingPathComponent("mc-usage-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: The file

    @Test func aMemoryIsWrittenPrivatelyAndReadBack() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("usage.json")
        #expect(try UsageMemory.load(from: url) == nil)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let memory = UsageMemory(agents: [
            UsageMemory.Entry(
                agent: .claude,
                windows: [UsageMemory.Window(window: try Self.window(40, resets: now, at: now, early: now), probed: true)],
                rejected: true, usingOverage: true, observedAt: now),
        ])
        try memory.save(to: url)
        #expect(try UsageMemory.load(from: url) == memory)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aCorruptTooLargeOrNewerFileIsRefused() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("usage.json")
        try Data("{not json".utf8).write(to: url)
        #expect(throws: (any Error).self) { try UsageMemory.load(from: url) }
        try Data(repeating: 0x20, count: UsageMemory.maxBytes + 1).write(to: url)
        #expect(throws: UsageMemoryError.tooLarge) { try UsageMemory.load(from: url) }
        try Data(#"{"version":99,"agents":[]}"#.utf8).write(to: url)
        #expect(throws: UsageMemoryError.otherVersion(99)) { try UsageMemory.load(from: url) }
    }

    // MARK: The engine

    @Test func aReadingIsKeptAndComesBackAfterARestartWithItsTrueTime() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let t0 = h.clock.now
        let reset = t0.addingTimeInterval(4 * 86_400)
        let claude = AgentLimits(
            windows: [try Self.window(66, resets: reset, at: t0), try Self.window(31, model: "Fable", resets: reset, at: t0)],
            rejected: false, usingOverage: true, observedAt: t0)
        await h.engine.limitsProbed(claude, agent: .claude)
        // Codex drops sharply before its reset: an early reset, kept too.
        await h.engine.limitsArrived(
            AgentLimits(windows: [try Self.window(60, resets: reset, at: t0)], rejected: false, observedAt: t0), agent: .codex)
        let t1 = t0.addingTimeInterval(1)
        await h.engine.limitsArrived(
            AgentLimits(windows: [try Self.window(10, resets: reset, at: t1)], rejected: true, observedAt: t1), agent: .codex)
        let saved = try #require(try UsageMemory.load(from: h.paths.usageMemory))
        #expect(saved.agents.map(\.agent) == [.claude, .codex])
        #expect(saved.agents[0].windows.map(\.probed) == [true, true])
        #expect(saved.agents[1].windows.first?.window.resetEarlyAt == t1)

        // A new engine on the same folder, hours later.
        let later = try await EngineHarness(restoring: [], cause: .clean) { next in
            try FileManager.default.copyItem(at: h.paths.usageMemory, to: next.paths.usageMemory)
            next.clock.advance(by: 3 * 3_600)
        }
        defer { later.cleanup() }
        let report = await later.engine.agentUsageReport()
        #expect(report.map(\.agent) == [.claude, .codex])
        #expect(report[0].observedAt == t0 && report[0].usingExtraUsage)
        #expect(report[0].windows.map(\.usedPercent) == [66, 31])
        #expect(report[0].windows.allSatisfy { $0.observedAt == t0 && $0.isStale(now: later.clock.now) })
        #expect(report[1].limitReached && report[1].windows.first?.resetEarlyAt == t1)
        let usage = try #require(await later.engine.subscriptionUsage)
        #expect(usage.sevenDayPercent == 66 && usage.observedAt == t0)
        // A client that connects now hears it at once.
        let reader = StreamRecorder(await later.engine.subscribe(from: nil, features: [.agentUsage]))
        #expect(await eventually { AgentUsageEngineTests.reports(reader).first?.count == 2 })
        #expect(await reader.waitFor { $0.contains { if case .usage(let u) = $0 { u.sevenDayPercent == 66 } else { false } } })
        reader.cancel()
        // The probe source is remembered: the same source dropping far is an early reset.
        let t2 = later.clock.now
        await later.engine.limitsProbed(
            AgentLimits(windows: [try Self.window(20, resets: reset, at: t2)], rejected: false, observedAt: t2), agent: .claude)
        #expect(await later.engine.agentUsageReport()[0].windows.first?.resetEarlyAt == t2)
    }

    @Test func forgettingAnAgentRemovesItsKeptReading() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let now = h.clock.now
        let limits = AgentLimits(windows: [try Self.window(40, resets: nil, at: now)], rejected: false, observedAt: now)
        await h.engine.limitsArrived(limits, agent: .claude)
        await h.engine.limitsArrived(limits, agent: .codex)
        await h.engine.forgetUsage(of: .claude)
        #expect(try UsageMemory.load(from: h.paths.usageMemory)?.agents.map(\.agent) == [.codex])
        await h.engine.forgetUsage(of: .codex)
        #expect(try UsageMemory.load(from: h.paths.usageMemory)?.agents.isEmpty == true)
        let later = try await EngineHarness(restoring: [], cause: .clean) { next in
            try FileManager.default.copyItem(at: h.paths.usageMemory, to: next.paths.usageMemory)
        }
        defer { later.cleanup() }
        #expect(await later.engine.agentUsageReport().isEmpty)
        #expect(await later.engine.subscriptionUsage == nil)
    }

    @Test func manyWindowsAreKeptBoundedAndUnknownAgentsAreSkipped() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let now = h.clock.now
        let windows = try (0..<(UsageMemory.maxWindows + 3)).map {
            try Self.window(Double($0), model: "M\($0)", resets: nil, at: now)
        }
        await h.engine.limitsArrived(AgentLimits(windows: windows, rejected: false, observedAt: now), agent: .codex)
        let saved = try #require(try UsageMemory.load(from: h.paths.usageMemory))
        #expect(saved.agents.first?.windows.count == UsageMemory.maxWindows)
        // A newer build's agent, and Claude with no every-model window, read back as they can.
        let json = #"{"version":1,"agents":[{"agent":"gemini","windows":[],"rejected":false,"usingOverage":false,"#
            + #""observedAt":0},{"agent":"claude","windows":[],"rejected":true,"usingOverage":false,"observedAt":0}]}"#
        let later = try await EngineHarness(restoring: [], cause: .clean) { next in
            try Data(json.utf8).write(to: next.paths.usageMemory)
        }
        defer { later.cleanup() }
        #expect(await later.engine.agentUsageReport().map(\.agent) == [.claude])
        #expect(await later.engine.subscriptionUsage == nil)
    }

    @Test func anUnreadableFileOrAFailedWriteIsLoggedAndNothingElseChanges() async throws {
        let logs = LogRecorder()
        let h = try EngineHarness(log: logs.record)
        defer { h.cleanup() }
        try Data("{not json".utf8).write(to: h.paths.usageMemory)
        try await h.engine.start()
        #expect(await h.engine.agentUsageReport().isEmpty)
        #expect(logs.all.contains { $0.contains("kept usage could not be read") })
        // A folder where the file goes: the reading is still held, the write is logged.
        try FileManager.default.removeItem(at: h.paths.usageMemory)
        try FileManager.default.createDirectory(at: h.paths.usageMemory, withIntermediateDirectories: false)
        let now = h.clock.now
        await h.engine.limitsArrived(
            AgentLimits(windows: [try Self.window(40, resets: nil, at: now)], rejected: false, observedAt: now), agent: .codex)
        #expect(await h.engine.codexLimits() != nil)
        #expect(logs.all.contains { $0.contains("keeping the usage failed") })
    }
}
