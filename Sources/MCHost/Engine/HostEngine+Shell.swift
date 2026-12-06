import Foundation
import MCProtocol

/// Shell commands typed after `!` in a session's composer (CMD1, `HostFeature.shellCommands`).
///
/// - `readShellDirectory` names the folder a command of the session runs in: its worktree,
///   or its project folder.
/// - `runShell` runs the command with the user's login shell (`<shell> -l -c <command>`) in
///   that folder, as the user, with the agents' environment (`AgentEnvironment.scrubbed`: no
///   API keys, `CLAUDE_CONFIG_DIR` kept, the login shell's `PATH`, Octopod's opener as
///   `BROWSER`), in a process group of its own, with its stdin closed. Its output streams to
///   the client that asked, as `shellRun` updates; it is killed after
///   `ShellLimits.timeoutSeconds` or on `stopShell`. From a laptop, the proof of
///   `PresenceStatement.shell` was checked before this (`presenceStatement`).
/// - What it printed goes to the agent once, after the session's next message
///   (`ShellContext`), as Claude Code's bash mode gives it to the model.
///
/// Only a client's `runShell` starts a command: no agent, Supervisor or grant sends one. The
/// host log says that a command ran and how it ended, never the command or its output.
extension HostEngine {
    static let shellOldClient = "Not run: update Octopod on this Mac to run commands on the Studio."
    static let shellInvalid = "Not run: the command is empty, too long, or holds control characters."
    static let shellFolderChanged = "Not run: the session's folder changed. Type the command again."
    static let shellNoFolder = "Not run: the session's folder is not there."
    static let shellBusy = "Not run: commands are already running on the Studio. Stop one first."
    static let shellNotRunning = "Not stopped: that command is not running."
    static let shellNotStarted = "The Studio's shell did not start."
    static let shellBoundaryRefusal = "Not sent: the message holds Octopod's own marker \(ShellContext.boundary)."
    /// How often new output is sent while a command runs.
    static let shellFlush: Duration = .milliseconds(150)

    func readShellDirectory(_ sessionId: String) -> [ServerMessage] {
        switch shellSession(sessionId) {
        case .failure(let refusal): [refusal.message]
        case .success(let session): [.shellDirectory(sessionId: session.id, directory: shellDirectory(of: session))]
        }
    }

