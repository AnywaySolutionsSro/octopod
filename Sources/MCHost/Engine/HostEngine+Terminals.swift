import Foundation
import MCProtocol

/// Interactive terminals on the Studio (TERM1, `HostFeature.studioTerminals`).
///
/// - `readTerminalDirectory` names the folder a terminal of a place starts in: a session's
///   folder (`shellDirectory(of:)`, the folder of CMD1's `!` commands) or the user's home.
/// - `openTerminal` starts the user's login shell (`<shell> -l`) on a PTY in that folder, as the
///   user, with the agents' environment (`AgentEnvironment.scrubbed`: no API keys, the login
///   shell's `PATH`), Octopod's opener as `BROWSER` in a session's terminal, and `TERM`,
///   `COLORTERM` and `LANG` for a terminal. From a laptop, the proof of
///   `PresenceStatement.studioTerminal` was checked before this (`presenceStatement`).
/// - Its output goes to the client that opened it, through that client's outbox, only while
///   the client's push lane has room (`TerminalLimits.outputBacklog`): otherwise the PTY fills
///   and the program waits. Nothing it prints or reads is kept, logged, or given to an agent
///   or the Supervisor.
/// - Only the client that opened a terminal may type into it, resize it or close it. A
///   terminal ends, with every process on its PTY (`PseudoTerminal`), when that client closes
///   it or its connection ends, when its session ends, and when the host quits.
///
/// The host log says a terminal opened (its id and the kind of place) and how it ended.
extension HostEngine {
    static let terminalOldClient = "Not opened: update Octopod on this Mac to open terminals on the Studio."
    static let terminalFolderChanged = "Not opened: the folder changed. Open the terminal again."
    static let terminalNoFolder = "Not opened: the folder is not there."
    static let terminalNoHome = "Not opened: the Studio's home folder is not known."
    static let terminalTooMany = "Not opened: too many terminals are open. Close one first."
    static let terminalBadSize = "Not done: the terminal size is out of range."
    static let terminalNotStarted = "The Studio's shell did not start."
    static let terminalNotCollected = "The shell ended, but how could not be read."
    static let terminalUnknown = "That terminal is not open."
    static let terminalInputTooLong = "Not sent: too much input at once."
    static let terminalNotReading = "Not sent: the terminal is not reading its input."

    func readTerminalDirectory(_ place: TerminalPlace) -> [ServerMessage] {
        switch terminalFolder(place) {
        case .failure(let refusal): [refusal.message]
        case .success(let folder): [.terminalDirectory(place: place, directory: folder)]
        }
    }

