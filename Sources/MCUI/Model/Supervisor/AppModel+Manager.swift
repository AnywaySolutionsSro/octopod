import Foundation
import MCProtocol

extension AppModel {
    static let learningOff = "Learning is off. Change Learn in Manager to save memories."

    var latestManagerOffer: ManagerOffer? {
        guard managerState?.mode == .active, !supervisorPanel.isDoctor,
              let reply = supervisorPanel.thread.last, reply.role == .supervisor else { return nil }
        return ManagerOffer.proposed(in: reply.body)
    }

    func reviewManagerOffer(_ offer: ManagerOffer, ideaID: UUID? = nil) {
        guard let state = managerState, state.mode == .active else {
            return showToast(.error, "Enable Supervisor Manager before assigning work.")
        }
        switch offer {
        case .update(let scope):
            if hostFeatures.contains(.studioReviews) {
                guard canSendSupervisorMessage else { return }
                sendToSupervisor("Review \(scope.rawValue) updates")
            } else {
                prepareUpdates(scope)
            }
        case .remember(let text):
            guard state.authority(.learn) != .forbidden else { return showToast(.error, Self.learningOff) }
            managerRequest = ManagerRequest(revision: state.revision, command: .remember(text),
                                            summary: "Remember this across all projects?\n\n" + text)
        case .list(let entries):
            var tasks = [ManagerTask]()
            var lines = ["Start these assignments in separate worktrees and review each result?"]
            for entry in entries {
                guard let path = managerProject(entry.project, state: state) else {
                    return showToast(.error, "Choose an unambiguous project in Manager.")
                }
                let task = ManagerTask(project: path, objective: entry.objective, agent: entry.agent, after: entry.after)
                guard ManagerTask.distinct(tasks + [task]), task.validOrder(at: tasks.count) else {
                    return showToast(.error, "Check duplicate tasks and task order.")
                }
                tasks.append(task)
                let order = task.after.map { " · after " + $0.map(String.init).joined(separator: ",") } ?? ""
                lines.append("\(tasks.count). \(path) · \(entry.agent.rawValue)\(order)\n\(entry.objective)")
            }
            managerRequest = ManagerRequest(revision: state.revision, command: .assignList(tasks),
                                            summary: lines.joined(separator: "\n\n"))
        case .assign(let name, let agent, let objective):
            guard let path = managerProject(name, state: state) else {
                return showToast(.error, "Choose an unambiguous project in Manager.")
            }
            let command = ideaID.map { ManagerCommand.assignIdea(id: $0, project: path, objective: objective, agent: agent) }
                ?? .assign(project: path, objective: objective, agent: agent)
            managerRequest = ManagerRequest(revision: state.revision, command: command,
                summary: "Start a managed \(agent.rawValue) worker in a new worktree and review the result?\n\(path)\n\n\(objective)")
        }
    }