    func runShell(_ request: ShellRequest, client: ClientOutbox?) async -> [ServerMessage] {
        guard let client, client.features.contains(.shellRuns) else { return [.error(Self.shellOldClient)] }
        guard ShellLimits.isValid(request.command) else { return [.error(Self.shellInvalid)] }
        let session: SessionInfo
        switch shellSession(request.sessionId) {
        case .failure(let refusal): return [refusal.message]
        case .success(let found): session = found
        }
        let folder = shellDirectory(of: session)
        // Byte for byte: Swift's `==` takes canonically equivalent paths as equal.
        guard Array(folder.utf8) == Array(request.directory.utf8) else { return [.error(Self.shellFolderChanged)] }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            return [.error(Self.shellNoFolder)]
        }
        guard shell.running.count < ShellLimits.maxRunning, shell.running[request.runId] == nil else {
            return [.error(Self.shellBusy)]
        }
        let control = ShellControl()
        shell.running[request.runId] = (session.id, control)
        let environment = withOpener(AgentEnvironment.scrubbed(agentEnvironment(), path: await cleanedSessionPath()), for: session.id)
        let call = ShellCall(
            executable: URL(fileURLWithPath: shell.program ?? LoginShellPath.userShell()), args: ["-l", "-c", request.command],
            environment: environment, cwd: URL(fileURLWithPath: folder))
        let started = ShellRunUpdate(
            runId: request.runId, sessionId: session.id, command: request.command, directory: folder, output: "", state: .running)
        log("host: running a shell command for session \(session.id) (run \(request.runId.uuidString.lowercased()))")
        Task { await carryOut(call, started, control, client) }
        return [.shellRun(started)]
    }

    func stopShell(_ runId: UUID, sessionId: String) -> [ServerMessage] {
        guard let run = shell.running[runId], run.sessionId == sessionId else { return [.error(Self.shellNotRunning)] }
        run.control.stop()
        log("host: stopping a shell command for session \(sessionId) (run \(runId.uuidString.lowercased()))")
        return []
    }

    /// What the user's finished commands printed, for a message `text` to the session: taken
    /// once; none for a slash command (`ShellContext.takesContext`).
    func takeShellContext(for sessionId: String, text: String) -> [PendingShellOutput] {
        guard ShellContext.takesContext(text) else { return [] }
        return shell.context.removeValue(forKey: sessionId) ?? []
    }

    /// `taken`, or none when its text would need a presence proof (`needsPresence`).
    static func safeShellContext(
        _ taken: [PendingShellOutput], needsPresence: ([ShellContext.Entry]) -> Bool
    ) -> [PendingShellOutput] {
        taken.isEmpty || !needsPresence(taken.map(\.entry)) ? taken : []
    }

    /// The agent did not take the message: its output waits for the next one, before
    /// anything that finished since.
    func restoreShellContext(_ taken: [PendingShellOutput], for sessionId: String) {
        guard !taken.isEmpty else { return }
        shell.context[sessionId] = Array((taken + (shell.context[sessionId] ?? [])).suffix(ShellLimits.maxContextRuns))
    }

    /// A send's replies say the agent did not take it.
    static func wasRefused(_ replies: [ServerMessage]) -> Bool {
        replies.contains { reply in
            switch reply {
            case .error, .failure, .inputState(_, _, .dropped): true
            default: false
            }
        }
    }

    /// × on a card: that run's output does not go to the agent.
    func discardShellOutput(_ runId: UUID, sessionId: String) -> [ServerMessage] {
        shell.discard(runId, of: sessionId)
        return []
    }

    /// The session ended: its running commands are stopped and their output forgotten.
    func endShellRuns(of sessionId: String) {
        shell.end { $0 == sessionId }
    }

    /// The host quits: every running command is stopped.
    func endAllShellRuns() {
        shell.end { _ in true }
    }

    /// Where a command of `session` runs: the folder its agent runs in, else its project.
    func shellDirectory(of session: SessionInfo) -> String {
        Self.shellDirectory(recorded: try? store.launchRecord(sessionId: session.id), project: session.projectPath)
    }

    static func shellDirectory(recorded: LaunchRecord?, project: String) -> String {
        recorded?.workingDirectory ?? project
    }

    private func shellSession(_ sessionId: String) -> Result<SessionInfo, ShellRefusal> {
        do {
            guard let session = try session(sessionId) else { return .failure(ShellRefusal(.error(HostErrorText.unknownSession))) }
            return .success(session)
        } catch {
            return .failure(ShellRefusal(.error(HostErrorText.storeFailure)))
        }
    }

    /// Runs the call, sends its output every `shellFlush` and then how it ended, and keeps
    /// what it printed for the agent.
    private func carryOut(_ call: ShellCall, _ started: ShellRunUpdate, _ control: ShellControl, _ client: ClientOutbox) async {
        let output = ShellOutput()
        let flush = shell.flush
        let pump = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: flush)
                // A run ends with the connection that started it: nobody could see or stop it.
                if client.isClosed { control.stop() }
                let text = output.take(final: false)
                if !text.isEmpty { client.send(.shellRun(started.with(output: text))) }
            }
        }
        let ending = await shell.runner.run(call, timeout: shell.timeout, control: control, output: output.append)
        pump.cancel()
        await pump.value
        let rest = output.take(final: true)
        let finished: ShellRunUpdate = switch ending {
        case .exited(let status):
            ShellRunUpdate(
                runId: started.runId, sessionId: started.sessionId, command: started.command, directory: started.directory,
                output: rest, state: .exited, exitStatus: status, truncated: output.truncated)
        case .timedOut, .stopped, .notStarted:
            ShellRunUpdate(
                runId: started.runId, sessionId: started.sessionId, command: started.command, directory: started.directory,
                output: ending == .notStarted ? Self.shellNotStarted : rest, state: Self.state(of: ending),
                truncated: output.truncated)
        }
        client.send(.shellRun(finished))
        shell.running[started.runId] = nil
        let kept = shell.discarded.remove(started.runId) == nil
        if ending != .notStarted, kept {
            let printed = output.context()
            let entry = ShellContext.Entry(
                command: ConfigRedactor.redact(started.command), stdout: printed.stdout, stderr: printed.stderr,
                exitStatus: finished.exitStatus)
            shell.keep(PendingShellOutput(runId: started.runId, entry: entry), for: started.sessionId)
        }
        log("host: a shell command for session \(started.sessionId) ended: \(Self.logWord(ending))")
    }

    static func state(of ending: ShellEnding) -> ShellRunUpdate.State {
        switch ending {
        case .exited: .exited
        case .timedOut: .timedOut
        case .stopped: .stopped
        case .notStarted: .failed
        }
    }

    static func logWord(_ ending: ShellEnding) -> String {
        switch ending {
        case .exited(let status): "exit \(status)"
        case .timedOut: "timed out"
        case .stopped: "stopped"
        case .notStarted: "did not start"
        }
    }
}

/// A `runShell` as the engine takes it.
struct ShellRequest {
    let sessionId: String
    let runId: UUID
    let command: String
    let directory: String
}

/// A refusal of a shell request, as its answer.
struct ShellRefusal: Error {
    let message: ServerMessage

    init(_ message: ServerMessage) {
        self.message = message
    }
}
