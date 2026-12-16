import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// PAR1: what each agent is told and set for a session's parallel limit at launch.
struct ParallelLaunchTests {
    static func claudeSpec(parallel: Int?, environment: [String: String] = ["PATH": "/usr/bin:/bin"]) -> AgentLaunchSpec {
        AgentLaunchSpec(
            sessionId: "s1", agent: .claude, executable: ClaudeLaunchTests.claude,
            workingDirectory: URL(fileURLWithPath: "/tmp/project"), conversation: .new(id: ClaudeLaunchTests.uuid),
            mode: .rules, model: nil, effort: nil, extraDirectories: [], folderTrusted: true, environment: environment,
            parallelLimit: parallel)
    }

    // MARK: The guidance

    @Test func theGuidanceNamesTheNumberAndAsksForFanOut() {
        let text = ParallelPrompt.guidance(limit: 4)
        #expect(text.contains("at most 4 subagents or background tasks"))
        #expect(text.contains("in parallel"))
        #expect(text.contains("never have more than 4 running"))
        #expect(text.hasPrefix(ParallelPrompt.marker))
    }

    @Test func aLimitOfOneAsksForOneAtATime() {
        let text = ParallelPrompt.guidance(limit: 1)
        #expect(text.contains("at most 1 subagent or background task at a time"))
        #expect(!text.contains("in parallel"))
        #expect(text.hasPrefix(ParallelPrompt.marker))
    }

    @Test func theSpecKeepsOnlyALimitInRange() {
        #expect(Self.claudeSpec(parallel: 0).parallelLimit == nil)
        #expect(Self.claudeSpec(parallel: 17).parallelLimit == nil)
        #expect(Self.claudeSpec(parallel: 16).parallelLimit == 16)
        #expect(Self.claudeSpec(parallel: nil).parallelLimit == nil)
    }

    // MARK: Claude

    @Test func claudeIsToldTheLimitAndCappedByItsOwnVariable() throws {
        let spec = Self.claudeSpec(parallel: 3, environment: ["PATH": "/usr/bin", "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS": "99"])
        let arguments = ClaudeLaunch.arguments(spec)
        let flag = try #require(arguments.firstIndex(of: "--append-system-prompt"))
        #expect(arguments[flag + 1] == ParallelPrompt.guidance(limit: 3))
        let transport = try ClaudeLaunch.transportSpec(spec)
        #expect(transport.arguments == arguments)
        // The user's own value is stripped with every CLAUDE variable; the session's limit is set.
        #expect(transport.environment[ClaudeLaunch.concurrencyVariable] == "3")
        #expect(transport.environment["PATH"] == "/usr/bin")
    }

    @Test func claudeWithoutALimitIsToldAndSetNothing() throws {
        let spec = Self.claudeSpec(parallel: nil, environment: ["PATH": "/usr/bin", "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS": "99"])
        #expect(!ClaudeLaunch.arguments(spec).contains("--append-system-prompt"))
        #expect(try ClaudeLaunch.transportSpec(spec).environment[ClaudeLaunch.concurrencyVariable] == nil)
    }

    @Test func theGuidanceComesLastAndNoForbiddenFlagJoinsIt() {
        let arguments = ClaudeLaunch.arguments(Self.claudeSpec(parallel: 2))
        #expect(Array(arguments.suffix(2)) == ["--append-system-prompt", ParallelPrompt.guidance(limit: 2)])
        for forbidden in ["--bare", "--setting-sources", "--strict-mcp-config", "--disable-slash-commands", "--system-prompt"] {
            #expect(!arguments.contains(forbidden))
        }
        #expect(!arguments.contains { $0.contains("dangerously") })
    }

    // MARK: Codex

    @Test func codexIsCappedAndToldThroughTheThreadConfig() {
        let config = CodexLaunch.config(effort: "high", parallelLimit: 5, instructions: .read(nil))
        #expect(config == [
            "model_reasoning_effort": "high", "agents.max_concurrent_threads_per_session": 5,
            "developer_instructions": .string(ParallelPrompt.guidance(limit: 5)),
        ])
    }

    @Test func codexKeepsTheUsersOwnDeveloperInstructionsFirst() {
        let config = CodexLaunch.config(effort: nil, parallelLimit: 2, instructions: .read("Answer in French."))
        #expect(config["developer_instructions"] == .string("Answer in French.\n\n" + ParallelPrompt.guidance(limit: 2)))
    }

    @Test func codexInstructionsTooLongToJoinAreLeftAsTheyAre() {
        let long = String(repeating: "x", count: CodexLaunch.maxDeveloperInstructionsBytes)
        let config = CodexLaunch.config(effort: nil, parallelLimit: 2, instructions: .read(long))
        // The cap still holds; the user's instructions are not replaced or cut.
        #expect(config == ["agents.max_concurrent_threads_per_session": 2])
    }

    @Test func codexWithoutALimitGetsNeitherKey() {
        #expect(CodexLaunch.config(effort: nil, parallelLimit: nil, instructions: .read("Mine")) == [:])
    }

    /// Unread, the user's instructions could be replaced: only the cap goes.
    @Test func codexInstructionsNotReadAreNeverReplaced() {
        #expect(CodexLaunch.config(effort: nil, parallelLimit: 3) == ["agents.max_concurrent_threads_per_session": 3])
    }

    @Test func theThreadLoadCarriesTheLimit() {
        let params = CodexThreadParams(
            cwd: "/ws", sandbox: .workspaceWrite, approvalPolicy: .onRequest, model: nil, effort: nil, parallelLimit: 4,
            instructions: .read("Mine"))
        let config = CodexMethod.threadStart(params).params()["config"]
        #expect(config?["agents.max_concurrent_threads_per_session"] == 4)
        #expect(config?["developer_instructions"] == .string("Mine\n\n" + ParallelPrompt.guidance(limit: 4)))
    }

    @Test func theUsersDeveloperInstructionsAreReadFromTheMergedConfig() {
        #expect(CodexLaunch.developerInstructions(["config": ["developer_instructions": "Be brief."]]) == "Be brief.")
        #expect(CodexLaunch.developerInstructions(["config": [:]]) == nil)
        #expect(CodexLaunch.developerInstructions(["config": ["developer_instructions": 3]]) == nil)
        #expect(CodexLaunch.developerInstructions(.null) == nil)
    }
}
