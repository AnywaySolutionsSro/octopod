import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite struct ReleaseSupervisorContextTests {
    private let now = TestCalendar.date(2026, 12, 1)

    private func session(_ id: String, folder: String) -> SessionInfo {
        SessionInfo(id: id, name: "private-name", projectPath: "/fixture/" + folder, status: .idle,
                    lastActivity: now, task: "private-task", title: "private-title")
    }

    @Test func newestActivityWinsOutsideThePreviousSelection() {
        let recent = SessionInfo(id: "z", name: "test", projectPath: "/fixture/Recent", status: .idle,
                                 lastActivity: now.addingTimeInterval(1), task: nil)
        let context = AlfredAppContext(capturedAt: now, manager: nil, projects: nil,
                                       sessions: [session("a", folder: "Earlier"), recent],
                                       pending: nil, feed: nil, vitals: nil, checking: false, updating: false)
        let text = context.projection(isolated: false, previousRows: [])
        #expect(text.contains("folder 1 Recent"))
        #expect(text.contains("folder 2 Earlier"))
    }

    @Test func previousRowsPrecedeTiedNewSessionsEvenWhenManagerDataIsUnavailable() {
        let sessions = ["d", "c", "b", "a"].map { session($0, folder: "Demo-" + $0) }
        let context = AlfredAppContext(capturedAt: now, manager: nil, projects: nil, sessions: sessions,
                                       pending: nil, feed: nil, vitals: nil, checking: true, updating: true)
        let text = context.projection(isolated: false, previousRows: ["d", "c"])
        #expect(text.contains("pending decisions unknown"))
        #expect(text.contains("Suggestions unavailable"))
        #expect(text.contains("Suggestion checks running · package installer busy"))
        #expect(text.contains("Previous row 1 · folder 1 Demo-d"))
        #expect(text.contains("Previous row 2 · folder 2 Demo-c"))
        #expect(text.contains("folder 3 Demo-a"))
        #expect(text.contains("folder 4 Demo-b"))
        #expect(text.hasSuffix(" · unknown"))
        #expect(!text.contains("private-"))
    }

    @Test func projectionCountsActiveAssignmentsAndFitsWholeMultibyteRows() {
        var manager = ManagerState()
        manager.mode = .active
        manager.rules["updates"] = .notify
        manager.routineUpdates = true
        manager.jobs = [ManagerAssignment.Phase.running, .ownerHold, .complete, .queued].map { phase in
            var job = ManagerAssignment(project: "/fixture/demo", objective: "private-objective", agent: .codex)
            job.phase = phase
            return job
        }
        let folder = String(repeating: "界", count: 60)
        let sessions = (1...24).map { session(String($0), folder: folder) }
        let context = AlfredAppContext(capturedAt: now, manager: manager, projects: [], sessions: sessions,
                                       pending: 0, feed: nil, vitals: nil, checking: false, updating: false)
        let text = context.projection(isolated: false)
        #expect(text.contains("assignments in progress 2"))
        #expect(text.contains("automatic maintenance on"))
        #expect(!text.contains("private-"))
        let rows = text.split(separator: "\n").filter { $0.hasPrefix("folder ") }
        #expect(!rows.isEmpty && rows.count < sessions.count)
        #expect(rows.allSatisfy { $0.contains(folder) && $0.hasSuffix(" · manual") })
        #expect(text.contains("Open session rows \(rows.count) of 24"))
        #expect(text.utf8.count <= 4096)
    }

    @Test func aSensitiveFolderWithholdsTheSessionNameAndTitleToo() {
        let target = AlfredProjects.sessionTarget(session("s1", folder: "credential-store/checkout"))
        #expect(target == "[withheld] · [withheld] · claude · s1")
    }

    @Test func providerOffersExcludeApprovalsAndControlChanges() throws {
        for text in ["Approve request in demo", "Manage demo", "Restart demo", "Status of demo"] {
            let request = try #require(AlfredSessionRequest.parse(text))
            #expect(!request.action.allowsProviderOffer)
            #expect(AlfredSessionRequest.offer(in: text, from: "Check demo") == nil)
        }
        #expect(AlfredSessionRequest.offer(in: "Interrupt demo", from: "Please stop demo") == "Interrupt demo")
    }

    @Test func packageCountsDistinguishToolsAndIncludeTheIdeaTail() {
        #expect(AlfredStudioRequest.match("Review pnpm packages")?.family == .pnpm)
        #expect(AlfredStudioRequest.match("Show pip updates")?.family == .pip)
        let item = SuggestionToolTests.item(.pnpmGlobal, "Update tool")
        #expect(SupervisorService.studioCounts([item], ideas: 0) == "1 suggestion · 1 pnpm")
        #expect(SupervisorService.studioCounts([], ideas: 1) == "1 suggestion · 1 project idea")
        #expect(SupervisorService.studioCounts([item], ideas: 52) == "53 suggestions · 1 pnpm · 52 project ideas")
    }

    @Test func ambiguousOrHeldReviewsNeverOfferAnUpdateBatch() async throws {
        try await withService { panel in
            let fact = SuggestionFact(kind: .pipUser, subject: "formatter", projectPath: nil, title: "Update formatter",
                                      detail: "", urgency: .info, facts: "/Users/fixture/private", action: .none)
            try SuggestionStore(store: panel.store).post(fact, now: panel.clock.now)
            var state = ManagerState()
            state.mode = .active
            let request = try #require(AlfredStudioRequest.match("Show my suggestions and update them"))
            #expect(request.family == nil && request.review)
            let report = try await panel.service.studioReport(request, manager: state)
            #expect(report.text.contains("Which updates should I review?"))
            #expect(report.text.contains("[withheld]") && !report.text.contains("/Users/"))
            #expect(report.batch == nil)

            state.updateClaim = ManagerUpdateClaim(batch: "interrupted", authority: .ask, selection: .pip,
                                                   item: UpdateRunnerTests.suggestion(fact))
            let held = try await panel.service.studioReport(.init(family: .pip, review: true), manager: state)
            #expect(held.text.contains("An update is on hold"))
            #expect(held.batch == nil)
            #expect(panel.http.requests.isEmpty)
        }
    }

    @Test func invalidHealthEndpointFailsBeforeTransport() async {
        let target = DeploymentTarget(repository: "sample/site", environment: .staging, tag: "v1",
                                      deploy: "ship.yml", recover: "restore.yml", healthHost: "[broken")
        let api = GitHubDeployment(target: target, key: "fixture") { _ in
            Issue.record("An invalid endpoint reached the transport")
            throw URLError(.badURL)
        }
        await #expect(throws: DeploymentState.Problem.unavailable) { _ = try await api.health() }
    }
}
