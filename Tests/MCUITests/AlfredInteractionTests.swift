import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// Keep the same editor mounted across changes from the Studio.
private struct MemoryPanel: View {
    let model: AppModel
    let send: (ManagerCommand) -> Void

    var body: some View {
        VStack {
            if let state = model.managerState {
                AlfredMemorySection(state: state, send: send)
                    // This style exposes the real picker as an AppKit control.
                    .pickerStyle(.segmented)
            }
        }
    }
}

@MainActor
extension ManagerViewTests {
    private func memoryEditor() -> AppModel {
        let model = makeModel()
        var state = populatedState()
        state.learned = []
        model.apply(.managerState(state))
        return model
    }

    private func field(in root: NSView) throws -> NSTextField {
        try #require(views(NSTextField.self, in: root).first { $0.isEditable })
    }

    private func selectScope(_ index: Int, in root: NSView) async throws {
        let picker = try #require(views(NSSegmentedControl.self, in: root).first)
        try #require(picker.segmentCount == 2)
        #expect(picker.label(forSegment: 0) == "All projects")
        #expect(picker.label(forSegment: 1) == "/fixture/gallery")
        picker.selectedSegment = index
        #expect(picker.sendAction(picker.action, to: picker.target))
        await Task.yield()
    }

    @Test func alfredMemoryKeepsANewDraftUntilItsOwnConfirmation() async throws {
        let model = memoryEditor()
        var commands: [ManagerCommand] = []
        let root = try panel(MemoryPanel(model: model) { commands.append($0) })
        try await expectButtons([true, false], in: root)
        let edit = try field(in: root)
        for invalid in [String(repeating: "é", count: 251), "One\nTwo", "   "] {
            enter("Valid", in: edit)
            try await expectButtons([true, true], in: root)
            enter(invalid, in: edit)
            try await expectButtons([true, false], in: root)
        }
        let original = "Show warnings"
        let next = "Use smaller batches"
        enter(original, in: edit)
        try await click(1, in: root)
        #expect(edit.stringValue == original)
        enter(next, in: edit)
        var state = try #require(model.managerState)
        state.learned = [original]
        state.memoryDetails = [AlfredMemoryInfo.digest(original): .init(project: nil, source: revision, confirmed: Fixtures.now)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true], in: root)
        #expect(try field(in: root).stringValue == next)
        try await click(4, in: root)
        #expect(commands == [.remember(original), .remember(next)])
        state.learned.append(next)
        state.memoryDetails?[AlfredMemoryInfo.digest(next)] = .init(project: nil, source: Fixtures.id(733), confirmed: Fixtures.now)
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true, true, true, false], in: root)
        #expect(try field(in: root).stringValue.isEmpty)

        // A duplicate is rejected by the Studio. An unrelated deletion is no receipt.
        enter(next, in: try field(in: root))
        try await click(7, in: root)
        state.learned.removeFirst()
        state.memoryDetails?[AlfredMemoryInfo.digest(original)] = nil
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true], in: root)
        #expect(try field(in: root).stringValue == next)
    }

    @Test func alfredProjectMemoryStaysLocalWhenAccessChanges() async throws {
        let model = memoryEditor()
        var state = try #require(model.managerState)
        let project = try #require(state.inventory?.resources.last)
        var commands: [ManagerCommand] = []
        let root = try panel(MemoryPanel(model: model) { commands.append($0) })
        try await expectButtons([true, false], in: root)
        try await selectScope(1, in: root)
        let text = "Keep the gallery private"
        enter(text, in: try field(in: root))
        try await expectButtons([true, true], in: root)
        let inventory = state.inventory
        state.inventory = nil
        model.apply(.managerState(state))
        try await expectButtons([true, false], in: root)
        state.rules["learn"] = .forbidden
        model.apply(.managerState(state))
        try await expectButtons([true], in: root)
        state.rules["learn"] = .ask
        model.apply(.managerState(state))
        // SwiftUI can reinsert the editor before or after Reset in AppKit's view tree.
        try #require(await appears { buttons(in: root).count == 2 && buttons(in: root).contains(false) })
        let remember = try #require(buttons(in: root).firstIndex(of: false))
        #expect(try field(in: root).stringValue == text)
        state.inventory = inventory
        model.apply(.managerState(state))
        try await click(remember, in: root)
        #expect(commands == [.rememberFor(project.id, text)])
        try await selectScope(0, in: root)
        state.learned = [text]
        state.memoryDetails = [AlfredMemoryInfo.digest(text): .init(project: project, source: revision, confirmed: Fixtures.now)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true], in: root)
        #expect(try field(in: root).stringValue == text)
    }

    @Test func alfredProjectConfirmationNeedsTheSelectedProject() async throws {
        let model = memoryEditor()
        var state = try #require(model.managerState)
        let project = try #require(state.inventory?.resources.last)
        let draft = "  Preview  locally  "
        let saved = "Preview locally"
        var commands: [ManagerCommand] = []
        let root = try panel(MemoryPanel(model: model) { commands.append($0) })
        try await expectButtons([true, false], in: root)
        try await selectScope(1, in: root)
        enter(draft, in: try field(in: root))
        try await click(1, in: root)
        #expect(commands == [.rememberFor(project.id, draft)])
        state.learned = [saved]
        state.memoryDetails = [AlfredMemoryInfo.digest(saved): .init(project: nil, source: revision, confirmed: Fixtures.now)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true], in: root)
        #expect(try field(in: root).stringValue == draft)
        state.learned = []
        state.memoryDetails = nil
        model.apply(.managerState(state))
        try await expectButtons([true, true], in: root)
        try await click(1, in: root)
        state.learned = [saved]
        state.memoryDetails = [AlfredMemoryInfo.digest(saved): .init(project: project, source: Fixtures.id(769), confirmed: Fixtures.now)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, false], in: root)
        #expect(try field(in: root).stringValue.isEmpty)
    }

    @Test func alfredCorrectionRequiresTheOriginalSourceAndTheRightReceipt() async throws {
        let model = memoryEditor()
        var commands: [ManagerCommand] = []
        var state = try #require(model.managerState)
        let project = try #require(state.inventory?.resources.last)
        let note = "Publish on Thursday"
        let replacement = "Publish on Friday"
        let key = AlfredMemoryInfo.digest(note)
        state.learned = [note]
        state.memoryDetails = [key: .init(project: project, source: revision, confirmed: Fixtures.now, pinned: true)]
        model.apply(.managerState(state))
        let root = try panel(MemoryPanel(model: model) { commands.append($0) })
        try await click(1, in: root) // Unpin
        try await click(2, in: root) // Correct
        try await expectButtons([true, true, true, true, false, true], in: root)
        enter(replacement, in: try field(in: root))
        try await expectButtons([true, true, true, true, true, true], in: root)
        state.inventory?.resources[1].provider = false
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, false, true], in: root)
        state.inventory?.resources[1].provider = true
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, true, true], in: root)
        let changed = Fixtures.id(770)
        state.memoryDetails?[key]?.source = changed
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, false, true], in: root)
        #expect(try field(in: root).stringValue == replacement)
        try await click(5, in: root)
        try await click(2, in: root)
        try await expectButtons([true, true, true, true, false, true], in: root)
        enter(replacement, in: try field(in: root))
        try await click(4, in: root)
        #expect(commands == [.pinMemory(0, false), .correctMemory(0, replacement)])
        state.learned = [replacement]
        let receipt = AlfredMemoryInfo.digest(replacement)
        state.memoryDetails = [receipt: .init(project: project, source: Fixtures.id(771), confirmed: Fixtures.now, supersedes: revision)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, true, false, true], in: root)
        #expect(try field(in: root).stringValue == replacement)
    }

    @Test func alfredVoiceChoicesCanBeCorrectedOrForgottenButNeverPinned() async throws {
        let model = memoryEditor()
        var commands: [ManagerCommand] = []
        var state = try #require(model.managerState)
        let note = "Voice: concise"
        let replacement = "Voice: detailed"
        state.learned = [note]
        state.memoryDetails = [AlfredMemoryInfo.digest(note): .init(project: nil, source: revision, confirmed: Fixtures.now)]
        model.apply(.managerState(state))
        let root = try panel(MemoryPanel(model: model) { commands.append($0) })
        try await expectButtons([true, true, true, false], in: root)
        try await click(1, in: root)
        try await expectButtons([true, true, true, false, true], in: root)
        enter(replacement, in: try field(in: root))
        try await click(3, in: root)
        state.learned = [replacement]
        state.memoryDetails = [AlfredMemoryInfo.digest(replacement):
            .init(project: nil, source: Fixtures.id(888), confirmed: Fixtures.now, supersedes: revision)]
        model.apply(.managerState(state))
        try await expectButtons([true, true, true, false], in: root)
        #expect(try field(in: root).stringValue.isEmpty)
        state.rules["learn"] = .forbidden
        model.apply(.managerState(state))
        try await expectButtons([true, true], in: root)
        try await click(1, in: root)
        #expect(commands == [.correctMemory(0, replacement), .forget(0)])
    }

    @Test func alfredOfferButtonOpensReviewWithoutSendingOrReplacingTheDraft() async throws {
        let model = makeModel()
        let reply = SupervisorPanelFixtures.global(2, .supervisor, "A suggestion\n/remember Show warnings")
        model.apply(.supervisorThread([reply]))
        model.supervisorPanel.draft = "Continue the review"
        let root = try panel(SupervisorPanelComposer(model: model, panel: model.supervisorPanel))
        try #require(await appears { sent.all == [inspect] })
        try await expectButtons([true], in: root)
        try await click(0, in: root)
        #expect(model.managerRequest?.command == .remember("Show warnings"))
        #expect(model.managerRequest?.revision == revision)
        #expect(model.supervisorPanel.draft == "Continue the review")
        #expect(sent.all == [inspect])
        model.managerRequest = nil
        let editor = try #require(views(ComposerTextView.self, in: root).first)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(sent.all.last == .sendSupervisorMessage(text: "Continue the review", context: model.supervisorMessageContext))
        #expect(model.managerRequest == nil)
        model.setSupervisorDoctor(true)
        try await expectButtons([], in: root)
    }

    @Test func alfredProjectPickerKeepsBothDraftsAcrossFeatureChanges() async throws {
        let model = makeModel()
        var state = populatedState()
        let project = try #require(state.inventory?.resources.last)
        state.rules["learn"] = .autonomous
        model.apply(.managerState(state))
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.openProject(project.path)
        let page = try #require(model.projectPage)
        let root = try panel(ProjectThreadColumn(model: model, page: page))
        func select(_ index: Int) async throws {
            let picker = try #require(views(NSSegmentedControl.self, in: root).first)
            #expect(picker.label(forSegment: 0) == "Alfred")
            #expect(picker.label(forSegment: 1) == "Project thread")
            picker.selectedSegment = index
            #expect(picker.sendAction(picker.action, to: picker.target))
            await Task.yield()
        }
        func editor(_ draft: String) async throws -> ComposerTextView {
            try #require(await appears { views(ComposerTextView.self, in: root).first?.string == draft })
            return try #require(views(ComposerTextView.self, in: root).first)
        }
        let message = "Remember that reviews use fixtures"
        let shared = try await editor("")
        shared.insertText(message, replacementRange: shared.selectedRange())
        #expect(model.supervisorPanel.draft == message)
        try await select(1)
        let local = try await editor("")
        let note = "Discuss a project idea"
        local.insertText(note, replacementRange: local.selectedRange())
        #expect(page.draft == note && !model.usesSharedAlfred)
        model.apply(hostFeatures: [])
        try #require(await appears { views(NSSegmentedControl.self, in: root).isEmpty })
        _ = try await editor(note)
        model.apply(hostFeatures: [.developmentManager])
        try #require(await appears { views(NSSegmentedControl.self, in: root).first?.selectedSegment == 1 })
        try await select(0)
        let restored = try await editor(message)
        #expect(model.usesSharedAlfred && page.draft == note)
        restored.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await confirmed(model)
        #expect(signer.signed == [.manager(.rememberFor(project.id, "reviews use fixtures"), revision: revision)])
        #expect(model.supervisorPanel.draft.isEmpty && page.draft == note)

        let voice = try await editor("")
        voice.insertText("Be more direct", replacementRange: voice.selectedRange())
        voice.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await confirmed(model)
        #expect(signer.signed.last == .manager(.remember("Voice: direct"), revision: revision))
    }
}
