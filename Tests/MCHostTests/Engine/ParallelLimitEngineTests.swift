import Foundation
import MCProtocol
import Testing
@testable import MCHost

private extension ServerMessage {
    var lifecycleState: SessionLifecycleState? {
        if case .sessionLifecycle(let state) = self { return state }
        return nil
    }
}

/// PAR1 on the host: a session's parallel limit is checked, kept beside the session, passed
/// to every launch of its agent and reported in its lifecycle state.
@Suite struct ParallelLimitEngineTests {
    @Test func aStartWithALimitKeepsItAndLaunchesWithIt() async throws {
        try await withHarness { h in
            #expect(await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil, parallelLimit: 4)).isStarted)
            let id = try #require(try h.store.sessions().first?.id)
            #expect(try h.store.parallelLimit(sessionId: id) == 4)
            #expect(h.recorder.specs.map(\.parallelLimit) == [4])
        }
    }

    @Test func aStartWithoutOneHasNone() async throws {
        try await withHarness { h in
            #expect(await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil)).isStarted)
            let id = try #require(try h.store.sessions().first?.id)
            #expect(try h.store.parallelLimit(sessionId: id) == nil)
            #expect(h.recorder.specs.map(\.parallelLimit) == [nil])
        }
    }

    @Test func aLimitOutOfRangeStartsNothing() async throws {
        try await withHarness { h in
            for limit in [0, -1, ParallelLimit.range.upperBound + 1] {
                #expect(await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil, parallelLimit: limit))
                    == [.error(HostEngine.parallelLimitReason)])
            }
            let none = try h.store.sessions().isEmpty
            #expect(none)
            #expect(h.recorder.specs.isEmpty)
            #expect(HostErrorCode(hostText: HostEngine.parallelLimitReason) == .invalid)
        }
    }

    @Test func endingTheSessionForgetsItsLimit() async throws {
        try await withHarness { h in
            _ = await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil, parallelLimit: 2))
            let id = try #require(try h.store.sessions().first?.id)
            _ = await h.engine.handle(.retire(sessionId: id))
            #expect(try h.store.rawDatabase.query("SELECT COUNT(*) FROM session_parallel_limits") { $0.int(0) } == [0])
        }
    }

    @Test func theStoreKeepsOnlyALimitInRange() throws {
        let store = try Store(path: ":memory:")
        try store.setParallelLimit(3, sessionId: "s")
        #expect(try store.parallelLimit(sessionId: "s") == 3)
        try store.setParallelLimit(5, sessionId: "s")
        #expect(try store.parallelLimit(sessionId: "s") == 5)
        try store.setParallelLimit(99, sessionId: "s")
        #expect(try store.parallelLimit(sessionId: "s") == nil)
        try store.rawDatabase.execute("INSERT INTO session_parallel_limits (session_id, parallel_limit) VALUES ('t', 40)")
        #expect(try store.parallelLimit(sessionId: "t") == nil)
        try store.setParallelLimit(nil, sessionId: "t")
        #expect(try store.rawDatabase.query("SELECT COUNT(*) FROM session_parallel_limits") { $0.int(0) } == [0])
    }

    @Test func theLifecycleStateReportsTheLimit() async throws {
        try await withLifecycle { h in
            let recorder = await h.subscribe()
            #expect(await h.engine.handle(.startSession(projectPath: h.projectPath, prompt: nil, parallelLimit: 6)).isStarted)
            #expect(await recorder.waitForMessage { $0.lifecycleState?.parallelLimit == 6 })
        }
    }

    @Test func aResumedConversationTakesItsLimit() async throws {
        try await withLifecycle { h in
            let dir = h.home + "/.claude/projects/" + ConversationIndex.claudeDirectoryName(h.projectPath)
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try Data(#"{"type":"user","message":{"content":"hello there"}}"#.utf8).write(
                to: URL(fileURLWithPath: dir + "/" + Fake.claudeId + ".jsonl"))
            _ = await h.engine.handle(.listConversations(projectPath: h.projectPath))
            let refused = await h.engine.handle(.resumeConversation(
                projectPath: h.projectPath, agent: .claude, conversationId: Fake.claudeId, parallelLimit: 0))
            #expect(refused == [.error(HostEngine.parallelLimitReason)])
            #expect(await h.engine.handle(.resumeConversation(
                projectPath: h.projectPath, agent: .claude, conversationId: Fake.claudeId, parallelLimit: 5)).isStarted)
            #expect(h.recorder.specs.map(\.parallelLimit) == [5])
            #expect(try h.store.parallelLimit(sessionId: Fake.claudeId) == 5)
        }
    }

    @Test func aForkKeepsItsParentsLimit() async throws {
        let (h, drivers) = try await composeHarness()
        defer { h.cleanup() }
        let parent = try await h.start(agent: .codex)
        try h.store.setParallelLimit(3, sessionId: parent)
        await h.engine.enableCodexFork()
        let forked = "019a2b3c-4d5e-7f60-8a9b-0c1d2e3f4a5b"
        drivers.last?.outputs[.fork] = .forked(conversationId: forked)
        let before = Set(await h.sessions().map(\.id))
        _ = await h.engine.handle(.runCommand(sessionId: parent, command: .fork(itemId: nil)))
        let child = try #require(await h.sessions().first { !before.contains($0.id) })
        #expect(try h.store.parallelLimit(sessionId: child.id) == 3)
        #expect(h.recorder.specs.last?.parallelLimit == 3)
    }
}
