import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
extension ManagerViewTests {
    @Test func workStartsWithFourSectionsAndNoDisabledAssignmentForm() async throws {
        let model = makeModel()
        model.apply(.projects([ProjectInfo(name: "Gallery", path: "/fixture/gallery")]))
        sent.clear()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.managerState?.mode = .off
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let list = try #require(views(NSTableView.self, in: root).first { $0.style == .sourceList })
        #expect(list.numberOfRows == 5) // Four destinations and the Advanced disclosure.
        try await selectSection("Work", in: root)
        for mode in [ManagerMode.off, .paused, .stopped, .active] {
            model.managerState?.mode = mode
            await Task.yield()
            #expect(views(NSTextField.self, in: root).allSatisfy { !$0.isEditable })
            #expect(views(NSSwitch.self, in: root).isEmpty)
        }
        let picker = try #require(views(NSSegmentedControl.self, in: root).first { $0.segmentCount == 2 && $0.label(forSegment: 0) == "Choose a project" })
        #expect(picker.label(forSegment: 1) == "Gallery")
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
    }
}

@MainActor
extension ManagerViewTests {
    private var gallery: ProjectInfo { .init(name: "Gallery", path: "/fixture/gallery") }

    @Test func workChecksTheSelectedFolderThenReviewsAccessBeforeAllowingNewWork() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.apply(.projects([gallery, ProjectInfo(name: "Gallery", path: "/second/gallery")]))
        sent.clear()
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let page = try await selectSection("Work", in: root)
        try await expectButtons([], in: page)
        try await selectWorkProject("Gallery · /fixture/gallery", in: page)
        try await expectButtons([true], in: page)
        let queuedScan = queuedClick(0, in: page)
        try await selectWorkProject("Gallery · /second/gallery", in: page)
        queuedScan()
        await confirmed(model)
        #expect(model.sessions.isEmpty && sent.all.isEmpty && signer.signed.isEmpty)
        try await selectWorkProject("Gallery · /fixture/gallery", in: page)
        try await click(0, in: page)
        await confirmed(model)
        let check = ManagerCommand.inventory(.scanFolder(gallery.path))
        #expect(signer.signed == [.manager(check, revision: revision)])
        #expect(sent.all.count == 1)
        var state = try #require(model.managerState)
        let checkout = StudioResource(path: gallery.path, identity: "checked", evidence: [".git"], repository: true, lastSeen: Fixtures.now)
        state.inventory = StudioInventory()
        state.inventory?.scannedAt = Fixtures.now
        state.inventory?.resources = [checkout]
        state.revision = Fixtures.id(915)
        model.apply(.managerState(state))
        await Task.yield()
        try await click(0, in: page) // Review
        try await expectButtons([true, true], in: page)
        let oldCancel = queuedClick(0, in: page)
        let oldConfirmation = queuedClick(1, in: page)
        try await click(0, in: page) // Cancel
        try await expectButtons([true], in: page)
        try await click(0, in: page)
        try await expectButtons([true, true], in: page)
        oldCancel()
        oldConfirmation()
        await confirmed(model)
        #expect(signer.signed.count == 1 && sent.all.count == 1)
        try await click(1, in: page)
        await confirmed(model)
        let admit = ManagerCommand.inventory(.admit(checkout.id, provider: true))
        #expect(signer.signed.last == .manager(admit, revision: state.revision))
        #expect(signer.signed.count == 2 && sent.all.count == 2)
        #expect(views(NSSwitch.self, in: page).isEmpty)
        state.revision = Fixtures.id(916)
        state.inventory?.resources[0].status = .managed
        state.inventory?.resources[0].provider = true
        model.apply(.managerState(state))
        try await expectButtons([false], in: page)
        #expect(sent.all.count == 2)
        let entry = try #require(views(NSTextField.self, in: page).first { $0.isEditable })
        enter("  Check album sorting  ", in: entry)
        try await click(0, in: page)
        await confirmed(model)
        let task = ManagerTask(project: gallery.path, objective: "Check album sorting", agent: .claude)
        #expect(signer.signed.last == .manager(.assignList([task]), revision: state.revision))
        #expect(sent.all.count == 3)
    }

    @Test func workInvalidatesReviewsAndHeldApprovalsOnSelectionCheckoutRevisionOrLinkChanges() async throws {
        let model = makeModel()
        let signer = HeldSigner()
        model.presenceSigner = signer
        var state = populatedState()
        state.jobs = []
        model.apply(.managerState(state))
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let page = try await selectSection("Work", in: root)
        try await selectWorkProject("local", in: page)
        for index in 0...4 {
            try await expectButtons([true], in: page)
            try await click(0, in: page)
            try await expectButtons([true, true], in: page)
            let confirm = queuedClick(1, in: page)
            if index >= 3 {
                try await click(1, in: page)
                try #require(await appears { signer.prompts == 1 })
            }
            switch index {
            case 0, 3:
                try await selectWorkProject("gallery", in: page)
                try await expectButtons([false], in: page)
                try await selectWorkProject("local", in: page)
            case 1:
                let local = try #require(state.inventory?.resources.first)
                var replaced = StudioResource(path: local.path, identity: "replacement", evidence: [".git"],
                                              repository: true, lastSeen: Fixtures.now, id: local.id)
                replaced.status = .managed
                state.inventory?.resources[0] = replaced
                model.apply(.managerState(state))
            case 2:
                state.revision = Fixtures.id(917)
                model.apply(.managerState(state))
            default:
                model.apply(.reconnecting(attempt: 1))
                model.apply(.connected)
                model.apply(.managerState(state))
                sent.clear()
            }
            if index < 3 {
                try await expectButtons([true], in: page)
                confirm()
                await Task.yield()
                #expect(signer.prompts == 0)
            }
            signer.release()
            await confirmed(model)
            #expect(sent.all.isEmpty)
        }
    }

    @Test func workSidebarMovesByKeyboardAndCollapsesFromAnAdvancedPane() async throws {
        let model = makeModel()
        let expanded = ControlValue(false)
        let disclosure = try panel(ManagerView(model: model).advancedButton(expanded.binding))
        try await click(0, in: disclosure)
        #expect(expanded.value)
        try await click(0, in: disclosure)
        #expect(!expanded.value)
        let host = window(ManagerView(model: model))
        let root = try #require(host.contentView)
        let list = try await sidebar(in: root)
        try #require(list.numberOfRows == 5)
        try #require(host.makeFirstResponder(list))
        func arrow(_ right: Bool) throws {
            let key = right ? "\u{F703}" : "\u{F702}"
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                      timestamp: 0, windowNumber: host.windowNumber, context: nil,
                                                      characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                                                      keyCode: right ? 124 : 123))
            host.sendEvent(event)
        }
        try arrow(true)
        try #require(await appears { list.numberOfRows == 10 })
        for row in [1, 2, 3, 5, 6, 7, 8, 9] {
            host.sendEvent(ThreadCardKeyWindowTests.optionArrow(125, in: host, modifiers: []))
            try #require(await appears { list.selectedRow == row })
        }
        try arrow(false)
        try #require(await appears { list.numberOfRows == 5 })
        try #require(await appears { list.selectedRow == 0 })
        #expect(sent.all.isEmpty)
    }
}

