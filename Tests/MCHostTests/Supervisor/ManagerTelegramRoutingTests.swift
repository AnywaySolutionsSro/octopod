import Foundation
import MCProtocol
import Testing
@testable import MCHost

extension EngineHarness {
    func telegramDeferred(_ question: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        guard case .deferred = await engine.handleTelegram(.chat(question)) else {
            Issue.record("Expected only the asynchronous reply", sourceLocation: sourceLocation)
            throw CancellationError()
        }
    }

    func telegramText(_ command: TelegramCommand, sourceLocation: SourceLocation = #_sourceLocation) async throws -> String {
        guard case .text(let text) = await engine.handleTelegram(command) else {
            Issue.record("Expected a text reply, received an action", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        return text
    }

    /// Check the owner-visible details before returning the opaque card for confirmation.
    func telegramCard(_ command: String, showing details: [String],
                      sourceLocation: SourceLocation = #_sourceLocation) async throws -> TelegramCommand {
        guard case .preview(let label, let ticket) = await engine.handleTelegram(.chat(command)) else {
            Issue.record("Expected a preview for \(command)", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        for detail in details {
            #expect(label.contains(detail), sourceLocation: sourceLocation)
        }
        return .confirm(ticket)
    }

    func prepareTelegramProject() throws {
        try makeFolder("projects/demo/.git/objects")
        try Data().write(to: URL(fileURLWithPath: projectPath + "/.git/HEAD"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct ManagerTelegramRoutingTests {
    @Test(arguments: ["/approve", "/deny"])
    func newlyRestrictedDecisionCannotBePreviewedOrSettled(verb: String) async throws {
        try await withHarness { host in
            let (answer, row) = try await pendingRequest(host)
            defer { answer.cancel() }
            let command = "\(verb) \(row.id)"
            let card = try await host.telegramCard(command, showing: [row.detail])
            await host.engine.handle(.notice(.warning(CodexSession.untrustedFolderWarning)), from: row.sessionId)
            try #require(await host.engine.flaggedSession(row.sessionId)?.restriction == .untrustedFolder)
            #expect(try await !host.telegramText(.pending).contains(row.id.uuidString))
            #expect(try await host.telegramText(card) == ManagerIssue.ineligible.rawValue)
            #expect(try host.decision(row.id)?.status == .pending)
            #expect(host.agents.agent(of: row.sessionId)?.calls.answers.isEmpty == true)
            #expect(try await host.telegramText(.chat(command)) == ManagerIssue.ineligible.rawValue)
        }
    }

    @Test func localQuestionsUseFreshSessionMetadataWithoutProjectAdmissions() async throws {
        try await withHarness { host in
            try host.addSession()
            try host.addSession(id: "s-2", status: .waitingOnMe)
            try host.addSession(id: "s-3", status: .idle)
            for question in ["Can you tell me which projects I have In Octopod active?", "Which projects are open?",
                             "What are my active projects?", "What sessions are active in Octopod?",
                             "List active sessions", "What’s running right now?", "What's running in Octopod?"] {
                let report = try await host.telegramText(.chat(question))
                #expect(report.contains("demo") && !report.contains(host.projectPath), "\(question)")
                #expect(report.contains("working") && report.contains("waiting") && report.contains("idle"))
            }
            #expect(try await host.telegramText(.chat("/projects")).contains("Provider-approved assignment IDs · none"))
            try host.addSession(status: .done)
            try host.addSession(id: "s-2", status: .errored)
            try host.addSession(id: "s-3", status: .interrupted)
            #expect(try await host.telegramText(.chat("What is running?")).contains("No open sessions"))
            for mixed in ["What is running and stop it?", "Show my active projects then assign work",
                          "Which projects are active? /stop", "Explain how active sessions work",
                          "What projects should I start?", "How do I change ownership and run tests?"] {
                #expect(try await host.telegramText(.chat(mixed)) == ManagerIssue.unavailable.rawValue)
            }
        }
    }

    @Test func localOwnershipHelpExplainsAutomaticManagementWithoutChangingIt() async throws {
        try await withHarness { host in
            let state = try await host.engine.manage(.enable, revision: ManagerState().revision)
            for question in ["how can I change ownership of the session to Alfred?",
                             "How do I change session ownership?", "Who manages my sessions?",
                             "How can I transfer a session to Alfred?"] {
                let answer = try await host.telegramText(.chat(question))
                for detail in ["automatic", "/sessions", "/transfer sessionID manual|assisted|managed", "structured", "Plan", "Rules"] {
                    #expect(answer.contains(detail), "\(question) / \(detail)")
                }
            }
            #expect(try ManagerJournal(store: host.store).read() == state)
        }
    }

    @Test func localActivityOmitsExcludedPathsAndSensitiveMetadataAndBoundsLongLists() async throws {
        try await withHarness { host in
            var excluded = StudioResource(path: "/fixture/hidden", identity: "fixture", evidence: [],
                                          repository: true, lastSeen: host.clock.now)
            excluded.status = .excluded
            try ManagerJournal(store: host.store).edit(expected: nil, event: "Excluded", at: host.clock.now) {
                var inventory = StudioInventory()
                inventory.resources = [excluded]
                $0.inventory = inventory
                $0.mode = .active
            }
            for (index, label) in ["hidden", "hidden/child", "unsafe\u{202e}name", "credential-store",
                                   "my.env", "sunrise", "ended"].enumerated() {
                try host.store.upsert(SessionInfo(
                    id: "s-\(index)", name: ".env-private-name", projectPath: "/fixture/" + label,
                    status: label == "ended" ? .done : .working, lastActivity: host.clock.now,
                    task: "private-task", title: "private-title", drive: .structured))
            }
            for question in ["What projects do I have open?", "What sessions are running?", "/sessions"] {
                let report = try await host.telegramText(.chat(question))
                #expect(report.contains("sunrise") && TelegramJournal.safe(report))
                for forbidden in ["fixture", "hidden", "child", "unsafe", "credential", "my.env", "private-",
                                  "ended", "s-0", "s-1", "s-6"] {
                    #expect(!report.contains(forbidden))
                }
                if question == "/sessions" { #expect(report.contains("s-5") && report.contains("managed")) }
            }
            for i in 0..<90 {
                try host.store.upsert(SessionInfo(
                    id: "worker-\(i)", name: "test", projectPath: "/fixture/long-public-project-name-\(i)",
                    status: .idle, lastActivity: host.clock.now, task: nil))
            }
            for question in ["Show me my open projects", "/sessions"] {
                let report = try await host.telegramText(.chat(question))
                #expect(TelegramJournal.safe(report) && report.contains("more"))
            }
        }
    }

    @Test func sessionListKeepsSafeNamesAndFullIDsAndFitsOneMessage() async throws {
        try await withHarness { host in
            let path = "/fixture/" + String(repeating: "demo-", count: 11)
            for i in 0..<38 {
                let id = String(format: "AABB%04d-1111-2222-3333-444444444444", i)
                try host.store.upsert(SessionInfo(
                    id: id, name: "session-for-release-\(i)", projectPath: path, status: .idle,
                    lastActivity: host.clock.now.addingTimeInterval(Double(i)), task: nil))
            }
            let report = try await host.telegramText(.chat("/sessions"))
            #expect(report.contains("session-for-release-37"))
            #expect(report.contains("AABB0037-1111-2222-3333-444444444444"))
            #expect(report.contains("more") && report.utf16.count < 3800 && TelegramJournal.safe(report))
        }
    }

    @Test func mixedQuestionsUseIsolatedChatWithoutLeakingLiveMetadata() async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            await host.engine.setManagerNotifier { _ in }
            try ManagerJournal(store: host.store).edit(expected: nil, event: "Excluded", at: host.clock.now) {
                var inventory = StudioInventory()
                var hidden = StudioResource(path: "/fixture/hidden", identity: "fixture", evidence: [],
                                            repository: true, lastSeen: host.clock.now)
                hidden.status = .excluded
                inventory.resources = [hidden]
                $0.inventory = inventory
            }
            try host.store.upsert(SessionInfo(
                id: "local-id", name: "local-name", projectPath: "/fixture/lighthouse",
                status: .working, lastActivity: host.clock.now, task: "local-task"))
            #expect(try await host.telegramText(.chat("What's running?")).contains("lighthouse"))
            #expect(service.http.requests.isEmpty)
            service.http.enqueue(.reply(Responses.text("Check /sessions.")))
            try await host.telegramDeferred("Which projects are active and how do I test them?")
            await service.service.waitForRuns()
            let request = try #require(service.http.requests.first?.text)
            #expect(request.contains("/sessions") && request.contains("/projects") && request.contains("/inventory"))
            #expect(!request.contains("lighthouse") && !request.contains("local-") && !request.contains("What's running?"))
            #expect(service.http.requests.count == 1)
        }
    }

    @Test func jobDetailsIncludeArchivedPrerequisitesAndReviewEvidence() async throws {
        try await withHarness { host in
            let archived = UUID()
            let half = String(repeating: "a", count: 20)
            let objective = "e" + String(repeating: "\u{301}", count: 81)
            var job = ManagerAssignment(project: host.projectPath, objective: objective, agent: .claude)
            job.prerequisites = [archived]
            job.reason = "Review held"
            job.worker = "worker"
            job.reviewer = "reviewer"
            job.candidate = half + half
            job.attempt = 1
            job.phase = .ownerHold
            let next = ManagerAssignment(project: host.projectPath, objective: "Check docs", agent: .codex)
            try ManagerJournal(store: host.store).edit(expected: nil, event: "Held", at: host.clock.now) {
                $0.mode = .active
                $0.jobs = [job, next]
            }
            let report = try await host.telegramText(.status)
            #expect(report.contains(String(job.id.uuidString.prefix(8))) && !report.contains(objective))
            let detail = try await host.telegramText(.chat("/job \(job.id)"))
            for value in ["Review held", "After \(archived.uuidString.prefix(8)) · archived",
                          "Worker worker · corrections 1/2", "Reviewer reviewer", "Local candidate \(half) \(half)"] {
                #expect(detail.contains(value))
            }
            #expect(try await host.telegramText(.chat("/job \(next.id)")).hasSuffix(next.objective))
            _ = try await host.telegramCard("/continue \(next.id)", showing: [next.objective, next.id.uuidString])
        }
    }

    @Test func projectQuestionsRequireACompleteInstructionAndAdmittedTarget() async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            #expect(try await host.telegramText(.chat("/askproject demo ready?")) == ManagerIssue.unavailable.rawValue)
            await host.engine.setManagerNotifier { _ in }
            #expect(try await host.telegramText(.chat("/askproject demo")) == ManagerIssue.unavailable.rawValue)
            #expect(try await host.telegramText(.chat("/askproject demo ready?")) == ManagerIssue.invalid.rawValue)
            #expect(try await host.telegramText(.chat("/health detail")) == ManagerIssue.invalid.rawValue)
            #expect(try await host.telegramText(.chat("  ")) == "empty message")
            #expect(service.http.requests.isEmpty)
            try host.store.rawDatabase.execute("UPDATE manager_state SET body='broken'")
            #expect(try await host.telegramText(.status) == HostErrorText.storeFailure)
        }
    }

    @Test func competingDenialIsReportedAndApprovalIsNeverSent() async throws {
        try await withHarness { host in
            let (answer, row) = try await pendingRequest(host)
            defer { answer.cancel() }
            let card = try await host.telegramCard("/approve \(row.id)", showing: [row.detail])
            // Model another writer settling the request just before the approval lands.
            try host.store.rawDatabase.execute("""
                CREATE TRIGGER competing_denial BEFORE UPDATE OF status ON decisions WHEN NEW.status = 'allowed'
                BEGIN
                    UPDATE decisions SET status = 'denied', decided_by = NEW.decided_by, decided_at = NEW.decided_at
                    WHERE id = NEW.id;
                    SELECT RAISE(IGNORE);
                END
                """)
            #expect(try await host.telegramText(card) == "Decision \(row.id) · denied")
            #expect(try host.decision(row.id)?.status == .denied)
            #expect(host.agents.agent(of: row.sessionId)?.calls.answers.isEmpty == true)
        }
    }

    @Test func pruningDuringDeliveryCannotReportAnInventedOutcome() async throws {
        try await withHarness { host in
            let (answer, row) = try await pendingRequest(host)
            defer { answer.cancel() }
            let stub = try #require(host.agents.agent(of: row.sessionId))
            stub.holdsAnswers = true
            defer { stub.releaseAnswer() }
            let card = try await host.telegramCard("/deny \(row.id)", showing: [row.detail])
            let delivery = Task { try await host.telegramText(card) }
            try #require(await eventually { stub.isAnswering })
            #expect(try host.store.pruneDecisions(resolvedBefore: host.clock.now.addingTimeInterval(1)) == 1)
            stub.releaseAnswer()
            #expect(try await delivery.value == "Decision \(row.id) · unavailable")
            #expect(await answer.value.verdict == .deny)
        }
    }

    @Test func directHostCommandsWorkWithoutAProviderOrEnrollment() async throws {
        try await withHarness { h in
            let help = try await h.telegramText(.chat("/help"))
            #expect(help.contains("/assign") && help.contains("/approve"))
            #expect(try await h.telegramText(.chat("/start")) == help)
            #expect(try await h.telegramText(.chat("/projects")).contains("demo · 0 open sessions"))
            for verb in ["sessions", "activity", "mcp", "suggestions", "inventory", "memory", "services"] {
                #expect(try await h.telegramText(.chat("/" + verb)) == "Nothing here yet.")
            }
            #expect(try await h.telegramText(.pending) == "No pending decisions.")
            #expect(try await h.telegramText(.chat("/deployment")) == "No deployment target enrolled.")
            #expect(try await h.telegramText(.chat("/policy")).contains("tests · ask"))
            #expect(try await h.telegramText(.chat("/unknown")) == "Unknown command. Use /help.")
            #expect(try await h.telegramText(.chat("do it")) == ManagerIssue.unavailable.rawValue)
            #expect(try await h.telegramText(.chat("What do you suggest?")) == ManagerIssue.unavailable.rawValue)
            #expect(try await h.telegramText(.chat("/updates casks")) == ManagerIssue.unavailable.rawValue)
            #expect(try await h.telegramText(.revoke) == "Standing grants revoked. Manager mode was off when checked afterward.")
            #expect(try await h.telegramText(.stop).contains("stopped or off"))
            await #expect(throws: ManagerIssue.invalid) { try await h.engine.applyTelegramEmergency(.resume) }
            #expect(try ManagerJournal(store: h.store).read() == ManagerState())
        }
    }

    @Test func malformedOrUnsupportedChoicesNeverOfferAnAction() async throws {
        try await withHarness { h in
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            for command in [
                "/checkedupdate", "/revokemcp missing1", "/idea short claude", "/idea 12345678 unknown",
                "/approve broken", "/list", "/assign demo unknown task", "/assign missing codex task",
                "/cancel short", "/transfer missing manual",
                "/inspectdeploy invalid", "/inspectdeploy a/b staging v1 one.yml two.yml localhost",
                "/deploy too short", "/recover", "/inspectservice tiny app db", "/inspectservice missing1 app db",
                "/service tiny refresh", "/service missing1 start", "/admit missing1",
                "/forget 0", "/schedule tonight 8", "/limit many", "/policy bogus ask", "/policy tests ask missing"
            ] {
                #expect(try await h.telegramText(.chat(command)) == ManagerIssue.invalid.rawValue, "\(command)")
            }
            #expect(try await h.telegramText(.chat("/idea 12345678 claude")) == ManagerIssue.stale.rawValue)
            #expect(try await h.telegramText(.chat("/send absent test")) == ManagerIssue.ineligible.rawValue)
            #expect(try await h.telegramText(.confirm("bad callback")) == ManagerIssue.stale.rawValue)
            #expect(try await h.telegramText(.confirm(Data("{}".utf8).base64EncodedString())) == ManagerIssue.stale.rawValue)
            for text in ["private\u{202E}name", String(repeating: "long ", count: 760)] {
                #expect(try await h.telegramText(.chat("/remember " + text)).contains("Cannot show the complete preview safely"))
            }
            #expect(try ManagerJournal(store: h.store).read() == active)
        }
    }

    @Test func memoryAuthorityAndNumericControlsApplyOnlyToThePreviewedState() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            #expect(try await h.telegramText(.chat("less sarcasm")) == "Remembered · Voice: plain")
            let ask = try await h.telegramCard("/policy learn ask", showing: ["learn", "all projects", "to ask"])
            _ = try await h.telegramText(ask)
            let remember = try await h.telegramCard("I prefer short reports", showing: ["Remember this?", "short reports"])
            #expect(try journal.read().learned == ["Voice: plain"])
            _ = try await h.telegramText(remember)
            let memory = try await h.telegramText(.chat("/memory"))
            #expect(memory.contains("1. Voice: plain") && memory.contains("2. ") && memory.contains("short reports"))
            let old = try await h.telegramCard("/forget 1", showing: ["Voice: plain"])
            let reset = try await h.telegramCard("/resetvoice", showing: ["keep all other agreements"])
            _ = try await h.telegramText(reset)
            #expect(try await h.telegramText(old) == ManagerIssue.stale.rawValue)
            let forget = try await h.telegramCard("/forget 1", showing: ["short reports"])
            _ = try await h.telegramText(forget)
            let limit = try await h.telegramCard("/limit 6", showing: ["from 3 to 6"])
            _ = try await h.telegramText(limit)
            let schedule = try await h.telegramCard("/schedule 7 19", showing: ["7:00 and 19:00"])
            _ = try await h.telegramText(schedule)
            let saved = try journal.read()
            #expect(saved.learned.isEmpty && saved.workerLimit == 6)
            #expect(saved.morning == 7 && saved.evening == 19)
            #expect(try await h.telegramText(.chat("/activity")).contains("Briefing hours changed"))
        }
    }

    @Test func memoryPagesKeepNumbersAndRejectEditsWhenScopeEvidenceIsLost() async throws {
        try await withHarness { host in
            try host.prepareTelegramProject()
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            var state = try await host.admitManagerFixture()
            let journal = ManagerJournal(store: host.store)
            for entry in ["Use short titles", "Review weekly", "Keep change logs", "Report errors first"] {
                state = try await host.engine.manage(.remember(entry), revision: state.revision)
            }
            let scoped = try await host.telegramCard("/rememberfor demo Run local checks", showing: ["demo", "Run local checks"])
            _ = try await host.telegramText(scoped)
            let pin = try await host.telegramCard("/pin 2", showing: ["Review weekly"])
            _ = try await host.telegramText(pin)
            let first = try await host.telegramText(.chat("/memory"))
            #expect(first.contains("2. Review weekly") && first.contains(" · pinned"))
            #expect(first.hasSuffix("Next · /memory 2") && !first.contains("Run local checks"))
            let second = try await host.telegramText(.chat("/memory 2"))
            #expect(second.contains("5. Run local checks") && second.contains("demo"))
            let pinned = try journal.read()
            for bad in ["/memory 0", "/memory 3", "/rememberfor demo", "/pin 6", "/pin 2 extra", "/correct 1"] {
                #expect(try await host.telegramText(.chat(bad)) == ManagerIssue.invalid.rawValue)
            }
            #expect(try journal.read() == pinned)
            // An older encoder can drop optional metadata. Project receipts
            // cannot be reconstructed as global agreements.
            try journal.edit(expected: pinned.revision, event: "Legacy fixture", at: host.clock.now) {
                $0.memoryDetails = nil
            }
            #expect(try await host.telegramText(.chat("/memory 2")) == "5. Run local checks\nScope unavailable")
            #expect(try await host.telegramText(.chat("/pin 5")) == ManagerIssue.stale.rawValue)
        }
    }

    @Test func inventoryAdmissionBindsTheProjectAndCannotOverrideAGlobalBan() async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            let journal = ManagerJournal(store: h.store)
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.telegramCard("/scan", showing: ["development roots"])
            let scanned = try await h.engine.manage(.inventory(.scanFolder(h.projectPath)), revision: active.revision)
            let resource = try #require(scanned.inventory?.resources.first)
            let id = resource.id.uuidString.prefix(8).lowercased()
            #expect(try await h.telegramText(.chat("/inventory")).contains("Observed · demo"))
            let observed = try await h.telegramText(.chat("/projects"))
            #expect(observed.contains("demo") && observed.contains("Provider-approved assignment IDs · none"))
            let admission = try await h.telegramCard("/admit " + id, showing: ["provider access", h.projectPath, resource.id.uuidString])
            #expect(try journal.read() == scanned)
            _ = try await h.telegramText(admission)
            let projects = try await h.telegramText(.chat("/projects"))
            #expect(projects.contains("Studio projects") && projects.contains("Provider-approved assignment IDs · 1"))
            let idLine = try #require(projects.split(separator: "\n").first { $0.hasSuffix(" · demo") })
            let project = idLine.prefix(12)
            #expect(project.count == 12 && project.allSatisfy { $0.isHexDigit })
            #expect(try await h.telegramText(.chat("/policy updates notify \(project)")) == ManagerIssue.invalid.rawValue)
            _ = try await h.telegramCard("/assign \(project) codex Add tests", showing: [h.projectPath, "codex", "Add tests"])
            let duplicate = "/list\ndemo codex Add tests\n\(project) codex Add tests"
            #expect(try await h.telegramText(.chat(duplicate)) == ManagerIssue.invalid.rawValue)
            let ban = try await h.telegramCard("/policy tests forbidden", showing: ["all projects", "to forbidden"])
            _ = try await h.telegramText(ban)
            let local = try await h.telegramCard("/policy tests notify \(project)", showing: [h.projectPath, "Test runners execute project code"])
            #expect(try await h.telegramText(local) == ManagerIssue.restricted.rawValue)
            for action in ["exclude", "include", "forgetproject"] {
                let card = try await h.telegramCard("/\(action) \(id)", showing: [action, resource.id.uuidString])
                _ = try await h.telegramText(card)
                let report = try await h.telegramText(.chat("/projects"))
                #expect(report.contains("Provider-approved assignment IDs · none") && !report.contains(project))
                #expect(report.contains("demo") == (action != "exclude"))
            }
            #expect(try journal.read().inventory?.resources.isEmpty == true)
            #expect(try journal.read().jobs.isEmpty)
        }
    }

    @Test func ownerControlNeedsNoAdmissionAndRechecksActivityAndOwnershipBeforeSending() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let id = try await h.start()
            let stub = try #require(h.agents.agent(of: id))
            let send = "/send \(id) Check the logs"
            let first = try await h.telegramCard("Tell demo to check the branch", showing: [id, "check the branch"])
            #expect(try await h.telegramText(first) == "Sent to \(id).")
            #expect(try ManagerJournal(store: h.store).read().inventory == nil)
            _ = await h.engine.setStatus(of: id, to: .idle)
            try h.prepareTelegramProject()
            _ = try await h.admitManagerFixture()
            #expect(try await h.telegramText(.chat("/sessions")).contains("idle · managed"))
            let exception = try await h.telegramCard("/transfer \(id) assisted", showing: [id, "from managed to assisted"])
            _ = try await h.telegramText(exception)
            let transfer = try await h.telegramCard("/transfer \(id) managed", showing: [id, "from assisted to managed"])
            _ = try await h.telegramText(transfer)
            #expect(try await h.telegramText(.chat("/sessions")).contains("idle · managed"))
            #expect(try await h.telegramText(.chat("/interrupt \(id)")).contains("idle"))
            let stale = try await h.telegramCard(send, showing: [id, "Check the logs"])
            _ = await h.engine.setStatus(of: id, to: .working)
            #expect(try await h.telegramText(stale) == ManagerIssue.stale.rawValue)
            let busy = try await h.telegramCard(send, showing: [id, "working"])
            _ = await h.engine.setStatus(of: id, to: .idle)
            #expect(try await h.telegramText(busy) == ManagerIssue.stale.rawValue)
            #expect(stub.calls.sends == ["check the branch"] && stub.calls.interrupts == 0)
            let current = try await h.telegramCard(send, showing: ["Session stays managed"])
            #expect(try await h.telegramText(current) == "Sent to \(id).")
            #expect(try await h.telegramText(current) == ManagerIssue.stale.rawValue)
            #expect(stub.calls.sends == ["check the branch", "Check the logs"])
            #expect(try ManagerJournal(store: h.store).read().owners[id] == .managed)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "fixture", at: .now) {
                var job = ManagerAssignment(project: h.projectPath, objective: "Check", agent: .claude)
                job.worker = id
                job.phase = .running
                $0.jobs = [job]
            }
            let interrupt = try await h.telegramCard("/interrupt \(id)", showing: [id, "Assignment stays on hold"])
            #expect(try await h.telegramText(interrupt) == "Interrupt requested.")
            #expect(stub.calls.interrupts == 1)
            #expect(try journal.read().jobs.first?.phase == .ownerHold)
        }
    }

    @Test func deliveryFailureIsReportedWithoutRetry() async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.admitManagerFixture()
            let id = try await h.start()
            let stub = try #require(h.agents.agent(of: id))
            stub.sendFailure = .notRunning
            let card = try await h.telegramCard("/send \(id) Check this", showing: ["Check this"])
            #expect(try await h.telegramText(card).contains("Delivery uncertain"))
            #expect(stub.calls.sends.isEmpty)
        }
    }

    @Test func pendingDecisionRequiresAnUnchangedRequestAndAnExplicitVerdict() async throws {
        try await withHarness { h in
            let (answer, row) = try await pendingRequest(h)
            defer { answer.cancel() }
            let listing = try await h.telegramText(.pending)
            #expect(listing.contains(row.id.uuidString) && listing.contains(row.sessionId))
            #expect(!listing.contains(row.detail))
            let deny = "/deny \(row.id)"
            let card = try await h.telegramCard(deny, showing: ["Deny", row.detail, row.sessionId])
            let session = try #require(try h.session(row.sessionId))
            h.clock.advance(by: 1)
            try h.store.upsert(session.with(status: .waitingOnMe, lastActivity: h.clock.now))
            #expect(try await h.telegramText(card) == ManagerIssue.stale.rawValue)
            #expect(try h.decision(row.id)?.status == .pending)
            let updated = try await h.telegramCard(deny, showing: [row.id.uuidString, "Deny?"])
            #expect(try await h.telegramText(updated).contains("denied"))
            #expect(await answer.value.verdict == .deny)
            #expect(try await h.telegramText(updated) == ManagerIssue.ineligible.rawValue)
        }
    }

    @Test func lostDeliveryRequiresAFreshDecision() async throws {
        try await withHarness { h in
            let (answer, row) = try await pendingRequest(h)
            defer { answer.cancel() }
            let stub = try #require(h.agents.agent(of: row.sessionId))
            stub.answerFailure = .timedOut("write")
            let card = try await h.telegramCard("/approve \(row.id)", showing: [row.detail])
            #expect(try await h.telegramText(card).contains("Check /pending"))
            let retry = try #require(try h.store.pendingDecisions().first)
            #expect(retry.id != row.id && retry.detail == row.detail)
            #expect(try await h.telegramText(card) == ManagerIssue.ineligible.rawValue)
            stub.answerFailure = nil
            let deny = try await h.telegramCard("/deny \(retry.id)", showing: [retry.id.uuidString])
            _ = try await h.telegramText(deny)
            #expect(await answer.value.verdict == .deny)
        }
    }

    @Test func interactivePromptsStayInTheNativeInbox() async throws {
        for request in [Asked.question(), Asked.form(), Asked.plan()] {
            try await withHarness { h in
                let (answer, row) = try await pendingRequest(h, request: request)
                defer { answer.cancel() }
                #expect(try await h.telegramText(.chat("/approve \(row.id)")) == ManagerIssue.ineligible.rawValue)
                #expect(try h.decision(row.id)?.status == .pending)
                _ = await h.engine.interruptSession(row.sessionId)
            }
        }
    }

    @Test func revokingOneClientDoesNotCancelHeldWorkOrApproveItsReview() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let grant = MCPGrant(publicKey: Data(repeating: 1, count: 32), role: .manager, project: h.projectPath,
                                 expires: Int(h.clock.now.timeIntervalSince1970) + 600)
            var job = ManagerAssignment(project: h.projectPath, objective: "Check retry behavior", agent: .claude)
            job.phase = .ownerHold
            let half = String(repeating: "a", count: 20)
            job.candidate = half + half
            let state = try journal.edit(expected: nil, event: "Held for inspection", at: h.clock.now) {
                $0.mode = .active
                $0.jobs = [job]
                $0.mcpClients = [grant]
            }
            let id = String(job.id.uuidString.prefix(8))
            let client = String(grant.id.uuidString.prefix(8))
            #expect(try await h.telegramText(.status).contains("\(id) · ownerHold · \(job.objective)"))
            #expect(try await h.telegramText(.chat("/mcp")).contains("\(client) · manager · \(h.projectPath)"))
            let review = try await h.telegramCard("/continue " + id, showing: [job.objective, half + " " + half])
            let revoke = try await h.telegramCard("/revokemcp " + client, showing: [grant.id.uuidString, grant.project])
            #expect(try journal.read() == state)
            _ = try await h.telegramText(revoke)
            #expect(try await h.telegramText(review) == ManagerIssue.stale.rawValue)
            #expect(try journal.read().jobs == [job])
            #expect(try journal.read().mcpClients == [])
            let cancel = try await h.telegramCard("/cancel " + id, showing: [job.id.uuidString, job.objective])
            _ = try await h.telegramText(cancel)
            #expect(try journal.read().jobs.first?.phase == .cancelled)
        }
    }

    @Test func unknownServiceStatusStillAllowsRefreshOrForgetting() async throws {
        try await withHarness { h in
            let journal = ManagerJournal(store: h.store)
            let row = DevelopmentService(project: UUID(), name: "example", service: "db")
            try journal.edit(expected: nil, event: "Unavailable", at: h.clock.now) { $0.services = [row] }
            let id = row.id.uuidString.prefix(8)
            #expect(try await h.telegramText(.chat("/services")) == "\(id) · example/db · unknown")
            for operation in ["enroll", "start", "remove"] {
                #expect(try await h.telegramText(.chat("/service \(id) \(operation)")) == ManagerIssue.invalid.rawValue)
            }
            let refresh = try await h.telegramCard("/service \(id) refresh", showing: ["Refresh status?", row.summary])
            let forget = try await h.telegramCard("/service \(id) forget", showing: ["Forget service?", row.summary])
            #expect(try await h.telegramText(forget) == "Forgot Compose service")
            #expect(try await h.telegramText(refresh) == ManagerIssue.stale.rawValue)
            #expect(try journal.read().services == [])
        }
    }

    @Test func evenDirectOwnerCommandsPreviewAnUnpinnedFormulaBeforeExecuting() async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let fixtures = SuggestionEngineTests()
        try await fixtures.stockFeed(feed)
        let gate = CheckGate()
        defer { gate.release() }
        let runner = UpdateScriptRunner(check: .output(status: 0, stdout: InitiativeFixtures.data("brew-outdated")), gate: gate)
        let service = fixtures.service(feed, runner: runner)
        let h = try EngineHarness(supervisor: service)
        defer { h.cleanup() }
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        _ = try await h.engine.manage(.policy(.updates, .notify, project: nil), revision: active.revision)
        await h.engine.setManagerNotifier { _ in }
        feed.http.enqueue(.reply(Responses.text("I can update the formulae.\n/updates formulae")))
        try await h.telegramDeferred("What do you suggest?")
        await service.waitForRuns()
        _ = try await h.telegramCard("do it", showing: ["ripgrep", "terraform"])
        _ = try await h.telegramCard("update the formulae", showing: ["ripgrep", "terraform"])
        #expect(try await h.telegramText(.chat("/updates formulae unknown")).contains("No matching updates"))
        #expect(try await h.telegramText(.chat("/updates formulae ripgrep terraform")) == ManagerIssue.invalid.rawValue)
        #expect(runner.calls.isEmpty)
        #expect(try !ManagerJournal(store: h.store).read().automaticMaintenance)
        let change = try await h.telegramCard("/policy updates autonomous", showing: ["Dependencies"])
        _ = try await h.telegramText(change)
        let review = try await h.telegramCard("/updates formulae ripgrep", showing: ["ripgrep"])
        #expect(runner.calls.isEmpty)
        _ = try await h.telegramText(review)
        try #require(await eventually { runner.calls.count == 2 })
        let progress = try await h.telegramText(.chat("/activity"))
        #expect(progress.contains("In progress") && progress.contains("ripgrep"))
        #expect(try await h.telegramText(.chat("/checkedupdate")) == ManagerIssue.invalid.rawValue)
        gate.release()
        #expect(await eventually { await h.engine.managerBatch == nil })
        #expect(runner.calls.map(\.args) == [BrewCheck.arguments, BrewCheck.upgrade("ripgrep")])
        #expect(feed.http.requests.count == 1)

        let batch = try #require(await service.updatePreview(.formulae, only: nil))
        let item = try #require(batch.items.first)
        try ManagerJournal(store: h.store).edit(expected: nil, event: "Simulated interruption", at: h.clock.now) {
            $0.updateClaim = ManagerUpdateClaim(batch: batch.id, authority: .notify, selection: .formulae, item: item)
        }
        let report = try await h.telegramText(.chat("/activity"))
        #expect(report.contains("/checkedupdate") && report.contains(item.subject))
    }

    @Test func selectedIdeaNamesTheWorkerAndStillRequiresProjectAdmission() async throws {
        let feed = try ServiceHarness()
        defer { feed.cleanup() }
        let fixtures = SupervisorInitiativeTests()
        let idea = SupervisorInitiativeTests.idea("Add parser tests", project: feed.path)
        try fixtures.insert([idea], into: feed)
        let h = try EngineHarness(supervisor: fixtures.service(feed, checks: []))
        defer { h.cleanup() }
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        #expect(try await h.telegramText(.chat("/suggestions")).contains(idea.id.uuidString))
        let card = try await h.telegramCard("/idea \(idea.id.uuidString.prefix(8)) codex", showing: [idea.title, feed.path, "codex"])
        #expect(try await h.telegramText(card) == ManagerIssue.restricted.rawValue)
        #expect(try ManagerJournal(store: h.store).read() == active)
    }
}
