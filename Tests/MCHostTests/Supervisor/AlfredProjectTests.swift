import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct AlfredProjectTests {
    private static let questions = [
        "What projects do you see?", "Which projects can you see in Octopod?", "Can you see my projects?",
        "List my projects", "what projects do you have access to?", "Alfred, show me all my projects, please.", "/projects",
        "What projects are you aware of?", "Do you see any projects?", "What projects can you access?",
        "What projects do we have?", "Show me all the projects you can see", "What projects are available?",
        "what projects you see", "Hello Alfred, what projects can you see?"
    ]
    private static let active = "Can you tell me which projects I have In Octopod active?"

    @Test func linkedParentsCannotRevealExcludedHiddenOrSensitiveFolders() async throws {
        let paths = ["alias/Blocked", "shortcut/Hidden", "shortcut2/Withheld"]
        let host = try EngineHarness(alsoProjects: paths)
        defer { host.cleanup() }
        let root = host.base.path + "/projects/"
        for (alias, target, leaf) in [("alias", "private", "Blocked"), ("shortcut", ".hidden", "Hidden"),
                                      ("shortcut2", "credential-store", "Withheld")] {
            try host.makeFolder("projects/\(target)/\(leaf)")
            try FileManager.default.createSymbolicLink(atPath: root + alias, withDestinationPath: target)
        }
        for (index, path) in (paths + ["alias/removed/Missing", "shortcut/missing/AlsoGone"]).enumerated() {
            try host.store.upsert(SessionInfo(id: "id-\(index)", name: "session-\(index)", projectPath: root + path,
                                              status: .idle, lastActivity: host.clock.now, task: nil))
        }
        var excluded = StudioResource(path: root + "private", identity: "fixture", evidence: [],
                                      repository: true, lastSeen: host.clock.now)
        excluded.status = .excluded
        try ManagerJournal(store: host.store).edit(expected: nil, event: "fixture", at: host.clock.now) {
            var inventory = StudioInventory()
            inventory.resources = [excluded]
            $0.inventory = inventory
        }
        let catalogue = try #require(await host.engine.knownProjects())
        try #require(catalogue.contains { $0.path == root + "alias/Blocked" })
        let panel = try ServiceHarness(store: host.store, projects: catalogue)
        defer { panel.cleanup() }
        #expect(await panel.sendGlobal("What projects do you see?") == [])
        let app = try #require(try await panel.service.globalState().last?.body)
        let telegram = try await host.telegramText(.chat("/projects"))
        let sessions = try await host.telegramText(.chat("/sessions"))
        for report in [app, telegram, sessions] {
            for name in ["Blocked", "Hidden", "Withheld", "Missing", "AlsoGone", "session-"] {
                #expect(!report.contains(name))
            }
            #expect(report.contains("[withheld]"))
        }
        #expect(app.contains("1 open session") && telegram.contains("1 open session") && sessions.contains("Sessions · 1"))
        #expect(panel.http.requests.isEmpty)
    }

    @Test func invalidPageArgumentsAreLocalInBothChannelsEvenWhenAProviderIsAvailable() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            await host.engine.setManagerNotifier { _ in }
            let context = SupervisorContext(area: .project, projectPath: panel.path, excerpt: "private excerpt")
            for arg in ["0", "-1", "1.5", "2 then assign", "1\n2", String(repeating: "9", count: 300)] {
                let command = "/projects " + arg
                #expect(try await host.telegramText(.chat(command)) == ManagerIssue.invalid.rawValue)
                #expect(await panel.sendGlobal(command, context) == [])
                await panel.service.waitForRuns()
                #expect(try await panel.service.globalState().last?.body == ManagerIssue.invalid.rawValue)
            }
            #expect(panel.http.requests.isEmpty)
            #expect(try panel.globalRows().isEmpty)
            #expect(try panel.storedContexts().allSatisfy { $0 == nil })
        }
    }

    @Test func bothChannelsListRegisteredProjectsWithoutAModelOrManager() async throws {
        let host = try EngineHarness(alsoProjects: ["Notebook"])
        defer { host.cleanup() }
        try host.makeFolder("projects/Notebook")
        let catalogue = try #require(await host.engine.knownProjects())
        try #require(catalogue.contains { $0.name == "Notebook" && !$0.isGitRepository })
        let panel = try ServiceHarness(keys: FakeKeys(nil), store: host.store, projects: catalogue)
        defer { panel.cleanup() }
        let (recorder, _) = await panel.openGlobal()
        defer { recorder.stop() }
        for question in Self.questions {
            let telegram = try await host.telegramText(.chat(question))
            #expect(await panel.sendGlobal(question, client: recorder.outbox) == [])
            let reply = try #require(try await panel.service.globalState().last)
            #expect(reply.role == .supervisor && reply.action == nil)
            for report in [telegram, reply.body] {
                #expect(report.contains("demo") && report.contains("Notebook"), "\(question)")
                #expect(report.contains("0 open sessions") && report.contains("Studio projects"))
                #expect(!report.contains(host.base.path) && TelegramJournal.safe(report))
                #expect(ManagerOffer.proposed(in: report) == nil)
            }
        }
        let command = try await host.telegramText(.chat("/projects"))
        #expect(command.contains("Provider-approved assignment IDs · none"))
        #expect(await recorder.waitFor { $0.compactMap(\.threadValue).count == 2 * Self.questions.count })
        #expect(panel.http.requests.isEmpty)
        #expect(try panel.globalRows().isEmpty)
        let state = try ManagerJournal(store: host.store).read()
        #expect(state.mode == .off && state.jobs.isEmpty && state.inventory == nil)
    }

    @Test func activityGroupsOnlyOpenSessionsAndRespectsExclusionsAndSensitiveLabels() async throws {
        let names = ["Notebook", "Archive/nested", ".hidden", "credential-store", "archive.env", "unsafe\u{202e}name"]
        let host = try EngineHarness(alsoProjects: names)
        defer { host.cleanup() }
        for name in names { try host.makeFolder("projects/" + name) }
        try host.addSession()
        try host.addSession(id: "idle", status: .idle)
        try host.addSession(id: "waiting", status: .waitingOnMe)
        for (index, label) in ["Archive/nested", "Archive/another", "Outside", "Ended", ".hidden/child"].enumerated() {
            try host.store.upsert(SessionInfo(
                id: "local-id-\(index)", name: "local-name", projectPath: host.base.path + "/projects/" + label,
                status: label == "Ended" ? .done : .idle, lastActivity: host.clock.now,
                task: "local-task", title: "local-title", drive: .structured))
        }
        var excluded = StudioResource(path: host.base.path + "/projects/Archive", identity: "fixture",
                                      evidence: [], repository: true, lastSeen: host.clock.now)
        excluded.status = .excluded
        let state = try ManagerJournal(store: host.store).edit(expected: nil, event: "fixture", at: host.clock.now) {
            var inventory = StudioInventory()
            inventory.resources = [excluded]
            $0.inventory = inventory
            $0.mode = .active
        }
        let panel = try ServiceHarness(store: host.store, projects: await host.engine.knownProjects())
        defer { panel.cleanup() }
        let active = [Self.active, "What active projects can you see?"]
        for question in ["What projects do you see?", "/projects"] + active {
            #expect(await panel.sendGlobal(question) == [])
            let app = try #require(try await panel.service.globalState().last?.body)
            for report in [try await host.telegramText(.chat(question)), app] {
                #expect(report.contains("demo · 1 working · 1 waiting · 1 idle"))
                #expect(report.contains("Outside") && report.contains("4 open sessions"))
                #expect(report.contains("Notebook") == !active.contains(question))
                if !active.contains(question) {
                    #expect(report.contains("Other folders") && report.contains("[withheld]"))
                }
                for hidden in ["local-", host.base.path, "nested", "another", "Ended", "hidden", "child",
                               "unsafe", "credential", "archive.env"] {
                    #expect(!report.contains(hidden), "\(hidden)")
                }
                #expect(TelegramJournal.safe(report))
            }
        }
        #expect(panel.http.requests.isEmpty)
        #expect(try ManagerJournal(store: host.store).read() == state)
    }

    @Test func absentSourceIsDifferentFromEmptyAndAReadFailureNeverFallsBackToTheModel() async throws {
        let panel = try ServiceHarness(projects: [])
        defer { panel.cleanup() }
        let question = "Which projects can you see in Octopod?"
        #expect(await panel.sendGlobal(question) == [])
        #expect(try await panel.service.globalState().last?.body.contains("No Studio projects") == true)
        let missing = SupervisorService(store: panel.store, keys: panel.keys, budget: SupervisorBudgetConfig(billingDay: 1),
            projects: { nil }, timeline: { _ in [] }, runner: panel.git, git: .fake, http: panel.http,
            clock: { panel.clock.now }, calendar: TestCalendar.utc, log: { _ in })
        let message = ClientMessage.sendSupervisorMessage(text: question, context: nil)
        #expect(await missing.handle(message, client: nil) == [])
        #expect(try await missing.globalState().last?.body.contains("unavailable") == true)
        try panel.store.rawDatabase.execute("INSERT INTO manager_state VALUES (1, 'broken')")
        #expect(await panel.sendGlobal(question) == [.error(HostErrorText.storeFailure)])
        #expect(panel.http.requests.isEmpty)
    }

    @Test func unsafeJoinedReportWithholdsTheEntirePage() {
        var omitAside = false
        let report = AlfredProjects.command(1).reply(
            projects: [], sessions: [], state: ManagerState(),
            assignmentIDs: ["0123456789ab · demo", "invalid\u{202e}label"], omitAside: &omitAside)
        #expect(report == "I can’t display this list safely. Check Projects in Octopod.")
    }

    @Test func ordinaryChatKeepsTheDefaultVoiceWhenTheJournalIsUnreadable() async throws {
        try await withService { panel in
            _ = try ManagerJournal(store: panel.store).read()
            try panel.store.rawDatabase.execute("INSERT OR REPLACE INTO manager_state VALUES (1, 'broken')")
            #expect(await panel.sendGlobal("How should I plan the week?") == [])
            await panel.service.waitForRuns()
            let system = try #require(panel.http.requests.first?.json["system"]?.stringValue)
            #expect(system.contains("world-weary") && system.contains("You read and advise."))
            #expect(!system.contains("/assign projectName"))
        }
    }

    @Test func boundedListsAndExplicitProjectsStayCurrent() async throws {
        let names = (0..<65).map { "project-\($0)" }
        let host = try EngineHarness(alsoProjects: names)
        defer { host.cleanup() }
        #expect(try await !host.telegramText(.chat("/projects")).contains("project-"))
        for name in names { try host.makeFolder("projects/" + name) }
        for question in ["List my projects", "/projects"] {
            let report = try await host.telegramText(.chat(question))
            #expect(report.contains("project-") && report.contains("more") && report.contains("66") && report.contains("/projects 2"))
            #expect(TelegramJournal.safe(report) && report.utf16.count < 3800)
        }
        let second = try await host.telegramText(.chat("/projects 2"))
        #expect(!second.contains("demo") && second.contains("/projects 3"))
        let last = try await host.telegramText(.chat("/projects 3"))
        #expect(last.contains("project-9") && !last.contains("/projects 4"))
        for page in ["0", "-1", "4", "22222222222222222222222222222222222", "2 then assign", "1.5"] {
            #expect(try await host.telegramText(.chat("/projects " + page)) == ManagerIssue.invalid.rawValue)
        }
    }

    @Test func assignmentIDsHaveTheirOwnPagesAndExcludedParentsOverrideAdmission() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            await host.engine.setManagerNotifier { _ in }
            let names = (0...10).map { String(format: "Repo%02d", $0) } + ["Archive/Former"]
            let paths = try names.map { name -> String in
                let path = try host.makeFolder("approved/" + name)
                try host.makeFolder("approved/" + name + "/.git/objects")
                try Data().write(to: URL(fileURLWithPath: path + "/.git/HEAD"))
                return path
            }
            let scanner = InventoryScanner(home: panel.home.path)
            var inventory = scanner.scan(roots: paths, previous: .init())
            try #require(inventory.resources.count == names.count)
            for item in inventory.resources { try scanner.apply(.admit(item.id, provider: true), to: &inventory) }
            var excluded = StudioResource(path: host.base.path + "/approved/Archive", identity: "fixture",
                                          evidence: [], repository: true, lastSeen: host.clock.now)
            excluded.status = .excluded
            inventory.resources.append(excluded)
            let journal = ManagerJournal(store: host.store)
            let original = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.inventory = inventory
            }
            let first = try await host.telegramText(.chat("/projects"))
            #expect(first.contains("/projects 2") && first.contains("Repo09") && !first.contains("Repo10"))
            let last = try await host.telegramText(.chat("/projects 2"))
            let row = try #require(last.split(separator: "\n").first { $0.hasSuffix(" · Repo10") })
            #expect(!first.contains("Former") && !last.contains("Former") && !last.contains("/projects 3"))
            _ = try await host.telegramCard("/assign \(row.prefix(12)) claude Check the tests", showing: ["Repo10", "claude"])
            #expect(try await host.telegramText(.chat("/assign demo claude Check the tests")) == ManagerIssue.invalid.rawValue)
            #expect(panel.http.requests.isEmpty)
            try await host.telegramDeferred("What would you recommend?")
            await panel.service.waitForRuns()
            let request = try #require(panel.http.requests.last?.text)
            #expect(request.contains("Repo10") && !request.contains("Former"))
            #expect(!request.contains("0 open sessions") && !request.contains(host.base.path) && !request.contains(row.prefix(12)))
            #expect(try journal.read() == original)
        }
    }

    @Test func aLocalQueryCannotInterruptAnAnswerOrSlipPastInputValidation() async throws {
        try await withService(http: FakeHTTP(hold: true)) { h in
            #expect(await h.sendGlobal("/projects\u{202e}") == [.error("invalid characters")])
            #expect(await h.sendGlobal("Which projects do you see?\nPlease make a plan.") == [])
            #expect(await h.sendGlobal("/projects") == [.error("the supervisor is still answering")])
            h.http.release(10)
            await h.service.waitForRuns()
            #expect(h.http.requests.count == 1)
        }
    }

    @Test func anAsideDependsOnCurrentActivityAndNeverAppearsInCommandOutput() async throws {
        try await withHarness { host in
            try host.addSession(status: .working)
            let question = "Which projects are active?"
            let working = try await host.telegramText(.chat(question))
            #expect(working.contains("1 open session in 1 folder.") && working.contains("interrupt"))
            #expect(try await !host.telegramText(.chat("/projects")).contains("interrupt"))
            try host.addSession(status: .idle)
            #expect(try await host.telegramText(.chat(question)).contains("0 working · 0 waiting · 1 idle"))
            let idle = try await host.telegramText(.chat(question))
            #expect(idle.contains("Everything’s idle") && !idle.contains("interrupt"))
            try host.addSession(id: "s-2", status: .working)
            let mixed = try await host.telegramText(.chat(question))
            #expect(!mixed.contains("Everything’s idle") && !mixed.contains("interrupt"))
        }
    }

    @Test func localPanelRowsAreDisplayOnlyAndDoctorAndMixedInstructionsStillGoToTheModel() async throws {
        try await withService { panel in
            let question = "Can you see my projects?"
            let attached = SupervisorContext(area: .project, projectPath: panel.path, excerpt: "private excerpt")
            #expect(await panel.sendGlobal(question, attached) == [])
            await panel.service.waitForRuns()
            #expect(try panel.storedContexts() == [nil])
            let mixed = "Can you see my projects? Then plan an update."
            #expect(await panel.sendGlobal(mixed) == [])
            await panel.service.waitForRuns()
            let request = try #require(panel.http.requests.last?.json)
            let content = try #require(request["messages"]?.arrayFirst?["content"])
            let user = try #require(content.stringValue ?? content.arrayFirst?["text"]?.stringValue)
            #expect(user.contains(mixed) && !user.contains("0 open sessions") && !user.contains("private excerpt"))
            #expect(request["system"]?.stringValue?.contains("Examples") == true)
            let diagnosis = SupervisorContext(area: .doctor, excerpt: "")
            #expect(await panel.sendGlobal(question, diagnosis) == [])
            #expect(try await panel.service.globalState().last?.body.contains("0 open sessions") == true)
            #expect(await panel.sendGlobal("Why can't my agent connect?", diagnosis) == [])
            await panel.service.waitForRuns()
            #expect(try panel.globalRows().map(\.kind) == ["chat", "doctor"])
            let doctor = try #require(panel.http.requests.last)
            #expect(!doctor.text.contains("0 open sessions") && !doctor.text.contains("world-weary"))
        }
    }

    @Test func listingInvalidatesAnOfferAndHonoursVoiceWithoutRecallingRawNotes() async throws {
        try await withService { panel in
            let host = try EngineHarness(supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            await host.engine.setManagerNotifier { _ in }
            let journal = ManagerJournal(store: host.store)
            let state = try journal.edit(expected: nil, event: "fixture", at: host.clock.now) {
                $0.mode = .active
                $0.learned = ["Voice: callbacks", "Voice: plain", "Voice: detailed", "Agreement · unique private detail"]
            }
            panel.http.enqueue(.reply(Responses.text("/remember Earlier offer")))
            try await host.telegramDeferred("Suggest an agreement")
            await panel.service.waitForRuns()
            let system = try #require(panel.http.requests.first?.json["system"]?.stringValue)
            #expect(system.contains("without humour") && system.contains("tradeoffs"))
            for omitted in ["Examples", "world-weary", "occasional callback", "unique private detail"] {
                #expect(!system.contains(omitted))
            }
            let question = "What projects do you see?"
            let plain = try await host.telegramText(.chat(question))
            #expect(plain.contains("demo") && !plain.contains("attendance"))
            #expect(try await host.telegramText(.chat("do it")).contains("fresh"))
            let reset = try await host.engine.manage(.resetVoice, revision: state.revision)
            #expect(reset.learned == ["Agreement · unique private detail"])
            let regular = try await host.telegramText(.chat(question))
            #expect(regular.contains("I can see") && regular.contains("attendance") && regular != plain)
            #expect(try await !host.telegramText(.chat(question)).contains("attendance"))
            #expect(try await !host.telegramText(.chat("/projects")).contains("attendance"))
            try journal.edit(expected: reset.revision, event: "fixture", at: host.clock.now) {
                $0.learned.append("Voice: plain")
                $0.rules[ManagerCapability.learn.rawValue] = .forbidden
            }
            #expect(try await host.telegramText(.chat(question)) == regular)
            #expect(panel.http.requests.count == 1)
            #expect(try journal.read().jobs.isEmpty)
        }
    }

    @Test func isolatedFollowUpSeesNeitherTheCatalogueNorAnEmptyProjectClaim() async throws {
        try await withService { panel in
            let host = try EngineHarness(alsoProjects: ["LocalOnly"], supervisor: panel.service, sharedStore: panel.store)
            defer { host.cleanup() }
            try host.makeFolder("projects/LocalOnly")
            await host.engine.setManagerNotifier { _ in }
            #expect(try await host.telegramText(.chat("List my projects")).contains("LocalOnly"))
            #expect(await panel.sendGlobal("Which projects can you see in Octopod?") == [])
            await panel.service.waitForRuns()
            #expect(panel.http.requests.isEmpty)
            let mixed = "Which projects can you see in Octopod and which should I work on?"
            try await host.telegramDeferred(mixed)
            await panel.service.waitForRuns()
            let payload = try #require(panel.http.requests.last?.json)
            let user = try #require(payload["messages"]?.arrayFirst?["content"]?.stringValue)
            #expect(user.contains(mixed) && payload.toolNames.isEmpty)
            for hidden in ["the user's projects", "project names supplied for this turn", "LocalOnly",
                           "Studio projects", "List my projects", "0 open sessions"] {
                #expect(!user.contains(hidden))
            }
            let system = try #require(payload["system"]?.stringValue)
            #expect(system.contains("/projects") && system.contains("local catalogue"))
            #expect(system.contains("Examples") && system.contains("world-weary"))
            #expect(system.contains("machine commands") && system.contains("frustrated"))
            #expect(!system.contains("/assign projectName"))
            #expect(panel.http.requests.count == 1)
        }
    }
}
