import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
@Suite(.testWindows)
struct ManagerViewTests {
    let sent = SentMessages()
    let revision = Fixtures.id(731)

    func window(_ view: some View) -> TestWindow {
        let window = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 750, height: 640), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @Test func managerSectionsInspectOnlyUntilTheOwnerChangesTheWorkerLimitOrBriefings() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.managerState = nil
        let session = Fixtures.sessions[0].with(drive: .structured)
        model.apply(.event(seq: 1, .snapshot(sessions: [session, Fixtures.sessions[1]], pending: [])))
        sent.clear()
        // Keep both views under TestWindow ownership. A SwiftUI sheet creates
        // another AppKit window outside the test harness and can outlive a test.
        let entry = window(ManagerButton(model: model))
        try #require(await appears { sent.all == [inspect] })
        let root = try #require(entry.contentView)
        #expect(!views(NSButton.self, in: root).isEmpty)
        sent.clear()
        model.apply(.managerState(ManagerState()))
        let main = window(ManagerView(model: model).pickerStyle(.segmented))
        let content = try #require(main.contentView)
        let list = try await sidebar(in: content)
        #expect(list.selectedRow == 0)
        var state = populatedState()
        state.updateClaim = .init(batch: "fixture", authority: .ask, selection: .casks, item: SuggestionFixtures.docker)
        model.apply(.managerState(state))
        await Task.yield()
        let work = try await selectSection("Work", in: content)
        try await selectWorkProject("gallery", in: work)
        try #require(await appears { !views(NSSwitch.self, in: work).isEmpty })
        let toggle = try #require(views(NSSwitch.self, in: work).first)
        toggle.performClick(nil)
        #expect(toggle.state == .on)
        let field = try #require(views(NSTextField.self, in: work).first { $0.isEditable })
        field.stringValue = "Add image grid\nafter=1 Test image grid"
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        for title in ["Sessions", "Studio", "Services", "Deploy", "MCP", "Activity"] {
            try await selectSection(title, in: content)
        }
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
        let restored = try await selectSection("Work", in: content)
        try #require(await appears { views(NSSwitch.self, in: restored).first?.state == .on })
        #expect(views(NSTextField.self, in: restored).contains { $0.stringValue == "Add image grid\nafter=1 Test image grid" })
        let policy = try await selectSection("Authority", in: content)
        try #require(await appears { views(NSStepper.self, in: policy).count == 1 })
        let limit = try #require(views(NSStepper.self, in: policy).first)
        limit.doubleValue += limit.increment
        #expect(limit.sendAction(limit.action, to: limit.target))
        await confirmed(model)
        #expect(signer.signed == [.manager(.limit(4), revision: revision)])
        let memory = try await selectSection("Memory & updates", in: content)
        try #require(await appears { views(NSStepper.self, in: memory).count == 2 })
        let hours = views(NSStepper.self, in: memory)
        for stepper in hours {
            stepper.doubleValue += stepper.increment
            #expect(stepper.sendAction(stepper.action, to: stepper.target))
            await confirmed(model)
        }
        #expect(signer.signed.contains(.manager(.schedule(morning: 9, evening: 20), revision: revision)))
        #expect(signer.signed.contains(.manager(.schedule(morning: 8, evening: 21), revision: revision)))
        #expect(sent.all.count == 3)
    }

    @Test func keyboardNavigationKeepsLongSessionOwnershipReadableOnALaptop() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        let session = SessionInfo(id: "images", name: "Gallery", projectPath: "/fixture/gallery", status: .idle,
                                  lastActivity: Fixtures.now, task: nil, agent: .codex,
                                  title: String(repeating: "Review image processing and exports ", count: 6), drive: .structured)
        let other = SessionInfo(id: "shell", name: "Private terminal", projectPath: "/fixture/website", status: .idle,
                                lastActivity: Fixtures.now, task: nil, drive: .terminal)
        model.apply(.event(seq: 1, .snapshot(sessions: [session, other], pending: [])))
        sent.clear()
        var state = populatedState()
        state.owners[session.id] = .assisted
        for appearance in [ColorScheme.light, .dark] {
            model.apply(.managerState(state))
            let size = CGSize(width: 750, height: 560)
            let controller = NSHostingController(rootView: ManagerView(model: model)
                .buttonStyle(ControlStyle())
                .background(Color(nsColor: .windowBackgroundColor))
                .transaction { $0.disablesAnimations = true; $0.animation = nil })
            controller.view.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            let window = TestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
            window.contentViewController = controller
            window.setContentSize(size)
            window.makeKeyAndOrderFront(nil)
            let root = controller.view
            await Task.yield()
            try capture("initial")
            let list = try await sidebar(in: root)
            #expect(list.bounds.width >= 180)
            try #require(list.selectedRow == 0)
            let sessions = try await selectSection("Sessions", in: root)
            try await click(0, in: sessions)
            func owners() -> [NSSegmentedControl] { views(NSSegmentedControl.self, in: root) }
            try #require(await appears { owners().count == 2 && owners().filter(\.isEnabled).count == 1 })
            let picker = try #require(owners().first { $0.isEnabled })
            #expect(picker.label(forSegment: picker.selectedSegment) == "Assisted")
            #expect(picker.frame.width >= picker.fittingSize.width)
            #expect(root.bounds.contains(picker.convert(picker.bounds, to: root)))
            func capture(_ name: String) throws {
                let png = try #require(withoutAnimations { renderPNG(controller, size: size) })
                if let directory = SnapshotPolicy.outputDirectory {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try png.write(to: directory.appendingPathComponent("manager-\(name)-\(appearance).png"))
                }
            }
            try capture("active")
            model.managerState?.mode = .off
            try #require(await appears { owners().count == 2 && owners().allSatisfy { !$0.isEnabled && $0.label(forSegment: $0.selectedSegment) == "Manual" } })
            try capture("off")
            try await selectSection("Authority", in: root)
            try #require(await appears { views(NSStepper.self, in: root).count == 1 })
            try capture("authority")
        }
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
    }

    @Test func switchingSectionsRetainsUnsubmittedMemoryAndDeployDrafts() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        let root = try panel(ManagerView(model: model))
        func firstField(_ title: String) async throws -> NSTextField {
            let section = try await selectSection(title, in: root)
            func field() -> NSTextField? { views(NSTextField.self, in: section).first { $0.isEditable } }
            try #require(await appears { field() != nil })
            return try #require(field())
        }
        let note = "Mention test failures"
        let repository = "fixture/images"
        enter(note, in: try await firstField("Memory & updates"))
        enter(repository, in: try await firstField("Deploy"))
        try await selectSection("Sessions", in: root)
        #expect(try await firstField("Memory & updates").stringValue == note)
        #expect(try await firstField("Deploy").stringValue == repository)
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
    }

    @Test func aSingleCaskApprovalBindsTheSelectedIDAndRejectsNewerState() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        let cask = SuggestionFixtures.docker
        let other = SuggestionFixtures.item(.brewCask, "sample", title: "Update sample",
                                            action: .copyCommand(["brew", "upgrade", "--cask", "sample"]))
        model.apply(.suggestions(items: [other, cask, SuggestionFixtures.rg], more: 2, mutes: []))
        model.prepareUpdates(.casks, only: cask.id)
        let preview = try #require(model.managerPreview)
        #expect(preview.batch.items == [cask])
        let view = ManagerUpdateConfirmation(model: model, preview: preview)
        let controller = NSHostingController(rootView: view)
        let size = CGSize(width: 520, height: 440)
        #expect(renderPNG(controller, size: size) != nil)
        #expect(renderPNG(NSHostingController(rootView: ManagerUpdatesMenu(model: model)), size: CGSize(width: 230, height: 60)) != nil)
        #expect(sent.all.isEmpty)
        let command = ManagerCommand.update(.casks, only: cask.id, digest: preview.id)
        model.managerChange(command, revision: preview.revision)
        await confirmed(model)
        #expect(signer.signed == [.manager(command, revision: revision)])
        #expect(sent.all.count == 1)
        sent.clear()
        model.managerState?.revision = Fixtures.id(742)
        #expect(renderPNG(NSHostingController(rootView: view), size: size) != nil)
        model.managerChange(command, revision: preview.revision)
        await confirmed(model)
        #expect(signer.signed.count == 1 && sent.all == [inspect])
    }

    @Test func aSuggestionPreviewKeepsItsIdeaID() throws {
        let model = makeModel()
        model.apply(hostFeatures: [.developmentManager, .ideaAssignments])
        model.apply(.managerState(populatedState()))
        let idea = UUID()
        model.reviewManagerOffer(.assign(project: "/fixture/gallery", agent: .codex, objective: "Verify albums"), ideaID: idea)
        let preview = try #require(model.managerRequest)
        #expect(preview.command == .assignIdea(id: idea, project: "/fixture/gallery", objective: "Verify albums", agent: .codex))
        #expect(preview.summary.contains("Verify albums"))
        #expect(sent.all.isEmpty)
    }

    @Test func onlyTheLatestSupervisorReplyCanPrepareAnAssignment() throws {
        let model = makeModel()
        let offer = "/assign gallery codex Organize the albums"
        let reply = SupervisorPanelFixtures.global(2, .supervisor, "My proposed plan\n" + offer)
        model.apply(.supervisorThread([reply, SupervisorPanelFixtures.global(3, .user, offer)]))
        #expect(model.latestManagerOffer == nil)
        model.apply(.supervisorThread([reply]))
        model.supervisorPanel.isDoctor = true
        #expect(model.latestManagerOffer == nil)
        model.supervisorPanel.isDoctor = false
        let proposed = try #require(model.latestManagerOffer)
        let project = ProjectInfo(name: "gallery", path: "/fixture/gallery")
        model.apply(.projects([project, .init(name: "gallery", path: "/other/gallery")]))
        sent.clear()
        model.reviewManagerOffer(proposed)
        #expect(model.managerRequest == nil)
        #expect(model.toast?.message.contains("unambiguous") == true)
        model.apply(.projects([project, .init(name: "gallery", path: "/other/gallery", hasGit: false)]))
        model.supervisorPanel.draft = "do it"
        model.sendSupervisorMessage()
        let request = try #require(model.managerRequest)
        #expect(request.revision == revision)
        #expect(request.command == .assign(project: project.path, objective: "Organize the albums", agent: .codex))
        #expect(request.summary.contains(project.path) && request.summary.contains("Organize the albums"))
        #expect(sent.all.isEmpty)
        model.apply(.reconnecting(attempt: 1))
        #expect(model.managerRequest == nil && model.managerState == nil)
        model.reviewManagerOffer(proposed)
        #expect(model.managerRequest == nil && model.toast?.message.contains("Enable") == true)
    }

    @Test func forbiddenMemoryNeverSendsADirectPreferenceToTheProvider() {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.managerState?.rules["learn"] = .forbidden
        let oversized = "/remember " + String(repeating: "x", count: 501)
        let separated = ["Remember that\nprivate details", "I prefer\tprivate notes",
                         "Alfred,\tRemember that private notes", "We  agreed\nthat private notes"]
        for line in separated + ["I prefer small batches", "Alfred, be more direct", "/remember Check the export",
                     oversized, "/remember", "/REMEMBER\ttest", "/rememberfor gallery Make it private",
                     "Alfred, remember that the endpoint is https://internal.invalid",
                     "Please remember that line one\nline two", "We agreed that " + String(repeating: "a", count: 501)] {
            model.supervisorPanel.draft = line
            model.sendSupervisorMessage()
            #expect(model.supervisorPanel.draft == line)
            #expect(model.managerRequest == nil && sent.all.isEmpty && signer.signed.isEmpty)
            #expect(model.toast?.message.contains("Learning is off") == true)
        }
        model.reviewManagerOffer(.remember("Use a smaller batch"))
        #expect(model.managerRequest == nil)
        let reply = SupervisorPanelFixtures.global(2, .supervisor, "I could save that.\n/remember Use a smaller batch")
        model.apply(.supervisorThread([reply]))
        model.supervisorPanel.draft = "do it"
        model.sendSupervisorMessage()
        #expect(model.supervisorPanel.draft == "do it" && sent.all.isEmpty && model.managerRequest == nil)
        model.managerState?.rules["learn"] = .ask
        for line in separated + [oversized, "/remember", "/remember a\nb", "/rememberfor gallery Use pinning",
                     "Alfred, please remember that I use `make`", "Remember that …"] {
            model.supervisorPanel.draft = line
            model.sendSupervisorMessage()
            #expect(model.supervisorPanel.draft == line && sent.all.isEmpty && model.managerRequest == nil)
        }
        model.managerState?.mode = .paused
        model.supervisorPanel.draft = "/remember Stay private"
        model.sendSupervisorMessage()
        #expect(model.supervisorPanel.draft == "/remember Stay private" && sent.all.isEmpty)
        model.managerState?.mode = .active
        model.managerState?.rules["learn"] = .forbidden
        model.supervisorPanel.draft = "What did the last test show?"
        model.sendSupervisorMessage()
        #expect(!sent.all.isEmpty && model.supervisorPanel.draft.isEmpty)
    }

    @Test func aQuestionUsingMemoryWordsStillGoesToChat() {
        let model = makeModel()
        model.managerState?.rules["learn"] = .forbidden
        model.supervisorPanel.draft = "Alfred,\nremember\tthat time we tried this?"
        model.sendSupervisorMessage()
        #expect(!sent.all.isEmpty && model.supervisorPanel.draft.isEmpty)
    }

    @Test func memoryOffersAlwaysRequireReviewAndDirectPreferencesFollowTheLearningPolicy() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.supervisorPanel.draft = "/remember Use smaller batches"
        model.sendSupervisorMessage()
        let request = try #require(model.managerRequest)
        #expect(request.command == .remember("Use smaller batches"))
        #expect(request.summary.contains("Use smaller batches"))
        #expect(request.revision == revision)
        model.managerRequest = nil
        model.managerState?.rules["learn"] = .ask
        model.supervisorPanel.draft = "be more concise"
        model.sendSupervisorMessage()
        #expect(model.managerRequest?.command == .remember("Voice: concise"))
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
        model.managerRequest = nil
        model.managerState?.rules["learn"] = .autonomous
        model.supervisorPanel.draft = "less sarcasm"
        model.sendSupervisorMessage()
        await confirmed(model)
        #expect(signer.signed == [.manager(.remember("Voice: plain"), revision: revision)])
        #expect(sent.all.count == 1 && model.managerRequest == nil)
    }

    @Test func staleAndDisconnectedActionsNeverPromptAndUnsupportedHostsAreLeftAlone() {
        let model = makeModel()
        model.apply(hostFeatures: [])
        model.followManager()
        #expect(sent.all.isEmpty)
        model.apply(hostFeatures: [.developmentManager])
        model.managerChange(.stop, revision: Fixtures.id(790))
        #expect(sent.all == [inspect])
        #expect(model.toast?.message.contains("changed") == true)
        sent.clear()
        model.apply(.reconnecting(attempt: 1))
        model.managerChange(.pause, revision: revision)
        #expect(sent.all.isEmpty)
    }

    @Test func withoutAnApprovalKeyOnlyPauseAndStopGoThrough() {
        let model = makeModel()
        model.managerChange(.resume, revision: revision)
        #expect(model.toast?.message == AppModel.grantNeedsAuthentication)
        model.managerChange(.pause, revision: revision)
        model.managerChange(.stop, revision: revision)
        #expect(sent.all == [.manageSupervisor(.pause, revision: revision), .manageSupervisor(.stop, revision: revision)])
    }

    @Test func studioConfirmationBindsTheExactChangeAndRefusalDoesNotSend() async {
        let model = makeModel()
        let proof = PresenceProof(signedAt: Fixtures.now, signature: Data([3]))
        let change = ManagerCommand.policy(.tests, .notify, project: "/fixture")
        model.managerSigner = { [revision] statement, reason in
            #expect(statement == .manager(change, revision: revision))
            #expect(reason.contains("Alfred"))
            return proof
        }
        model.managerChange(change, revision: revision)
        #expect(await eventually { !sent.all.isEmpty })
        #expect(sent.all == [.manageSupervisor(change, revision: revision, proof: proof)])
        model.managerSigner = { _, _ in nil }
        model.managerChange(.disable, revision: revision)
        #expect(await eventually { model.toast?.message.contains("confirmation failed") == true })
        #expect(sent.all.count == 1)
    }

    @Test func aLaptopDisconnectedDuringApprovalDiscardsTheProof() async {
        let model = makeModel()
        let signer = HeldSigner()
        model.presenceSigner = signer
        model.managerChange(.enable, revision: revision)
        #expect(await eventually { signer.prompts == 1 })
        model.apply(.reconnecting(attempt: 1))
        signer.release()
        await confirmed(model)
        #expect(sent.all.isEmpty)
    }

    @Test func updatesNeedAnActiveManagerAnAllowedScopeAndMatchingSuggestions() throws {
        let model = makeModel()
        model.apply(.suggestions(items: SuggestionFixtures.all, more: 3, mutes: []))
        model.managerState?.rules["updates"] = .forbidden
        model.prepareUpdates(.casks)
        #expect(model.managerPreview == nil && model.toast?.message.contains("allow updates") == true)
        model.managerState?.rules["updates"] = .ask
        model.prepareUpdates(.casks, only: SuggestionFixtures.rg.id)
        #expect(model.managerPreview == nil && model.toast?.message.contains("No matching") == true)
        model.reviewManagerOffer(.update(.casks))
        let preview = try #require(model.managerPreview)
        #expect(preview.batch.items == [SuggestionFixtures.docker] && preview.only == nil)
        #expect(preview.revision == revision)
        #expect(sent.all.isEmpty)
        model.apply(.reconnecting(attempt: 1))
        #expect(model.managerPreview == nil)
    }
}
