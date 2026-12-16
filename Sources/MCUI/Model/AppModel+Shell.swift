import Foundation
import MCProtocol

/// `!` in the composer (CMD1): the text after it runs as a shell command on the Studio, in
/// the session's folder, instead of going to the agent. Each run is a card in the conversation,
/// after the row that was newest when it was run (CMD2, `ConversationEntry`), with its output,
/// its status, Copy and Stop (`ShellRunCard`). From a laptop every command is
/// signed with Touch ID for exactly that session, folder and command; on the Studio's own
/// window it is not. Only the user's own Return sends one: nothing else in the app calls
/// `runShellCommand`.
extension AppModel {
    /// Cards kept per session; the oldest go first.
    static let maxShellCards = 8
    static let shellUnsupported = "This Studio's Octopod can't run commands. Update Octopod on the Studio."
    static let shellInvalid = "Not run: the command is too long or holds control characters."

    /// The draft of `sessionId` would run on the Studio: the composer says so.
    public func composerRunsShell(_ sessionId: String) -> Bool {
        // With an attachment the draft goes to the agent, as a message (`sendComposerWithAttachments`).
        hostFeatures.contains(.shellCommands) && !attachments.hasAttachments(sessionId) && ShellInput.isCommand(composerDraft(for: sessionId))
    }

    /// The `!` cards of `sessionId`, oldest first.
    public func shellCards(for sessionId: String) -> [ShellRunView] {
        shellRuns[sessionId] ?? []
    }

    /// Return on a draft that starts with `!`: the command is sent (the folder is asked for
    /// first, so a laptop can sign it), the draft goes into the prompt history and is cleared.
    /// False when nothing was sent and the draft stays.
    @discardableResult
    func runShellCommand(_ command: String, typed: String, sessionId: String) -> Bool {
        guard hostFeatures.contains(.shellCommands) else {
            showToast(.error, Self.shellUnsupported)
            return false
        }
        guard ShellLimits.isValid(command) else {
            showToast(.error, Self.shellInvalid)
            return false
        }
        let run = ShellRunView(
            id: UUID(), sessionId: sessionId, command: command, after: timelines[sessionId]?.visibleRows.last?.id)
        shellRuns[sessionId] = Array((shellCards(for: sessionId) + [run]).suffix(Self.maxShellCards))
        pendingShell[run.id] = command
        onSend(.readShellDirectory(sessionId: sessionId))
        clearDraft(for: sessionId)
        recordSent(typed, in: sessionId)
        conversationJumpedToLatest()
        return true
    }

    /// The folder of `sessionId`: every command waiting for it is signed (on a laptop) and sent.
    func applyShellDirectory(_ sessionId: String, directory: String) {
        for run in shellCards(for: sessionId) {
            guard let command = pendingShell.removeValue(forKey: run.id) else { continue }
            updateShellRun(run.id, in: sessionId) { $0.in(directory) }
            let reason = Self.shellReason(command, directory: directory)
            sendProven(.shell(sessionId: sessionId, directory: directory, command: command), reason: reason, declined: { [weak self] in
                self?.updateShellRun(run.id, in: sessionId) { $0.failing("Not run: Touch ID was not given.") }
            }) { proof in
                .runShell(sessionId: sessionId, runId: run.id, command: command, directory: directory, proof: proof)
            }
        }
    }

    /// What the Touch ID prompt says: the command on one line, its length when it is cut
    /// or spans lines (the card in the conversation shows it whole), and the folder.
    static func shellReason(_ command: String, directory: String) -> String {
        let line = CardText.plain(command, maxLength: shellReasonLength)
        let length = line == command ? "" : " (\(command.count) characters; the card shows it whole)"
        return "run “\(line)”\(length) on the Studio in \(CardText.plain(directory, maxLength: shellReasonLength))"
    }

    static let shellReasonLength = 160

    /// The host's word on a run of this client's.
    func applyShellRun(_ update: ShellRunUpdate) {
        updateShellRun(update.runId, in: update.sessionId) { $0.applying(update) }
    }

    /// **Stop**: the host kills the run's whole process group.
    public func stopShellRun(_ runId: UUID, sessionId: String) {
        guard let run = shellCards(for: sessionId).first(where: { $0.id == runId }), run.phase == .running, !run.isStopping
        else { return }
        updateShellRun(runId, in: sessionId) { run in
            var next = run
            next.isStopping = true
            return next
        }
        onSend(.stopShell(sessionId: sessionId, runId: runId))
    }

    /// The chevron: the output shows or folds away.
    public func toggleShellRun(_ runId: UUID, sessionId: String) {
        updateShellRun(runId, in: sessionId) { run in
            var next = run
            next.isExpanded.toggle()
            return next
        }
    }

    /// ×: the card goes, a running command is stopped, and what it printed does not go to the agent.
    public func dismissShellRun(_ runId: UUID, sessionId: String) {
        let run = shellCards(for: sessionId).first { $0.id == runId }
        shellRuns[sessionId] = shellCards(for: sessionId).filter { $0.id != runId }
        pendingShell[runId] = nil
        guard let run, run.phase != .starting else { return }
        if run.phase == .running { onSend(.stopShell(sessionId: sessionId, runId: runId)) }
        onSend(.discardShellOutput(sessionId: sessionId, runId: runId))
    }

    /// A refused `runShell`, `stopShell` or folder read: the card says why. True when a card did.
    func shellRequestFailed(_ subject: HostErrorSubject, _ message: String) -> Bool {
        guard let sessionId = subject.sessionId else { return false }
        let reason = CardText.plain(message, maxLength: 200)
        if subject.answers(RequestName.readShellDirectory) {
            let waiting = shellCards(for: sessionId).filter { pendingShell[$0.id] != nil }
            for run in waiting {
                pendingShell[run.id] = nil
                updateShellRun(run.id, in: sessionId) { $0.failing(reason) }
            }
            return !waiting.isEmpty
        }
        guard subject.answers(RequestName.runShell, RequestName.stopShell),
              let runId = subject.itemId.flatMap(UUID.init(uuidString:)),
              let run = shellCards(for: sessionId).first(where: { $0.id == runId })
        else { return false }
        if subject.answers(RequestName.stopShell) {
            updateShellRun(runId, in: sessionId) { run in
                var next = run
                next.isStopping = false
                return next
            }
            return false
        }
        if run.isRunning { updateShellRun(runId, in: sessionId) { $0.failing(reason) } }
        return true
    }

    private func updateShellRun(_ runId: UUID, in sessionId: String, _ change: (ShellRunView) -> ShellRunView) {
        guard let runs = shellRuns[sessionId], let index = runs.firstIndex(where: { $0.id == runId }) else { return }
        var next = runs
        next[index] = change(runs[index])
        shellRuns[sessionId] = next
    }
}
