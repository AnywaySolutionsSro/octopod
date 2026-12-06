import Foundation
import MCProtocol
import Synchronization

/// One shell run's output as it arrives (CMD1), from the reader threads. Both streams
/// together are kept up to `ShellLimits.maxOutputBytes` for the client, and each stream up to
/// `ShellLimits.contextBytes` for the agent; the rest is dropped (and still read).
final class ShellOutput: Sendable {
    private struct State {
        var pending = Data()
        var shown = 0
        var truncated = false
        var stdout = Data()
        var stderr = Data()
    }

    private let state = Mutex(State())

    @Sendable func append(_ stream: ShellStream, _ data: Data) {
        state.withLock { current in
            let kept = data.prefix(max(ShellLimits.maxOutputBytes - current.shown, 0))
            if kept.count < data.count { current.truncated = true }
            current.pending.append(kept)
            current.shown += kept.count
            switch stream {
            case .stdout: current.stdout.append(data.prefix(max(ShellLimits.contextBytes - current.stdout.count, 0)))
            case .stderr: current.stderr.append(data.prefix(max(ShellLimits.contextBytes - current.stderr.count, 0)))
            }
        }
    }

    var truncated: Bool { state.withLock { $0.truncated } }

    /// The output not yet taken: whole characters only, unless `final`, when what is left of
    /// a cut character reads as U+FFFD.
    func take(final: Bool) -> String {
        state.withLock { current in
            let cut = final ? current.pending.count : Self.completePrefix(current.pending)
            let taken = current.pending.prefix(cut)
            current.pending = Data(current.pending.dropFirst(cut))
            return String(decoding: taken, as: UTF8.self)
        }
    }

    /// What the agent gets of each stream: cleaned of escape sequences and hidden characters.
    func context() -> (stdout: String, stderr: String) {
        state.withLock { current in
            (Self.clean(current.stdout), Self.clean(current.stderr))
        }
    }

    /// Cleaned, then anything shaped like a secret (`KEY=…`, tokens, private key blocks)
    /// redacted line by line (`ConfigRedactor`), before the agent reads it.
    static func clean(_ data: Data) -> String {
        ConfigRedactor.redact(TextSanitizer.multiline(String(decoding: data, as: UTF8.self), maxBytes: ShellLimits.contextBytes))
    }

    /// How many leading bytes of `data` end on a character boundary: a lead byte among the
    /// last three whose sequence is not complete yet is left for later.
    static func completePrefix(_ data: Data) -> Int {
        let bytes = [UInt8](data.suffix(3))
        for (back, byte) in bytes.reversed().enumerated() {
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : byte >= 0x80 ? 0 : 1
            // A continuation byte: look further back for its lead.
            guard length != 0 else { continue }
            return length > back + 1 ? data.count - back - 1 : data.count
        }
        return data.count
    }
}

/// The shell runs the engine keeps (CMD1): each running run's **Stop**, and per session the
/// finished runs whose output goes to the agent with the next message. Neither outlives the
/// host process.
struct ShellState {
    /// What runs a command. Tests give a fake.
    var runner: any ShellProcessRunning = SpawnedShellProcess()
    /// The shell; nil is the user's login shell (`LoginShellPath.userShell`).
    var program: String?
    var timeout: Duration = .seconds(ShellLimits.timeoutSeconds)
    var flush: Duration = HostEngine.shellFlush
    /// Running runs, by id: their session and their control.
    var running: [UUID: (sessionId: String, control: ShellControl)] = [:]
    /// Running runs whose output the user put away (×): it is not kept for the agent.
    var discarded: Set<UUID> = []
    /// Finished runs per session, oldest first, at most `ShellLimits.maxContextRuns`.
    var context: [String: [PendingShellOutput]] = [:]

    mutating func keep(_ output: PendingShellOutput, for sessionId: String) {
        context[sessionId] = Array(((context[sessionId] ?? []) + [output]).suffix(ShellLimits.maxContextRuns))
    }

    /// × on a card: the run's output does not go to the agent.
    mutating func discard(_ runId: UUID, of sessionId: String) {
        if running[runId]?.sessionId == sessionId { discarded.insert(runId) }
        context[sessionId] = context[sessionId]?.filter { $0.runId != runId }
    }

    /// Stops the runs `matching` and forgets their sessions' output, theirs included.
    mutating func end(where matching: (String) -> Bool) {
        for (runId, run) in running where matching(run.sessionId) {
            discarded.insert(runId)
            run.control.stop()
        }
        context = context.filter { !matching($0.key) }
    }
}

/// A finished run's output, waiting for the session's next message.
struct PendingShellOutput: Equatable {
    let runId: UUID
    let entry: ShellContext.Entry
}
