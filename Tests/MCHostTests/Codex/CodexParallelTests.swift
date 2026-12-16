import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// PAR1 in a Codex session: the thread is loaded with the cap and the guidance, after the
/// user's own developer instructions, which are read first and never replaced unread.
@Suite(.timeLimit(.minutes(2))) struct CodexParallelTests {
    typealias H = CodexHarness

    /// The `config` the thread was loaded with.
    static func loadConfig(_ harness: H) -> JSONValue? {
        harness.written.first { $0["method"] == "thread/start" }?["params"]?["config"]
    }

    /// An untrusted handshake with a `config/read` before the thread, answered with `read`
    /// (or refused when nil).
    static func untrustedScript(answering read: JSONValue?) -> [AgentScript.Step] {
        let steps = AgentScript.fixture("codex/handshake").steps
        let thread = steps.firstIndex {
            if case .expect(let pattern, _) = $0 { pattern["method"] == "thread/start" } else { false }
        } ?? steps.endIndex
        let answer: JSONValue = read.map { ["id": "${id}", "result": $0] }
            ?? ["id": "${id}", "error": ["code": -32600, "message": "no"]]
        let inserted: [AgentScript.Step] = [
            .expect(["method": "config/read", "params": ["cwd": "${CWD}"]], capture: ["id": "id"]),
            .send(answer, delayMs: 0),
        ]
        return Array(steps[..<thread]) + inserted + Array(steps[thread...]) + AgentScript.fixture("codex/handshake-reads").steps
    }

    static func startedUntrusted(answering read: JSONValue?) async throws -> H {
        let harness = H.make([], then: untrustedScript(answering: read), folderTrusted: false, parallelLimit: 3)
        try await harness.session.start()
        return harness
    }

    @Test func aTrustedFolderReusesItsTrustReadForTheInstructions() async throws {
        let harness = try await H.started(parallelLimit: 4)
        #expect(harness.methods.filter { $0 == "config/read" }.count == 1)
        let config = try #require(Self.loadConfig(harness))
        #expect(config["agents.max_concurrent_threads_per_session"] == 4)
        // The fixture's user config has no developer instructions: the guidance alone.
        #expect(config["developer_instructions"] == .string(ParallelPrompt.guidance(limit: 4)))
        #expect(harness.transport.inner.unmetExpectations.isEmpty)
    }

    @Test func anUntrustedFolderReadsTheInstructionsAndKeepsThemFirst() async throws {
        let read: JSONValue = ["config": ["developer_instructions": "Answer in French."], "origins": [:], "layers": []]
        let harness = try await Self.startedUntrusted(answering: read)
        #expect(harness.methods.prefix(5) == ["initialize", "initialized", "account/read", "config/read", "thread/start"])
        let config = try #require(Self.loadConfig(harness))
        #expect(config["developer_instructions"] == .string("Answer in French.\n\n" + ParallelPrompt.guidance(limit: 3)))
        #expect(config["agents.max_concurrent_threads_per_session"] == 3)
        #expect(harness.transport.inner.unmetExpectations.isEmpty)
    }

    @Test func aRefusedReadSendsTheCapAlone() async throws {
        let harness = try await Self.startedUntrusted(answering: nil)
        let config = try #require(Self.loadConfig(harness))
        #expect(config == ["agents.max_concurrent_threads_per_session": 3])
    }

    /// The process ends while the read is open: the start fails, as for any handshake read.
    @Test func aReadTheProcessNeverAnswersFailsTheStart() async throws {
        let steps = AgentScript.fixture("codex/handshake").steps
        let thread = steps.firstIndex {
            if case .expect(let pattern, _) = $0 { pattern["method"] == "thread/start" } else { false }
        } ?? steps.endIndex
        let script = Array(steps[..<thread]) + [
            .expect(["method": "config/read"], capture: [:]), .exit(1, stderr: ""),
        ]
        let harness = H.make([], then: script, folderTrusted: false, parallelLimit: 3)
        await #expect(throws: AgentFailure.self) { try await harness.session.start() }
        #expect(!harness.methods.contains("thread/start"))
    }

    /// Codex refuses the cap: the thread is loaded once more without it, with the guidance,
    /// and the session says the cap is not enforced. It starts all the same.
    @Test func aRefusedCapIsDroppedAndTheSessionStarts() async throws {
        let harness = H.make(["codex/handshake-cap-refused", "codex/handshake-reads"], parallelLimit: 2)
        try await harness.session.start()
        let loads = harness.written.filter { $0["method"] == "thread/start" }
        #expect(loads.count == 2)
        #expect(loads[0]["params"]?["config"]?["agents.max_concurrent_threads_per_session"] == 2)
        let retried = try #require(loads.last?["params"]?["config"])
        #expect(retried["agents.max_concurrent_threads_per_session"] == nil)
        #expect(retried["developer_instructions"] == .string(ParallelPrompt.guidance(limit: 2)))
        #expect(harness.transport.inner.unmetExpectations.isEmpty)
        await harness.events.wait { $0.contains { if case .item(let item) = $0 { item.id == CodexSession.parallelCapNoticeId } else { false } } }
        let notice = harness.events.all.compactMap { event -> TimelineItem? in
            if case .item(let item) = event, item.id == CodexSession.parallelCapNoticeId { item } else { nil }
        }
        #expect(notice.map(\.kind) == [.notice(text: CodexSession.parallelCapNotice)])
        #expect(!harness.log.lines.joined().contains("unknown field"))
    }

    /// A refusal that does not name the cap is not retried: the start fails as before.
    @Test func anotherRefusalStillFailsTheStart() async throws {
        let harness = H.make(["codex/handshake-thread-refused"], parallelLimit: 2)
        await #expect(throws: AgentFailure.self) { try await harness.session.start() }
        #expect(harness.written.filter { $0["method"] == "thread/start" }.count == 1)
    }

    @Test func onlyAnErrorNamingTheCapCounts() {
        #expect(CodexLaunch.refusesCap("unknown field `max_concurrent_threads_per_session`"))
        #expect(CodexLaunch.refusesCap("agents.max_threads is not supported with multi_agent_v2"))
        #expect(!CodexLaunch.refusesCap("invalid sandbox"))
        #expect(CodexLaunch.config(effort: nil, parallelLimit: 2, instructions: .read(nil), capsThreads: false)
            == ["developer_instructions": .string(ParallelPrompt.guidance(limit: 2))])
    }

    @Test func withoutALimitNothingMoreIsReadOrSent() async throws {
        let harness = try await H.started(folderTrusted: false)
        #expect(!harness.methods.contains("config/read"))
        #expect(Self.loadConfig(harness) == [:])
    }
}
