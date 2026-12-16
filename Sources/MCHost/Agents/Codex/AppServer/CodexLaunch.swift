import Foundation
import MCProtocol

/// How a Codex session's `codex app-server` is started, and the per-mode policy of spec §4.4.
///
/// The user's own Codex hooks run by default, as in their terminal. `hooksEnabled: false`
/// is the off switch: `--disable hooks` for the process and `features.hooks = false` on every
/// thread load, because Codex keeps no `config` override across a load.
/// The user's own Codex developer instructions, as this session found them (PAR1).
enum CodexUserInstructions: Sendable, Equatable {
    /// Not read: Codex refused the read, or the session did not need it.
    case unread
    /// Read: the user's text, or nil when they have none.
    case read(String?)
}

enum CodexLaunch {
    /// The launch line with hooks on. Never a `CODEX_HOME`, never a bypass flag.
    static let arguments = ["app-server", "-c", "check_for_update_on_startup=false"]
    /// What is added when the session turns the user's hooks off.
    static let hooksOffArguments = ["--disable", "hooks"]
    /// Removed from the environment again, even though `AgentEnvironment` already scrubs them:
    /// another home would split the user's Codex state, and a key would bill the API.
    static let forbiddenEnvironment: Set = ["CODEX_HOME", "OPENAI_API_KEY", "CODEX_API_KEY"]

    static func transportSpec(_ spec: AgentLaunchSpec, hooksEnabled: Bool = true) -> TransportSpec {
        let arguments = hooksEnabled ? arguments : ["app-server"] + hooksOffArguments + Array(arguments.dropFirst())
        return TransportSpec(
            executable: spec.executable, arguments: arguments,
            environment: spec.environment.filter { !forbiddenEnvironment.contains($0.key) },
            workingDirectory: spec.workingDirectory)
    }

    /// The approval policy, the turn's and the thread's sandbox, and the collaboration mode.
    /// An untrusted folder is read-only and asks before everything, in every mode: a writable
    /// load there makes Codex record the folder as trusted in `~/.codex/config.toml` (spec §7.3).
    static func policy(mode: PermissionMode, folderTrusted: Bool) -> (
        approval: CodexApprovalPolicy, sandbox: CodexSandboxPolicy, threadSandbox: CodexSandboxMode,
        collaboration: CodexCollaboration
    ) {
        let collaboration: CodexCollaboration = mode == .plan ? .plan : .standard
        guard folderTrusted else { return (.onRequest, .readOnly(network: false), .readOnly, collaboration) }
        switch mode {
        case .rules, .acceptEdits: return (.onRequest, .workspaceWrite(network: false), .workspaceWrite, collaboration)
        case .plan: return (.onRequest, .readOnly(network: false), .readOnly, collaboration)
        case .bypass: return (.never, .workspaceWrite(network: false), .workspaceWrite, collaboration)
        }
    }

    /// Codex's cap on the spawned-agent threads a session has open at once, besides its main
    /// one (the current key of Codex's config reference; `agents.max_threads` is its legacy
    /// alias, which Octopod never sends).
    static let maxThreadsKey = "agents.max_concurrent_threads_per_session"
    /// What an error naming the cap holds: the key, or its legacy alias.
    static let capKeyWords = ["max_concurrent_threads_per_session", "max_threads"]
    /// Codex's developer instructions (`developer_instructions`). A `config` override replaces
    /// the user's own value, so the user's comes first and the parallel guidance after it.
    static let developerInstructionsKey = "developer_instructions"
    /// The longest developer instructions Octopod sends. When the user's own and the guidance
    /// do not fit together, the guidance is left out and the user's stay as they are.
    static let maxDeveloperInstructionsBytes = 16_384

    /// The `config` map sent on every `thread/start` and `thread/resume`. With a parallel
    /// limit (PAR1) it caps Codex's agent threads and, once the user's own developer
    /// instructions were read, adds the guidance after them. Unread, they are left alone:
    /// only the cap is sent, since an override would replace them.
    /// `capsThreads: false` leaves the cap out and keeps the guidance: the thread is loaded
    /// again so after Codex refused the cap (`CodexSession.openThread`).
    static func config(
        effort: String?, hooksEnabled: Bool = true, parallelLimit: Int? = nil, instructions: CodexUserInstructions = .unread,
        capsThreads: Bool = true
    ) -> JSONValue {
        var members: [String: JSONValue] = [:]
        if !hooksEnabled { members["features.hooks"] = .bool(false) }
        if let effort { members["model_reasoning_effort"] = .string(effort) }
        if let parallelLimit {
            if capsThreads { members[maxThreadsKey] = .number(Double(parallelLimit)) }
            if case .read(let mine) = instructions {
                let guidance = ParallelPrompt.guidance(limit: parallelLimit)
                let joined = mine.map { $0 + "\n\n" + guidance } ?? guidance
                if joined.utf8.count <= maxDeveloperInstructionsBytes { members[developerInstructionsKey] = .string(joined) }
            }
        }
        return .object(members)
    }

    /// True for an error message that names the cap's key: Codex refused the thread's
    /// `config` because of it. The message is only searched, never shown or logged.
    static func refusesCap(_ message: String) -> Bool {
        capKeyWords.contains { message.contains($0) }
    }

    /// The user's own developer instructions in a `config/read` reply (its merged `config`);
    /// nil when there are none or they are not text.
    static func developerInstructions(_ configRead: JSONValue) -> String? {
        guard case .string(let text)? = configRead["config"]?[developerInstructionsKey] else { return nil }
        return text
    }

    /// The terminal hand-off (spec §6.9): `codex resume <thread>`. `--` keeps a thread id from
    /// ever being read as an option.
    static func terminalResume(executable: String, threadId: String) -> [String] {
        [executable, "resume", "--", threadId]
    }
}
