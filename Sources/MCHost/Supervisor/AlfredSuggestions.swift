import Foundation
import MCProtocol

enum AlfredSuggestions: Equatable {
    case refresh
    case ideas(String)

    static func match(_ text: String) -> Self? {
        let line = AlfredSessionRequest.line(text).replacing(#/[.!?]+$/#, with: "")
        if line.wholeMatch(of: #/(?i:(?:refresh|generate|create|find|check|scan for|look for|give me|make) (?:my |the |some )?(?:new |fresh |more )?suggestions(?: now| please)?)/#) != nil {
            return .refresh
        }
        if let m = line.wholeMatch(of: #/(?i:(?:suggest improvements|(?:generate|create|find|give me|suggest) (?:new |more |fresh |some )?(?:ideas|suggestions)) for (?:project )?([\p{L}\p{N}_. -]{1,60}))/#) {
            if line.lowercased().contains("suggestions for "), !line.lowercased().contains("suggestions for project "),
               m.1.contains(" ") { return nil }
            return .ideas(String(m.1))
        }
        return nil
    }
}

extension SupervisorService {
    func requestSuggestions(_ request: AlfredSuggestions, client: ClientOutbox?, remote: Bool) async -> String {
        switch request {
        case .refresh:
            guard let runner = initiative.runner, !runner.checks.isEmpty else {
                return "Suggestion checks are unavailable on this Studio."
            }
            guard !initiative.ticking, updating == nil else {
                return "A check or package update is already running. I’ll keep Suggestions current."
            }
            initiative.ticking = true
            guard initiativeLoop.startRefresh({ [weak self] in await self?.refreshSuggestions(runner) }) else {
                initiative.ticking = false
                return "Suggestion checks are shutting down."
            }
            return "I’m refreshing \(runner.checks.count) Studio checks. Suggestions will update as results arrive. No packages will be installed by this check."
        case .ideas(let name):
            guard let listed = await projects(),
                  let state = try? ManagerJournal(store: sessions).read() else { return "I couldn’t read the Studio projects." }
            let excluded = AlfredProjects.exclusions(state)
            let matches = listed.filter {
                $0.name.caseInsensitiveCompare(name) == .orderedSame && AlfredProjects.visible($0.path, excluding: excluded)
                    && AlfredProjects.folder($0.path, name: $0.name) != "[withheld]"
            }
            guard matches.count == 1, let project = matches.first else {
                return "Please name one project from “Show my projects”."
            }
            let admission = remote ? state.inventory?.resources.first(where: { $0.path == project.path }) : nil
            let blocked = "This project needs active management and provider access before I can generate ideas from Telegram."
            if remote && admission == nil { return blocked }
            if let reason = await refusal(path: project.path, origin: .onDemand) { return "I couldn’t start the project review. " + reason }
            if let admission, !stillAdmitted(admission) { return blocked }
            let replies = launch(.ideas, project: project, origin: .onDemand, client: client, remoteAdmission: admission)
            if case .error(let reason) = replies.first { return "I couldn’t start the project review. " + reason }
            return "I’m looking for improvements in \(project.name). New ideas will appear in Suggestions."
        }
    }

    func stillAdmitted(_ admission: StudioResource) -> Bool {
        guard let state = try? ManagerJournal(store: sessions).read(), state.mode == .active,
              AlfredProjects.visible(admission.path, excluding: AlfredProjects.exclusions(state)),
              let current = state.inventory?.resources.first(where: { $0.id == admission.id }),
              current.path == admission.path, current.identity == admission.identity,
              current.providerSince == admission.providerSince else { return false }
        return InventoryScanner(home: home).allows(current, provider: true)
    }

    private func refreshSuggestions(_ runner: InitiativeRunner) async {
        defer { initiative.ticking = false }
        for check in runner.checks {
            guard !Task.isCancelled, updating == nil else { return }
            guard let result = await runner.refresh(check, now: clock()) else { continue }
            initiative.schedule.ran(check.id, at: result.at, failed: result.failed)
            do { try InitiativeRuns.save(initiative.schedule.lastRuns, to: sessions) }
            catch { log("initiative: could not persist the requested check schedule") }
            pushChangedFeeds()
        }
    }
}