@MainActor
struct ManagerViewTestsRenders {
    @Test(.testWindows) func workFitsALaptopInEachAppearance() async throws {
        let fixtures = ManagerViewTests()
        let gallery = ProjectInfo(name: "Gallery", path: "/fixture/gallery")
        for appearance in [ColorScheme.light, .dark] {
            let model = fixtures.makeModel()
            let draft = ManagerWorkDraft()
            let size = CGSize(width: 750, height: 560)
            let controller = NSHostingController(rootView: ManagerView(model: model, draft: draft)
                .background(Color(nsColor: .windowBackgroundColor))
                .transaction { $0.disablesAnimations = true; $0.animation = nil })
            controller.view.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            let host = TestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
            host.contentViewController = controller
            host.setContentSize(size)
            host.makeKeyAndOrderFront(nil)
            func capture(_ name: String) async throws {
                await Task.yield()
                let png = try #require(withoutAnimations { renderPNG(controller, size: size) })
                #expect(controller.view.bounds.width == size.width)
                if let directory = SnapshotPolicy.outputDirectory {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try png.write(to: directory.appendingPathComponent("work-\(name)-\(appearance).png"))
                }
            }
            try await fixtures.selectSection("Work", in: controller.view)
            try await capture("loading")
            model.apply(.projects([]))
            try await capture("empty")
            model.apply(.projects([gallery, ProjectInfo(name: "Website", path: "/fixture/web")]))
            fixtures.sent.clear()
            model.managerState?.mode = .off
            try await capture("off")
            model.managerState?.mode = .paused
            try await capture("paused")
            model.managerState?.mode = .active
            try await capture("initial")
            draft.path = gallery.path
            try await capture("check")
            var state = fixtures.populatedState()
            state.jobs = []
            state.inventory?.resources[1].status = .observed
            state.inventory?.resources[1].provider = false
            model.apply(.managerState(state))
            try await capture("found")
            draft.beginReview()
            try await capture("review")
            draft.cancel(try #require(draft.review))
            let observed = try #require(state.inventory?.resources[1])
            draft.sent(.inventory(.admit(observed.id, provider: true)), inventory: state.inventory)
            try await capture("recheck")
            model.apply(.managerState(fixtures.populatedState()))
            try await capture("ready")
            let long = String(repeating: "Photos and Stories ", count: 15)
            let path = "/fixture/" + String(repeating: "family/", count: 16) + long
            model.apply(.projects([.init(name: long, path: path)]))
            draft.path = path
            try await capture("long")
            model.apply(.projects([]))
            try await capture("removed")
            draft.path = gallery.path
            model.apply(.projects([gallery]))
            model.managerState?.rules["delegate"] = .forbidden
            try await capture("restricted")
            model.managerState?.inventory?.resources[1].status = .excluded
            try await capture("excluded")
            model.managerState?.inventory?.resources[1].status = .needsSetup
            try await capture("setup")
            model.apply(hostFeatures: [])
            try await capture("unsupported")
            model.apply(.reconnecting(attempt: 1))
            try await capture("disconnected")
            #expect(fixtures.sent.all.isEmpty)
        }
    }
}

@MainActor
extension ManagerViewTests {
    @Test func workIncludesManagedFoldersAndBlocksExcludedParentsOrIneligibleProjects() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        var state = populatedState()
        state.jobs = []
        let managed = try #require(state.inventory?.resources.last)
        let local = try #require(state.inventory?.resources.first)
        var parent = StudioResource(path: "/fixture", identity: "parent", evidence: ["Package.swift"], repository: false, lastSeen: Fixtures.now)
        parent.status = .excluded
        state.inventory?.resources.append(parent)
        let draft = ManagerWorkDraft()
        model.apply(.managerState(state))
        model.apply(.projects([gallery, gallery, .init(name: "Blog", path: "/fixture2/blog")]))
        sent.clear()
        let root = try panel(ManagerView(model: model, draft: draft))
        let page = try await selectSection("Work", in: root)
        func choices() -> [ManagerProject] { ManagerProject.choices(model.projects, state: state) }
        #expect(choices().map(\.path) == ["/fixture2/blog", managed.path, local.path])
        #expect(choices().map(\.access) == [.unchecked, .excluded, .excluded])
        draft.path = managed.path
        try await expectButtons([], in: page)
        state.inventory?.resources.removeLast()
        state.inventory?.resources[1].status = .excluded
        model.apply(.managerState(state))
        #expect(choices().map(\.access) == [.unchecked, .excluded, .review(local.id, local: true)])
        try await expectButtons([], in: page)
        state.inventory?.resources[1] = managed
        state.rules["delegate"] = .forbidden
        model.apply(.managerState(state))
        #expect(choices()[1].access == .forbidden)
        try await expectButtons([], in: page)
        state.inventory?.resources[1].status = .observed
        state.inventory?.resources[1].provider = false
        model.apply(.managerState(state))
        #expect(choices()[1].access == .forbidden)
        await Task.yield()
        #expect(buttons(in: page).isEmpty)
        state.inventory?.resources[1] = managed
        state.rules = [:]
        model.apply(.managerState(state))
        try await expectButtons([false], in: page)
        model.apply(.projects([.init(name: "Gallery", path: managed.path, hasGit: false)]))
        #expect(choices().first?.access == .noGit)
        try await expectButtons([], in: page)
        for path in ["relative", "/", "/Volumes/network/gallery", "/fixture/.private", "/fixture/\nexport", "/" + String(repeating: "é", count: 384)] {
            model.apply(.projects([.init(name: "Unsafe", path: path)]))
            draft.path = path
            #expect(choices()[0].access == .unsupported)
            await Task.yield()
            #expect(buttons(in: page).isEmpty)
        }
        model.apply(.projects([]))
        try await expectButtons([], in: page)
        #expect(sent.all.isEmpty && signer.signed.isEmpty)
    }