    private func managerProject(_ name: String, state: ManagerState) -> String? {
        var matches = Set(projects.filter { ($0.name == name || $0.path == name) && $0.isGitRepository }.map(\.path))
        for item in state.inventory?.resources ?? [] where item.status == .managed && item.provider {
            if item.path == name || URL(fileURLWithPath: item.path).lastPathComponent == name { matches.insert(item.path) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    func followManager() {
        guard hostFeatures.contains(.developmentManager) else { return }
        _ = sendAssistant(.manageSupervisor(.inspect, revision: ManagerState().revision))
    }

    func canConfirmManagerChange(_ command: ManagerCommand, revision: UUID) -> Bool {
        connection == .connected && managerState?.revision == revision &&
            ClientMessage.manageSupervisor(command, revision: revision).isServed(by: hostFeatures)
    }

    func managerChange(
        _ command: ManagerCommand, revision: UUID, stillCurrent: @escaping @MainActor () -> Bool = { true },
        didSend: @escaping @MainActor () -> Void = {}
    ) {
        guard canConfirmManagerChange(command, revision: revision) else {
            showToast(.error, "Manager changed. Check the latest state before trying again.")
            followManager()
            return
        }
        let reason = "Confirm this action for Alfred on the Studio"
        let send: @MainActor (PresenceProof?) -> Void = { [weak self, managerLink] proof in
            guard let self, self.managerLink == managerLink, stillCurrent() else { return }
            self.sendManagerChange(command, revision: revision, proof: proof, didSend: didSend)
        }
        if presenceSigner?.hasKey == true {
            prove(.manager(command, revision: revision), reason: reason, send)
        } else if [.pause, .stop].contains(command) {
            send(nil)
        } else if let managerSigner {
            Task {
                guard let proof = await managerSigner(.manager(command, revision: revision), reason) else {
                    return showToast(.error, "Manager confirmation failed. Check Touch ID and the Studio approval key.")
                }
                send(proof)
            }
        } else {
            showToast(.error, Self.grantNeedsAuthentication)
        }
    }

    /// Authentication can outlive the review. Only pause and stop may cross
    /// a revision change, matching the Studio's emergency controls.
    private func sendManagerChange(_ command: ManagerCommand, revision: UUID, proof: PresenceProof?, didSend: () -> Void) {
        guard managerState?.revision == revision || [.pause, .stop].contains(command) else {
            return showToast(.error, "Manager changed. Check the latest state before trying again.")
        }
        if case .update(let scope, let only, let digest) = command, !digest.hasPrefix("all:"),
           ManagerUpdates(scope, from: suggestions.items, only: only)?.id != digest {
            return showToast(.error, "The update list changed. Review the updates again.")
        }
        if sendAssistant(.manageSupervisor(command, revision: revision, proof: proof)) { didSend() }
    }

    func prepareUpdates(_ scope: UpdateSelection, only: String? = nil) {
        guard let state = managerState, state.mode == .active, state.authority(.updates) != .forbidden else {
            showToast(.error, "Enable Supervisor Manager and allow updates first.")
            return
        }
        guard let preview = ManagerUpdates(scope, from: suggestions.items, only: only) else {
            showToast(.error, "No matching updates in the current suggestions.")
            return
        }
        guard preview.items.allSatisfy({ SuggestionRowModel($0).command != nil }) else {
            return showToast(.error, "A package command cannot be shown exactly. Review the updates individually.")
        }
        managerPreview = ManagerPreview(reviewID: UUID(), batch: preview, only: only, revision: state.revision)
    }

    /// Only a live answer to the initiating panel can raise a review. Restored
    /// history, another laptop's messages and plain model text cannot do so.
    func receiveStudioReview(_ message: ThreadMessage) {
        guard message.isGlobal, message.role == .supervisor,
              supervisorPanel.isAwaitingReply,
              managerPreview == nil, managerRequest == nil else { return }
        if let action = message.sessionReview {
            guard managerState?.mode == .active, managerState?.revision == action.revision else {
                return showToast(.error, "Manager changed. Ask Alfred to check the session again.")
            }
            managerRequest = ManagerRequest(revision: action.revision, command: .session(action), summary: message.body)
            return
        }
        guard let review = message.updateReview else { return }
        guard let state = managerState, state.mode == .active, state.revision == review.revision,
              state.authority(.updates) != .forbidden, state.updateClaim == nil,
              let batch = ManagerUpdates(review.selection, from: review.items, allPages: true),
              batch.items == review.items, batch.items.allSatisfy({ SuggestionRowModel($0).command != nil }) else {
            return showToast(.error, "The Studio or the update list changed. Ask Alfred to review the updates again.")
        }
        let visible = ManagerUpdates(review.selection, from: suggestions.items)?.id
        managerPreview = ManagerPreview(reviewID: message.id, batch: batch, only: nil, revision: review.revision,
                                        report: message.body, visibleID: visible)
    }
}

struct ManagerPreview: Identifiable {
    /// Two reviews may share a package digest. Only the open one can act.
    let reviewID: UUID
    let batch: ManagerUpdates
    let only: String?
    let revision: UUID
    var report: String?
    var visibleID: String?
    var id: String { batch.id }

    func matches(_ rows: [Suggestion]) -> Bool {
        ManagerUpdates(batch.selection, from: rows, only: only)?.id == (batch.allPages ? visibleID : id)
    }
}

struct ManagerRequest: Identifiable {
    let id: UUID
    let revision: UUID
    let command: ManagerCommand
    let summary: String

    /// Reopening even the same command must invalidate the previous sheet.
    init(revision: UUID, command: ManagerCommand, summary: String) {
        id = UUID()
        self.revision = revision
        self.command = command
        self.summary = summary
    }
}
