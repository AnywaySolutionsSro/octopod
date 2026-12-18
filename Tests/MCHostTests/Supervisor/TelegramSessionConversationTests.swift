import Foundation
import MCProtocol
import Testing
@testable import MCHost

private extension HostEngine {
    func replaceConversation(_ id: String) throws {
        let replacement = UUID().uuidString.lowercased()
        try registry.bind(conversation: replacement, to: id)
        try store.setConversation(replacement, sessionId: id)
    }

    func approvePlanWhileDelivering(_ record: DecisionRecord) async -> [ServerMessage] {
        compose.modeSwitches.insert(record.sessionId)
        defer { compose.modeSwitches.remove(record.sessionId) }
        return await handle(.decide(id: record.id, verdict: .allow, message: nil, switchMode: .acceptEdits))
    }
}

@Suite(.timeLimit(.minutes(1))) struct TelegramSessionConversationTests {
    @Test func ownershipPreviewBindsTheActualConversation() async throws {
        try await withHarness { h in
            let id = try await h.start()
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.telegramText(.chat("Show my sessions"))
            let card = try await h.telegramCard("Switch the first one to manual", showing: [id, "to manual"])
            try await h.engine.replaceConversation(id)
            #expect(try await h.telegramText(card) == ManagerIssue.stale.rawValue)
            #expect(try ManagerJournal(store: h.store).read().owners.isEmpty)
        }
    }

    @Test func aConfirmedSessionCannotPointAtAReplacementConversation() async throws {
        try await withHarness { h in
            let id = try await h.start()
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let card = try await h.telegramCard("Rename Demo to Backlog", showing: [id])
            #expect(try await h.telegramText(card).contains("accepted"))
            try await h.engine.replaceConversation(id)
            #expect(try await h.telegramText(.chat("Show recent messages in it")) == ManagerIssue.stale.rawValue)
        }
    }

    @Test func driverActionsRequireAReviewedTargetAndSurfaceFailures() async throws {
        let driver = ComposeAgent()
        driver.outputs = [.compact: .done, .reloadSkills: .done, .reloadPlugins: .done]
        let (h, _) = try await composeHarness([driver])
        defer { h.cleanup() }
        let id = try await h.start()
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        for request in ["Wake Demo", "Compact Demo", "Reload skills in Demo", "Reload plugins in Demo"] {
            let card = try await h.telegramCard(request, showing: [id])
            #expect(try await h.telegramText(card).contains("accepted"))
        }
        let fail = try await h.telegramCard("Start a new conversation in Demo", showing: [id])
        #expect(try await h.telegramText(fail) == ManagerIssue.sessionFailed.rawValue)
        #expect(try await h.telegramText(fail) == ManagerIssue.stale.rawValue)
        for question in ["Restart Demo", "Set model in Demo to example", "Change effort in Demo to high"] {
            #expect(AlfredSessionRequest.parse(question) != nil)
        }
        #expect(AlfredSessionRequest.parse("Change mode for Demo to nonsense") == nil)
        #expect(try await h.telegramText(.chat("What did Demo do last?")).contains("No recent conversation"))
    }

    @Test func appReadsAndDisambiguationNeverStartAChatTurn() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let host = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { host.cleanup() }
        let id = try await host.start()
        let client = ClientOutbox(studioApp: true)
        defer { client.finish() }
        func ask(_ line: String) async -> [ServerMessage] {
            await host.engine.handle(.sendSupervisorMessage(text: line, context: nil), client: client)
        }
        #expect(await ask("Show recent messages in Demo").isEmpty)
        #expect(await ask("What's happening in Demo?").isEmpty)
        #expect(await !ask("Rename Demo to Backlog").isEmpty)
        _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
        #expect(await !ask("Deny the request in Demo").isEmpty)
        #expect(await ask("Switch Demo to manual").isEmpty)
        #expect(await ask("Rename Demo to Backlog").isEmpty)
        let (answer, _) = try await pendingRequest(host, session: id)
        defer { answer.cancel() }
        #expect(await ask("Deny the request in Demo").isEmpty)
        #expect(await ask("Interrupt Demo").isEmpty)
        let second = try await host.start()
        #expect(await ask("Tell Demo to run the tests").isEmpty)
        let last = try #require(try await panel.service.globalState().last)
        #expect(last.body.contains("Which session") && last.body.contains(id) && last.body.contains(second))
        #expect(panel.http.requests.isEmpty && host.agents.agent(of: id)?.calls.sends.isEmpty == true)
    }

    @Test func sessionCardsBindTheActionModeAndTargetOnce() async throws {
        try await withHarness { h in
            let id = try await h.start(mode: .bypass)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let rename = try await h.telegramCard("Rename Demo to Backlog", showing: [id, "Backlog", "Allow everything"])
            #expect(try h.session(id)?.title != "Backlog")
            #expect(try await h.telegramText(rename).contains("accepted"))
            #expect(try h.session(id)?.title == "Backlog")
            #expect(try await h.telegramText(rename) == ManagerIssue.stale.rawValue)
            let old = try await h.telegramCard("Tell Backlog to run the tests", showing: [id])
            let clear = try await h.telegramCard("Start a new conversation in Backlog", showing: [id])
            try await h.engine.replaceConversation(id)
            #expect(try await h.telegramText(old) == ManagerIssue.stale.rawValue)
            #expect(try await h.telegramText(clear) == ManagerIssue.stale.rawValue)
            let card = try await h.telegramCard("Compact Backlog", showing: [id, "Compact"])
            let row = try #require(try h.session(id))
            try h.store.upsert(row.with(status: .working, lastActivity: h.clock.now))
            #expect(try await h.telegramText(card) == ManagerIssue.ineligible.rawValue)
            #expect(try await h.telegramText(.chat("Queue in Backlog: finish the tests")) == ManagerIssue.unsupportedAction.rawValue)
            _ = try await h.telegramCard("Stop background task t-4 in Demo", showing: [id, "t-4"])
            try h.store.upsert(row.with(status: .interrupted, lastActivity: h.clock.now))
            _ = try await h.telegramCard("Resume interrupted Backlog", showing: [id, "Resume"])
            #expect(try await h.telegramText(.chat("Review changes in Backlog")).contains("match"))
        }
    }

    @Test func codexOperationsUseTheNativeCommandAndQueuePaths() async throws {
        let h = try EngineHarness(codexPath: "/fixture/codex", agents: StubPool())
        defer { h.cleanup() }
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let id = try await h.start(agent: .codex)
        for request in ["Reload plugins in Demo", "Fork Demo"] {
            #expect(try await h.telegramText(.chat(request)) == ManagerIssue.unsupportedAction.rawValue)
        }
        for request in ["Review changes in Demo", "Clean background tasks in Demo", "Reload skills in Demo",
                        "Remove queued message m-1 from Demo", "Switch Demo to Allow everything"] {
            _ = try await h.telegramCard(request, showing: [id])
        }
        _ = await h.engine.setStatus(of: id, to: .working)
        let queued = try await h.telegramCard("Queue in Demo: run checks", showing: [id, "Queue after", "run checks"])
        #expect(try await h.telegramText(queued).contains("accepted"))
        #expect(h.agents.agent(of: id)?.calls.sends == ["run checks"])
    }

    @Test func explicitContextIsLocalAndWithholdsSensitiveMessages() async throws {
        let timeline = DriveScripts.timeline()
        let h = try EngineHarness(timeline: timeline, agents: StubPool())
        defer { h.cleanup() }
        let id = try await h.start()
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        await timeline.seed(sessionId: id, history: [
            TimelineItem(id: "first", at: h.clock.now, kind: .assistantText(text: "The type checks passed.")),
            TimelineItem(id: "notice", at: h.clock.now, kind: .notice(text: "Task finished")),
            TimelineItem(id: "last", at: h.clock.now, kind: .userMessage(text: "Read /private/keys/.env please"))
        ])
        let reply = try await h.telegramText(.chat("Show recent messages in Demo"))
        #expect(reply.contains("type checks passed") && reply.contains("withheld") && !reply.contains(".env"))
        #expect(reply.contains("Task finished"))
        #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
    }

    @Test func appSessionCardsAreOnlyLiveForTheRequestingPanel() async throws {
        let panel = try ServiceHarness()
        defer { panel.cleanup() }
        let h = try EngineHarness(agents: StubPool(), supervisor: panel.service, sharedStore: panel.store)
        defer { h.cleanup() }
        let id = try await h.start()
        let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let owner = OutboxRecorder(ClientOutbox(studioApp: true)), other = OutboxRecorder()
        defer { owner.stop(); other.stop() }
        for recorder in [owner, other] { _ = await panel.service.handle(.openSupervisor, client: recorder.outbox) }
        let ask = ClientMessage.sendSupervisorMessage(text: "Tell Demo to run the tests", context: nil)
        let miss = ClientMessage.sendSupervisorMessage(text: "Tell a misspelt session to run the tests", context: nil)
        guard case .error = await h.engine.handle(miss, client: owner.outbox).first else {
            Issue.record("Unmatched session input must stay local")
            return
        }
        guard case .error = await h.engine.handle(ask, client: other.outbox).first else {
            Issue.record("Unpaired session input must stay local")
            return
        }
        #expect(await h.engine.handle(ask, client: owner.outbox) == [])
        for recorder in [owner, other] {
            #expect(await recorder.waitFor { $0.last?.threadValue?.role == .supervisor })
        }
        let live = try #require(owner.messages.last?.threadValue)
        let card = try #require(live.sessionReview)
        #expect(card.session == id && card.revision == state.revision && live.body.contains("run the tests"))
        #expect(other.messages.last?.threadValue?.sessionReview == nil)
        #expect(try await panel.service.globalState().last?.sessionReview == nil)
        #expect(panel.http.requests.isEmpty && h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        _ = try await h.engine.manage(.session(card), revision: card.revision)
        #expect(h.agents.agent(of: id)?.calls.sends.count == 1)
    }

    @Test func aColdExportRequiresHistoryAndPreviewingDoesNotWriteIt() async throws {
        let timeline = DriveScripts.timeline()
        let h = try EngineHarness(timeline: timeline, agents: StubPool())
        defer { h.cleanup() }
        let id = try await h.start()
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        #expect(try await h.telegramText(.chat("Export Demo")) == ManagerIssue.unsupportedAction.rawValue)
        await timeline.seed(sessionId: id, history: [TimelineItem(id: "m", at: h.clock.now, kind: .assistantText(text: "Ready"))])
        _ = try await h.telegramCard("Export Demo", showing: [id, "Markdown", "private"])
        for line in ["Queue in Demo: review cask updates", "Rename Demo to npm updates", "Show recent messages in Homebrew Casks"] {
            #expect(AlfredStudioRequest.match(line) == nil)
        }
    }

    @Test func panelControlsTransferAndConfirmPermissionWithoutChangingOtherSessions() async throws {
        try await withHarness { h in
            let id = try await h.start()
            let other = try await h.start()
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let row = try #require(try h.session(id))
            let manual = try await h.engine.prepareSessionAction(.transfer(.manual), row: row, state: state)
            let changed = try await h.engine.manage(.session(manual.review), revision: state.revision)
            #expect(changed.control(of: row) == .manual)
            let mode = try await h.telegramCard("Set the permission mode of \(id) to Plan", showing: [id, "Plan"])
            #expect(try await h.telegramText(mode).contains("accepted"))
            #expect(try h.session(id)?.permissionMode == .plan)
            #expect(try h.session(other)?.permissionMode == .rules)
            let stop = try await h.telegramCard("End \(id)", showing: [id, "attachments"])
            #expect(try await h.telegramText(stop).contains("accepted"))
            #expect(try h.session(id) == nil)
            #expect(try h.session(other) != nil)
        }
    }

    @Test func panelDecisionIsBoundToOneLiveRequest() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let (answer, request) = try await pendingRequest(h)
            defer { answer.cancel() }
            let row = try #require(try h.session(request.sessionId))
            let state = try ManagerJournal(store: h.store).read()
            let preview = try await h.engine.prepareSessionAction(.decision(request.id, allow: false), row: row, state: state)
            #expect(preview.summary.contains("Deny") && preview.summary.contains(request.id.uuidString))
            _ = try await h.engine.manage(.session(preview.review), revision: state.revision)
            #expect(try h.decision(request.id)?.status != .pending)
        }
    }

    @Test func aPlanCannotWidenAuthorityDuringDelivery() async throws {
        let rig = try await ApprovalRig(mode: .plan)
        defer { rig.finish() }
        let plan = try await rig.ask(Asked.plan())
        #expect(await rig.engine.approvePlanWhileDelivering(plan) == [
            .error(HostEngine.busyReason), .decisionState(plan)
        ])
        #expect(try rig.h.session(rig.id)?.permissionMode == .plan)
        #expect(try rig.h.decision(plan.id)?.status == .pending)
        #expect(await rig.engine.handle(.decide(id: plan.id, verdict: .deny, message: nil)) == [])
    }

    @Test func aQualifierCanNeverDisappearWhileResolvingASession() async throws {
        #expect(AlfredSessionRequest.offer(in: "Tell demo to check", from: "Can you demonstrate this?") == nil)
        #expect(AlfredSessionRequest.offer(in: "Tell demo to check", from: "Can you check demo-web?") == nil)
        #expect(AlfredSessionRequest.offer(in: "/list\nbad\nTell demo to check", from: "Check demo") == nil)
        try await withHarness { h in
            let id = try await h.start()
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            try h.store.setTitle("Release", sessionId: id)
            #expect(try await h.telegramText(.chat("Tell Release One to check")).contains("match"))
            _ = try await h.telegramCard("Tell Release to check", showing: [id])
            for name in ["Project One", "in", "the", "dev", "project demo"] {
                #expect(try await h.telegramText(.chat("Tell Claude in \(name) to check")).contains("match"))
            }
            #expect(try await h.telegramText(.chat("Manage Demo")).contains("already"))
            #expect(try ManagerJournal(store: h.store).read().owners.isEmpty)
            #expect(await h.engine.grantedSessionRefusal(id, working: false) != nil)
            let app = SessionInfo(id: "other", name: "work", projectPath: h.base.path + "/Project One", status: .idle,
                                  lastActivity: h.clock.now, task: nil, title: nil, drive: .structured)
            try h.store.upsert(app)
            _ = try await h.telegramCard("Tell the Claude session in Project One to check", showing: ["Project One", "other"])
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test func sensitiveFolderStaysWithheldAcrossApprovalPreviews() async throws {
        try await withHarness { h in
            let (answer, row) = try await pendingRequest(h)
            defer { answer.cancel() }
            let session = try #require(try h.session(row.sessionId))
            let path = h.base.path + "/credential-store"
            try h.store.upsert(session.inProject(path))
            #expect(AlfredProjects.folder(path) == "[withheld]")
            #expect(try await h.telegramText(.chat("Tell Claude in credential-store to check")).contains("match"))
            _ = try await h.telegramCard("Approve the request for Claude", showing: ["[withheld]", row.id.uuidString])
        }
    }

    @Test func aHiddenCheckoutInvalidatesAnEarlierTransfer() async throws {
        try await withHarness { h in
            let id = try await h.start()
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let card = try await h.telegramCard("Switch demo to manual", showing: [id])
            let session = try #require(try h.session(id))
            try h.store.upsert(session.inProject(h.base.path + "/.hidden"))
            #expect(try await h.telegramText(card) == ManagerIssue.ineligible.rawValue)
            #expect(try ManagerJournal(store: h.store).read().owners.isEmpty)
        }
    }

    @Test func aLateChoiceDoesNotReachTheAgentOrGeneralChat() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let id = try await h.start(mode: .plan)
            _ = try await h.start()
            let report = try await h.telegramText(.chat("Tell Demo to check"))
            #expect(report.contains("Which") && report.contains("Plan"))
            h.clock.advance(by: 301)
            #expect(try await h.telegramText(.chat("the Claude one")).contains("expired"))
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test func excludedRequestsAreNotAvailableByID() async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let (answer, row) = try await pendingRequest(h)
            defer { answer.cancel() }
            let scan = try await h.engine.manage(.inventory(.scanFolder(h.projectPath)), revision: state.revision)
            let item = try #require(scan.inventory?.resources.first { $0.path == h.projectPath })
            _ = try await h.engine.manage(.inventory(.exclude(item.id)), revision: scan.revision)
            #expect(try await !h.telegramText(.chat("What needs my approval?")).contains(row.sessionId))
            for command in ["/approve \(row.id)", "/transfer \(row.sessionId) managed"] {
                #expect(try await h.telegramText(.chat(command)) == ManagerIssue.ineligible.rawValue)
            }
        }
    }

    @Test func anInFlightModeChangeCannotAlterAConfirmedInstruction() async throws {
        let agent = ComposeAgent()
        let (h, _) = try await composeHarness([agent])
        defer { h.cleanup() }
        let engine = h.engine
        let id = try await h.start()
        _ = try await engine.manage(.enable, revision: ManagerState().revision)
        let send = "Tell Demo to run tests"
        let card = try await h.telegramCard(send, showing: [id, "Rules engine"])
        agent.duringApply = {
            for request in [TelegramCommand.chat(send), card] {
                guard case .text(let reply) = await engine.handleTelegram(request), reply.contains("changing") else {
                    Issue.record("Control was allowed during a permission change")
                    continue
                }
            }
        }
        #expect(await engine.setSessionMode(.bypass, of: id).isEmpty)
        #expect(agent.calls.inputs.isEmpty)
        agent.duringApply = nil
        _ = await engine.setStatus(of: id, to: .working)
        _ = await engine.setSessionMode(.rules, of: id)
        let steer = try await h.telegramCard(send, showing: [id, "Rules engine", "Allow everything", "current turn"])
        agent.sendGate = {
            #expect(await !engine.setSessionMode(.bypass, of: id).isEmpty)
        }
        #expect(try await h.telegramText(steer) == "Sent to \(id).")
        #expect(try h.session(id)?.permissionMode == .rules)
    }

    @Test func ownerDoesNotHaveToSetUpAProjectToSteerALiveAgent() async throws {
        try await withHarness { h in
            let id = try await h.start(mode: .bypass)
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let stub = try #require(h.agents.agent(of: id))
            for request in ["Alfred, could you please send Check the Logs to Claude in Demo",
                            "Send a message to the Demo session: Check the Logs",
                            "Message Claude in Demo: Check the Logs",
                            "Ask the existing demo session to Check the Logs"] {
                _ = try await h.telegramCard(request, showing: [id, "Check the Logs", "Allow everything"])
            }
            _ = try await h.telegramCard("Ask Claude if the build passed", showing: [id, "if the build passed"])
            _ = try await h.telegramCard("Tell the session in demo to run tests\nand report failures", showing: ["run tests\nand report failures"])
            _ = await h.engine.setStatus(of: id, to: .working)
            let working = try await h.telegramCard("Tell demo to focus on tests", showing: ["working", "focus on tests"])
            #expect(try await h.telegramText(working) == "Sent to \(id).")
            #expect(stub.calls.sends == ["focus on tests"])
            #expect(try ManagerJournal(store: h.store).read() == state)
            _ = try await h.engine.manage(.pause, revision: state.revision)
            #expect(try await h.telegramText(.chat("Tell demo to run tests")).contains("Resume"))
            let resume = try await h.telegramCard("Resume Alfred", showing: ["Resume Alfred"])
            _ = try await h.telegramText(resume)
            let manual = try await h.telegramCard("Switch demo to manual", showing: ["to manual"])
            _ = try await h.telegramText(manual)
            let transfer = try await h.telegramCard("Manage the Demo session", showing: ["from manual to managed"])
            _ = try await h.telegramText(transfer)
            #expect(try ManagerJournal(store: h.store).read().owners[id] == .managed)
        }
    }

    @Test func selectionCancellationSafetyAndVisibility() async throws {
        try await withHarness { h in
            let id = try await h.start(mode: .bypass)
            let other = try await h.start()
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let both = try await h.telegramText(.chat("Show sessions in Demo"))
            #expect(both.contains(id) && both.contains(other))
            for followUp in ["Cancel", "not a name", "99", "2"] {
                let report = try await h.telegramText(.chat("Tell Demo to review this"))
                if followUp == "2" {
                    let line = try #require(report.split(separator: "\n").first { $0.hasPrefix("2.") })
                    _ = try await h.telegramCard(followUp, showing: [line.contains(other) ? other : id, "review this"])
                } else {
                    _ = try await h.telegramText(.chat(followUp))
                }
            }
            _ = try await h.telegramText(.chat("Show my sessions"))
            _ = await h.engine.setStatus(of: other, to: .done)
            #expect(try await h.telegramText(.chat("Stop that session")) == ManagerIssue.stale.rawValue)
            for message in ["/permissions", "@file", "check /Users/example/private"] {
                #expect(try await h.telegramText(.chat("Tell Claude to " + message)).contains("safely"))
            }
            _ = await h.engine.setStatus(of: id, to: .waitingOnMe)
            #expect(try await h.telegramText(.chat("Ask demo to test")).contains("waiting"))
            #expect(try await h.telegramText(.chat("Deny the request in Demo")).contains("one pending"))
            let scan = try await h.engine.manage(.inventory(.scanFolder(h.projectPath)), revision: state.revision)
            let item = try #require(scan.inventory?.resources.first { $0.path == h.projectPath })
            _ = try await h.engine.manage(.inventory(.exclude(item.id)), revision: scan.revision)
            #expect(try await h.telegramText(.chat("Interrupt Demo")).contains("match"))
            #expect(try await h.telegramText(.chat("/interrupt \(id)")) == ManagerIssue.ineligible.rawValue)
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
            #expect(h.agents.agent(of: id)?.calls.interrupts == 0)
        }
    }

    @Test func unverifiedTargetsAndObsoleteStateAreDiscarded() async throws {
        try await withHarness { h in
            let id = try await h.start(mode: .bypass)
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.telegramText(.chat("Show sessions"))
            _ = try await h.engine.manage(.pause, revision: active.revision)
            #expect(try await h.telegramText(.chat("Tell it to continue")).contains("Which"))
            _ = try await h.telegramText(.chat("Show sessions"))
            let exchange = TelegramBridge.Exchange(id: UUID(), preceding: nil)
            try await TelegramBridge.Exchange.$current.withValue(exchange) {
                #expect(try await h.telegramText(.chat("Tell it to continue")).contains("Which"))
                _ = try await h.telegramText(.chat("Show sessions"))
            }
            #expect(try await h.telegramText(.chat("Tell it to continue")).contains("Which"))
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test(arguments: PermissionMode.allCases, [AgentKind.claude, .codex])
    func managementSurvivesModeAndJournalChanges(mode: PermissionMode, agent: AgentKind) throws {
        let journal = ManagerJournal(store: try Store(path: ":memory:"))
        let session = SessionInfo(id: "main", name: "Main dev", projectPath: "/sample", status: .idle,
                                  lastActivity: .now, task: nil, agent: agent, permissionMode: mode, drive: .structured)
        let active = try journal.edit(expected: nil, event: "fixture", at: .now) { $0.mode = .active }
        #expect(active.control(of: session) == .managed)
        var oldHost = active
        oldHost.managesAllModes = nil
        #expect(oldHost.control(of: session) == (mode.runNeedsPresence ? .manual : .managed))
        #expect(try journal.read().control(of: session) == .managed)
        var changed = active
        try changed.transfer(session, to: .manual)
        #expect(changed.control(of: session) == .manual)
        try changed.transfer(session, to: .managed)
        #expect(changed.control(of: session) == .managed)
    }

    @Test(arguments: [PermissionMode.acceptEdits, .bypass])
    func namedSendPreservesPermissionsAndRequiresConfirmation(mode: PermissionMode) async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            let id = try await h.start(mode: mode)
            try h.store.setTitle("Main dev", sessionId: id)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.admitManagerFixture()
            let stub = try #require(h.agents.agent(of: id))
            let title = mode == .bypass ? "Allow everything" : "Accept edits"
            let report = try await h.telegramText(.chat("Alfred, what's happening in Demo?"))
            #expect(report.contains(id) && report.contains(title) && report.contains("managed"))
            let card = try await h.telegramCard("Tell the Claude session in Demo to Check the Logs.",
                                               showing: [id, title, "demo", "Check the Logs.", "without"])
            #expect(stub.calls.sends.isEmpty)
            let byTitle = try await h.telegramCard("Please ask Main dev in demo to Check the Logs.", showing: [id])
            #expect(try await h.telegramText(byTitle) == "Sent to \(id).")
            #expect(try await h.telegramText(card) == ManagerIssue.stale.rawValue)
            #expect(stub.calls.sends == ["Check the Logs."])
            #expect(try h.session(id)?.permissionMode == mode)
            #expect(try ManagerJournal(store: h.store).read().jobs.isEmpty)
            let stop = try await h.telegramCard("Stop the demo session", showing: ["Interrupt", id, title])
            #expect(stub.calls.interrupts == 0)
            #expect(try await h.telegramText(stop) == "Interrupt requested.")
            #expect(stub.calls.interrupts == 1)
        }
    }

    @Test func clarificationNeverPicksTheBusiestOrFirstSession() async throws {
        let h = try EngineHarness(codexPath: "/fixture/codex", agents: StubPool())
        defer { h.cleanup() }
        try h.prepareTelegramProject()
        _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
        _ = try await h.admitManagerFixture()
        let claude = try await h.start(mode: .bypass)
        let codex = try await h.start(agent: .codex, mode: .acceptEdits)
        let ask = try await h.telegramText(.chat("Tell demo to run the regression tests"))
        #expect(ask.contains(claude) && ask.contains(codex) && ask.contains("Which"))
        let card = try await h.telegramCard("The Codex one", showing: [codex, "run the regression tests"])
        #expect(try await h.telegramText(card) == "Sent to \(codex).")
        #expect(h.agents.agent(of: claude)?.calls.sends.isEmpty == true)
        #expect(h.agents.agent(of: codex)?.calls.sends == ["run the regression tests"])
        _ = try await h.telegramCard("Stop that session, I want to change direction", showing: [codex, "Interrupt"])
    }

    @Test func modeChangeBetweenPreviewAndTapInvalidatesWideSend() async throws {
        try await withHarness { h in
            try h.prepareTelegramProject()
            let id = try await h.start(mode: .bypass)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            _ = try await h.admitManagerFixture()
            let card = try await h.telegramCard("/send \(id) Do the work", showing: [id, "Allow everything", "without"])
            _ = await h.engine.setSessionMode(.rules, of: id)
            #expect(try await h.telegramText(card) == ManagerIssue.stale.rawValue)
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test func ordinaryConversationCannotSupplyAnActionOrAnOldTarget() async throws {
        try await withHarness { h in
            let id = try await h.start(mode: .bypass)
            let stub = try #require(h.agents.agent(of: id))
            #expect(try await h.telegramText(.chat("Tell demo to run tests")).contains("Enable Manager"))
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            for question in ["What is Claude doing?", "Show sessions in Demo", "How is my Demo session doing?",
                             "Status of demo", "Show my sessions"] {
                #expect(try await h.telegramText(.chat(question)).contains(id))
                _ = try await h.telegramCard("Tell it to check the logs", showing: [id, "check the logs"])
            }
            _ = try await h.telegramText(.chat("What's happening in demo?"))
            h.clock.advance(by: 301)
            #expect(try await h.telegramText(.chat("Tell it to run tests")).contains("Which"))
            for text in ["Don't tell Demo to ship", "He said: stop demo", "Should I stop my session?",
                         "Tell me how to use Git", "yes", "Stop the demo and start another one"] {
                _ = try await h.telegramText(.chat(text))
            }
            let current = try await h.telegramCard("Continue working on Demo", showing: [id, "Continue"])
            try h.store.setTitle("Something else", sessionId: id)
            #expect(try await h.telegramText(current) == ManagerIssue.stale.rawValue)
            #expect(stub.calls.sends.isEmpty && stub.calls.interrupts == 0)
        }
    }

    @Test func naturalDecisionsAreExactPreviewsOnly() async throws {
        try await withHarness { h in
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let (answer, row) = try await pendingRequest(h)
            defer { answer.cancel() }
            let request = try await h.telegramText(.chat("What needs my approval?"))
            #expect(request.contains(row.id.uuidString))
            _ = try await h.telegramCard("Approve request \(row.id)", showing: [row.id.uuidString, "Allow once"])
            _ = try await h.telegramCard("Reject the request \(row.id)", showing: [row.id.uuidString, "Deny"])
            _ = try await h.telegramCard("Approve the request in Demo", showing: [row.id.uuidString, "Allow once"])
            let deny = try await h.telegramCard("Deny the pending request for Claude in demo", showing: [row.id.uuidString, "Deny"])
            #expect(try h.decision(row.id)?.status == .pending)
            #expect(try await h.telegramText(deny).contains("denied"))
        }
    }

    @Test func aConversationalSuggestionStillNeedsAHostPreview() async throws {
        try await withService { service in
            let h = try EngineHarness(agents: StubPool(), supervisor: service.service, sharedStore: service.store)
            defer { h.cleanup() }
            let id = try await h.start(mode: .bypass)
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            await h.engine.setManagerNotifier { _ in }
            service.http.enqueue(.reply(Responses.text("Say “do it” to review this.\nTell Claude in demo to Review the failing tests.")))
            try await h.telegramDeferred("I’d like Claude in demo looking at those failing tests, please.")
            await service.service.waitForRuns()
            let payload = try #require(service.http.requests.first)
            #expect(!payload.text.contains(id))
            let card = try await h.telegramCard("go ahead", showing: [id, "Allow everything", "Review the failing tests."])
            #expect(h.agents.agent(of: id)?.calls.sends.isEmpty == true)
            #expect(try await h.telegramText(card) == "Sent to \(id).")
            service.http.enqueue(.reply(Responses.text("Interrupt Claude in demo")))
            try await h.telegramDeferred("What do you think about test coverage?")
            await service.service.waitForRuns()
            #expect(try await h.telegramText(.chat("do it")).contains("fresh"))
            #expect(h.agents.agent(of: id)?.calls.interrupts == 0)
        }
    }
}