    @Test func workExplainsRechecksAndOnlyConfirmsAnExplicitLocalUpgrade() async throws {
        let model = makeModel()
        let proof = PresenceProof(signedAt: Fixtures.now, signature: Data([2]))
        model.managerSigner = { _, _ in proof }
        var state = populatedState()
        state.automaticSessions = nil
        state.jobs = []
        state.inventory?.resources[1].status = .unavailable
        let local = try #require(state.inventory?.resources.first)
        state.health = AlfredHealth(sampledAt: Fixtures.now, host: [], projects: [
            .init(id: local.id, issues: ["Possible conflict"], checked: true)
        ], decisions: [], routine: 0)
        let approval = Fixtures.decision(1, session: "s-7f3a", headline: "Review", detail: "swift test", age: 5)
        model.apply(.event(seq: 1, .snapshot(sessions: Fixtures.sessions, pending: [approval])))
        model.apply(.managerState(state))
        model.apply(.projects([gallery]))
        sent.clear()
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let page = try await selectSection("Work", in: root)
        try await selectWorkProject("Gallery", in: page)
        for status in [StudioResource.Status.unavailable, .needsSetup] {
            state.inventory?.resources[1].status = status
            model.apply(.managerState(state))
            #expect(ManagerProject.choices(model.projects, state: state).first?.access == (status == .unavailable ? .unavailable : .needsSetup))
            try await expectButtons([true], in: page)
        }
        state.inventory?.resources.removeLast()
        state.health = AlfredHealth(sampledAt: Fixtures.now, host: [], projects: [], decisions: ["Major upgrade"], routine: 0)
        model.apply(.managerState(state))
        await Task.yield()
        try await click(0, in: page)
        let scan = ClientMessage.manageSupervisor(.inventory(.scanFolder(gallery.path)), revision: revision, proof: proof)
        try #require(await appears { sent.all == [scan] })
        state.inventory?.scannedAt = Fixtures.now
        state.revision = Fixtures.id(953)
        model.apply(.managerState(state))
        await Task.yield()
        state.inventory?.truncated = true
        model.apply(.managerState(state))
        await Task.yield()
        try await selectWorkProject("local", in: page)
        try await click(0, in: page)
        try await expectButtons([true, true], in: page)
        #expect(sent.all == [scan])
        try await click(1, in: page)
        let grant = ClientMessage.manageSupervisor(.inventory(.admit(local.id, provider: true)), revision: state.revision, proof: proof)
        try #require(await appears { sent.all == [scan, grant] })
    }
}

