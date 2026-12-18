import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

// Keep sheet and menu builders under SwiftUI observation like the root window.
private struct ReviewContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

@MainActor
extension ManagerViewTests {
    @Test func aRemovedPolicyScopeCannotTurnIntoAGlobalApproval() async throws {
        let model = makeModel()
        var state = populatedState()
        model.apply(.managerState(state))
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        var page = try await selectSection("Authority", in: root)
        func controls() -> [NSSegmentedControl] { views(NSSegmentedControl.self, in: page) }
        try #require(await appears { controls().count > 1 })
        let scope = try #require(controls().first { $0.label(forSegment: 0) == "All projects" })
        #expect(scope.label(forSegment: 1) == "/fixture/gallery")
        scope.selectedSegment = 1
        #expect(scope.sendAction(scope.action, to: scope.target))
        try #require(await appears { controls().contains { !$0.isEnabled } })
        let level = try #require(controls().first { $0.segmentCount == 4 && $0.isEnabled })
        level.selectedSegment = 1
        #expect(level.sendAction(level.action, to: level.target))
        try await expectButtons([true, true], in: page)
        try await selectSection("Sessions", in: root)
        page = try await selectSection("Authority", in: root)
        try await expectButtons([true, true], in: page)
        #expect(sent.all.isEmpty)
        state.revision = Fixtures.id(736)
        state.inventory?.resources.removeAll { $0.path == "/fixture/gallery" }
        model.apply(.managerState(state))
        try await expectButtons([], in: page)
        let removed = try #require(controls().first { $0.label(forSegment: 0) == "All projects" })
        #expect(removed.selectedSegment == 1)
        #expect(controls().filter { $0.segmentCount == 4 }.allSatisfy { !$0.isEnabled })
        #expect(sent.all.isEmpty)
    }

    @Test func alfredReviewsOnlyTheCurrentActionAndCancelNeverSigns() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        let root = RootView(model: model, terminalHost: nil)
        model.reviewManagerOffer(.remember("Keep the audit log"))
        let old = try #require(model.managerRequest)
        let first = try panel(ReviewContent { root.managerConfirmation(old) })
        try await expectButtons([true, true], in: first)
        model.reviewManagerOffer(.remember("Show a summary first"))
        try await expectButtons([false, false], in: first)
        let replacement = try #require(model.managerRequest)
        let second = try panel(ReviewContent { root.managerConfirmation(replacement) })
        try await click(0, in: second)
        #expect(model.managerRequest == nil && signer.signed.isEmpty)
        model.reviewManagerOffer(.remember("Show a summary first"))
        let current = try #require(model.managerRequest)
        let last = try panel(ReviewContent { root.managerConfirmation(current) })
        try await click(1, in: last)
        await confirmed(model)
        #expect(model.managerRequest == nil)
        #expect(signer.signed == [.manager(.remember("Show a summary first"), revision: revision)])
        #expect(sent.all.count == 1)
        try await expectButtons([false, false], in: last)
    }

    @Test func aChangedCaskListDisablesRunUntilThereIsAFreshPreview() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        let parent = RootView(model: model, terminalHost: nil)
        let cask = SuggestionFixtures.docker
        let other = SuggestionFixtures.item(.brewCask, "sample", title: "Update sample",
                                            action: .copyCommand(["brew", "upgrade", "--cask", "sample"]))
        model.apply(.suggestions(items: [cask], more: 0, mutes: []))
        let menu = ManagerUpdatesMenu(model: model)
        let choices = try panel(ReviewContent { VStack { menu.choices } })
        try await expectButtons([true, true], in: choices)
        try await click(0, in: choices)
        let first = try #require(model.managerPreview)
        #expect(first.only == nil && first.batch.items == [cask])
        let firstSheet = parent.updateConfirmation(first)
        let all = try panel(ReviewContent { firstSheet.runButton })
        try await expectButtons([true], in: all)
        model.apply(.suggestions(items: [cask, other], more: 0, mutes: []))
        try await expectButtons([false], in: all)
        try await expectButtons([true, true, true], in: choices)
        try await click(1, in: choices)
        let preview = try #require(model.managerPreview)
        #expect(preview.only == cask.id && preview.batch.items == [cask])
        #expect(sent.all.isEmpty && signer.signed.isEmpty)
        let one = try panel(parent.updateConfirmation(preview).runButton)
        try await click(0, in: one)
        await confirmed(model)
        let command = ManagerCommand.update(.casks, only: cask.id, digest: preview.id)
        #expect(signer.signed == [.manager(command, revision: revision)])
        #expect(sent.all.count == 1)
    }
}