    func openTerminal(_ request: TerminalRequest, client: ClientOutbox?) async -> [ServerMessage] {
        guard let client, client.features.contains(.studioTerminals) else { return [.error(Self.terminalOldClient)] }
        guard request.size.isValid else { return [.error(Self.terminalBadSize)] }
        let folder: String
        switch terminalFolder(request.place) {
        case .failure(let refusal): return [refusal.message]
        case .success(let found): folder = found
        }
        // Byte for byte: Swift's `==` takes canonically equivalent paths as equal.
        guard Array(folder.utf8) == Array(request.directory.utf8) else { return [.error(Self.terminalFolderChanged)] }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            return [.error(Self.terminalNoFolder)]
        }
        let call = await terminalCall(request, folder: folder)
        // Counted after the wait above, with nothing awaited until the terminal is in the table.
        let mine = terminals.open.values.filter { $0.clientId == client.id }.count
        guard terminals.open.count < TerminalLimits.maxOnHost, mine < TerminalLimits.maxPerClient,
              terminals.open[request.terminalId] == nil
        else { return [.error(Self.terminalTooMany)] }
        let process: any TerminalProcess
        do {
            process = try terminals.launcher.launch(call)
        } catch {
            log("host: a terminal did not start: \(error)")
            return [.error(Self.terminalNotStarted)]
        }
        terminals.open[request.terminalId] = OpenTerminal(clientId: client.id, place: request.place, process: process)
        log("host: opened terminal \(request.terminalId.uuidString.lowercased()) (\(request.place.kind))")
        // Through the outbox, ahead of the first output: the client hears of it in order.
        client.send(.terminalOpened(terminalId: request.terminalId, directory: folder))
        Task { await carryOut(request.terminalId, process, client) }
        return []
    }

    func terminalInput(_ terminalId: UUID, data: Data, client: ClientOutbox?) -> [ServerMessage] {
        guard let open = owned(terminalId, by: client) else { return [.error(Self.terminalUnknown)] }
        guard data.count <= TerminalLimits.maxInputBytes else { return [.error(Self.terminalInputTooLong)] }
        guard open.process.write(data) else { return [.error(Self.terminalNotReading)] }
        return []
    }

    func resizeTerminal(_ terminalId: UUID, size: TerminalSize, client: ClientOutbox?) -> [ServerMessage] {
        guard let open = owned(terminalId, by: client) else { return [.error(Self.terminalUnknown)] }
        guard size.isValid else { return [.error(Self.terminalBadSize)] }
        open.process.resize(size)
        return []
    }

    /// Quietly nothing for a terminal this client does not have open: it may have ended on its
    /// own just before, and another client's terminal is not this one's to close or to learn of.
    func closeTerminal(_ terminalId: UUID, client: ClientOutbox?) -> [ServerMessage] {
        guard owned(terminalId, by: client) != nil else { return [] }
        endTerminals(.closed) { id, _ in id == terminalId }
        return []
    }

    /// The connection `clientId` ended: its terminals end with it, as its `!` runs do.
    func endTerminals(ofClient clientId: UUID) {
        endTerminals(.closed) { _, open in open.clientId == clientId }
    }

    /// The session ended: its terminals end.
    func endTerminals(of sessionId: String) {
        endTerminals(.sessionEnded) { _, open in open.place.sessionId == sessionId }
    }

    /// The host quits: every terminal ends.
    func endAllTerminals() {
        endTerminals(.hostStopping) { _, _ in true }
    }

    private func endTerminals(_ end: TerminalEnd, where matching: (UUID, OpenTerminal) -> Bool) {
        for (id, open) in terminals.open where matching(id, open) {
            if open.end == nil { terminals.open[id]?.end = end }
            open.process.terminate()
        }
    }

    private func owned(_ terminalId: UUID, by client: ClientOutbox?) -> OpenTerminal? {
        guard let open = terminals.open[terminalId], open.clientId == client?.id else { return nil }
        return open
    }

    /// Where a terminal of `place` starts.
    func terminalFolder(_ place: TerminalPlace) -> Result<String, ShellRefusal> {
        switch place {
        case .home:
            guard let home = agentHome else { return .failure(ShellRefusal(.error(Self.terminalNoHome))) }
            return .success(home)
        case .session(let id):
            do {
                guard let session = try session(id) else { return .failure(ShellRefusal(.error(HostErrorText.unknownSession))) }
                return .success(shellDirectory(of: session))
            } catch {
                return .failure(ShellRefusal(.error(HostErrorText.storeFailure)))
            }
        }
    }

    private func terminalCall(_ request: TerminalRequest, folder: String) async -> TerminalCall {
        var environment = AgentEnvironment.scrubbed(agentEnvironment(), path: await cleanedSessionPath())
        if let sessionId = request.place.sessionId { environment = withOpener(environment, for: sessionId) }
        for (name, value) in Self.terminalVariables { environment[name] = value }
        if environment["LANG"] == nil { environment["LANG"] = Self.defaultLanguage }
        return TerminalCall(
            executable: URL(fileURLWithPath: terminals.program ?? LoginShellPath.userShell()), args: ["-l"],
            environment: environment, cwd: URL(fileURLWithPath: folder), size: request.size)
    }

    /// What a terminal program reads to know what it draws on.
    static let terminalVariables = ["TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "Octopod"]
    static let defaultLanguage = "en_US.UTF-8"

    /// Runs the terminal until it ends, then says how, and forgets it.
    private func carryOut(_ terminalId: UUID, _ process: any TerminalProcess, _ client: ClientOutbox) async {
        let sink = TerminalSink(
            canSend: {
                // A terminal ends with the connection that opened it: nobody could see or close it.
                if client.isClosed { process.terminate() }
                return !client.isClosed && client.backlog < TerminalLimits.outputBacklog
            },
            output: { client.send(.terminalOutput(terminalId: terminalId, data: $0)) },
            foreground: { client.send(.terminalBusy(terminalId: terminalId, program: $0)) })
        let status = await process.run(sink)
        let end = terminals.open.removeValue(forKey: terminalId)?.end
            ?? status.map(TerminalEnd.exited) ?? .failed(Self.terminalNotCollected)
        client.send(.terminalEnded(terminalId: terminalId, end: end))
        log("host: terminal \(terminalId.uuidString.lowercased()) ended: \(end.reason.rawValue)")
    }
}

/// An `openTerminal` as the engine takes it.
struct TerminalRequest {
    let terminalId: UUID
    let place: TerminalPlace
    let directory: String
    let size: TerminalSize
}

/// One open terminal: whose it is, where, and how the host ended it (nil until it does).
struct OpenTerminal {
    let clientId: UUID
    let place: TerminalPlace
    let process: any TerminalProcess
    var end: TerminalEnd?
}

/// The engine's terminals (`HostEngine+Terminals`).
struct TerminalState {
    /// What starts a terminal. Tests give a fake.
    var launcher: any TerminalLaunching = PseudoTerminalLauncher()
    /// The shell; nil is the user's login shell (`LoginShellPath.userShell`).
    var program: String?
    var open: [UUID: OpenTerminal] = [:]
}