@MainActor
extension ManagerViewTests {
    @Test func failedAdmissionCanRecheckTheExactFolderAndReviewItsReplacement() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        var state = populatedState()
        state.jobs = []
        let old = StudioResource(path: gallery.path, identity: "old", evidence: [".git"], repository: true, lastSeen: Fixtures.now)
        state.inventory?.resources = [old]
        model.apply(.projects([gallery]))
        model.apply(.managerState(state))
        sent.clear()
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let page = try await selectSection("Work", in: root)
        try await selectWorkProject("Gallery", in: page)
        try await click(0, in: page)
        try await click(1, in: page)
        await confirmed(model)
        let admit = ManagerCommand.inventory(.admit(old.id, provider: true))
        #expect(signer.signed == [.manager(admit, revision: revision)])
        model.apply(.error("Manager state changed. Refresh and try again."))
        try await expectButtons([true, true], in: page)
        try await click(1, in: page) // Check folder again
        await confirmed(model)
        let scan = ManagerCommand.inventory(.scanFolder(gallery.path))
        #expect(signer.signed.last == .manager(scan, revision: revision))
        let replacement = StudioResource(path: gallery.path, identity: "new", evidence: [".git"], repository: true, lastSeen: Fixtures.now)
        state.inventory?.resources = [replacement]
        state.inventory?.scannedAt = Fixtures.now
        state.revision = Fixtures.id(985)
        model.apply(.managerState(state))
        // The previous review button is still mounted until SwiftUI receives
        // the replacement. Its queued action is intentionally stale.
        await Task.yield()
        try await expectButtons([true], in: page)
        try await click(0, in: page)
        try await expectButtons([true, true], in: page)
        #expect(sent.all.count == 2)
        try await click(1, in: page)
        await confirmed(model)
        #expect(signer.signed.last == .manager(.inventory(.admit(replacement.id, provider: true)), revision: state.revision))
        #expect(sent.all.count == 3)
    }

    @Test func firstFolderCheckNeedsAConfirmedScanAndANewTimestampBeforeReportingFailure() async throws {
        let model = makeModel()
        let draft = ManagerWorkDraft()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.apply(.projects([gallery]))
        sent.clear()
        let page = try await selectSection("Work", in: panel(ManagerView(model: model, draft: draft).pickerStyle(.segmented)))
        try await selectWorkProject("Gallery", in: page)
        var inventory = StudioInventory()
        inventory.scannedAt = Fixtures.now
        signer.declines = true
        try await click(0, in: page)
        await confirmed(model)
        #expect(!draft.scanCompleted(nil) && !draft.scanCompleted(inventory))
        #expect(sent.all.isEmpty)
        let held = HeldSigner()
        model.presenceSigner = held
        try await click(0, in: page)
        try #require(await appears { held.prompts == 1 })
        #expect(!draft.scanCompleted(nil) && !draft.scanCompleted(inventory))
        held.release()
        await confirmed(model)
        #expect(sent.all.count == 1 && !draft.scanCompleted(nil))
        #expect(!draft.scanCompleted(StudioInventory()))
        #expect(draft.scanCompleted(inventory))
        model.managerState?.inventory = inventory
        model.presenceSigner = signer
        signer.declines = false
        await Task.yield()
        try await click(0, in: page)
        await confirmed(model)
        #expect(!draft.scanCompleted(inventory))
        inventory.scannedAt = Fixtures.now.addingTimeInterval(1)
        #expect(draft.scanCompleted(inventory))
    }

    @Test func authorityKeepsAllControlsForAnAdmittedProjectWithDelegateForbidden() async throws {
        let model = makeModel()
        var state = populatedState()
        let admitted = try #require(state.inventory?.resources.first { $0.provider })
        state.rules["delegate|" + admitted.path] = .forbidden
        model.apply(.managerState(state))
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let page = try await selectSection("Authority", in: root)
        func controls() -> [NSSegmentedControl] { views(NSSegmentedControl.self, in: page) }
        let scope = try #require(controls().first { $0.label(forSegment: 0) == "All projects" })
        let labels = (0..<scope.segmentCount).compactMap { scope.label(forSegment: $0) }
        #expect(labels == ["All projects", admitted.path])
        scope.selectedSegment = try #require(labels.firstIndex(of: admitted.path))
        #expect(scope.sendAction(scope.action, to: scope.target))
        try #require(await appears {
            let levels = controls().filter { $0.segmentCount == ManagerAuthority.allCases.count }
            return levels.count == ManagerCapability.allCases.count && levels.first?.selectedSegment == 0
                && levels.filter(\.isEnabled).count == 5
        })
        #expect(sent.all.isEmpty)
    }

    @Test func authorityLetsTheOwnerReviewDelegateAtAskWithoutGrantingProviderAccess() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        var state = populatedState()
        let local = try #require(state.inventory?.resources.first)
        state.jobs = []
        state.rules["delegate|" + local.path] = .forbidden
        let observed = StudioResource(path: "/fixture/observed", identity: "seen", evidence: [".git"], repository: true, lastSeen: Fixtures.now)
        state.inventory?.resources.append(observed)
        state.rules["delegate|" + observed.path] = .forbidden
        model.apply(.projects([.init(name: "Seen", path: observed.path)]))
        model.apply(.managerState(state))
        sent.clear()
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        let restricted = try await selectSection("Work", in: root)
        try await selectWorkProject("local", in: restricted)
        try await expectButtons([], in: restricted)
        let page = try await selectSection("Authority", in: root)
        func controls() -> [NSSegmentedControl] { views(NSSegmentedControl.self, in: page) }
        let scope = try #require(controls().first { $0.label(forSegment: 0) == "All projects" })
        let labels = (0..<scope.segmentCount).compactMap { scope.label(forSegment: $0) }
        #expect(labels.contains(observed.path))
        scope.selectedSegment = try #require(labels.firstIndex(of: local.path))
        #expect(scope.sendAction(scope.action, to: scope.target))
        func restriction() -> NSSegmentedControl? {
            controls().first { $0.segmentCount == 2 && $0.label(forSegment: 0) == "Forbidden" }
        }
        try #require(await appears { restriction() != nil })
        let delegate = try #require(restriction())
        #expect(delegate.label(forSegment: 1) == "Ask")
        delegate.selectedSegment = 1
        #expect(delegate.sendAction(delegate.action, to: delegate.target))
        try await expectButtons([true, true], in: page)
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
        try await click(0, in: page)
        await confirmed(model)
        #expect(signer.signed == [.manager(.policy(.delegate, .ask, project: local.path), revision: revision)])
        state.rules["delegate|" + local.path] = .ask
        state.revision = Fixtures.id(986)
        model.apply(.managerState(state))
        try #require(await appears { restriction()?.selectedSegment == 1 })
        let work = try await selectSection("Work", in: root)
        try await expectButtons([true], in: work)
        try await click(0, in: work)
        try await expectButtons([true, true], in: work)
        #expect(sent.all.count == 1)
        state.rules["delegate"] = .forbidden
        state.revision = Fixtures.id(987)
        model.apply(.managerState(state))
        try await expectButtons([], in: work)
        let blocked = try await selectSection("Authority", in: root)
        try #require(await appears {
            views(NSSegmentedControl.self, in: blocked).contains { $0.label(forSegment: 0) == "All projects" && $0.segmentCount == 3 }
        })
        #expect(sent.all.count == 1)
    }
}
