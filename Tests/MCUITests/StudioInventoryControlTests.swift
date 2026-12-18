import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

private struct OpenInventory: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.content }
}

@MainActor
extension ManagerViewTests {
    @Test func healthRendersIncompleteProjectsAndSkipsRemovedCheckouts() throws {
        var state = populatedState()
        let projects = try #require(state.inventory?.resources)
        func check(_ sample: ManagerState) throws {
            let root = try panel(VStack { AlfredHealthSection(state: sample) }.disclosureGroupStyle(OpenInventory()))
            #expect(root.fittingSize.height > 0)
            #expect(buttons(in: root).isEmpty)
        }
        try check(state)
        state.health = AlfredHealth(sampledAt: Fixtures.now, host: ["Disk pressure"], projects: [
            .init(id: projects[0].id, issues: ["Unresolved conflict"], checked: true),
            .init(id: projects[1].id, issues: [], checked: false),
            .init(id: Fixtures.id(11), issues: ["Removed checkout"], checked: false)
        ], decisions: ["Major upgrade"], routine: 1)
        try check(state)
        state.rules["updates"] = .autonomous
        state.routineUpdates = true
        try check(state)
        state.mode = .paused
        try check(state)
        #expect(sent.all.isEmpty)
    }

    @Test func maintenanceConsentRequiresASeparateReviewOnTheSameRevision() async throws {
        let model = makeModel()
        let signer = FakePresenceSigner()
        model.presenceSigner = signer
        model.apply(hostFeatures: [.developmentManager, .automaticUpdates])
        var state = populatedState()
        state.rules["updates"] = .autonomous
        model.apply(.managerState(state))
        let root = try panel(ManagerView(model: model))
        let policy = try await selectSection("Authority", in: root)
        try await expectButtons([true], in: policy)
        try await click(0, in: policy)
        try await expectButtons([true, true, true], in: policy)
        model.apply(hostFeatures: [.developmentManager])
        try await expectButtons([], in: policy)
        model.apply(hostFeatures: [.developmentManager, .automaticUpdates])
        try await expectButtons([true], in: policy)
        try await click(0, in: policy)
        try await expectButtons([true, true, true], in: policy)
        state.revision = Fixtures.id(733)
        model.apply(.managerState(state))
        try await expectButtons([true], in: policy)
        try await click(0, in: policy)
        try await click(2, in: policy)
        try await expectButtons([true], in: policy)
        #expect(signer.signed.isEmpty && sent.all.isEmpty)
        try await click(0, in: policy)
        try await click(1, in: policy)
        await confirmed(model)
        #expect(signer.signed == [.manager(.automaticUpdates(.autonomous), revision: state.revision)])
        #expect(sent.all.count == 1)
    }

    @Test func memoryWithUnknownScopeAllowsOnlyRemoval() async throws {
        var commands: [ManagerCommand] = []
        let root = try panel(VStack { AlfredMemorySection(state: populatedState()) { commands.append($0) } })
        try await expectButtons([true, true, false], in: root)
        try await click(1, in: root)
        #expect(commands == [.forget(0)])
    }

    @Test func studioScanRequiresAnAbsoluteFolderAndDoesNotAdmitDiscoveries() async throws {
        var inventory = try #require(populatedState().inventory)
        inventory.scannedAt = Fixtures.now
        inventory.truncated = true
        var sent: [InventoryCommand] = []
        let empty = StudioInventoryView(inventory: nil) { sent.append($0) }
        try await expectButtons([true, false], in: panel(empty.disclosureGroupStyle(OpenInventory())))
        let view = StudioInventoryView(inventory: inventory) { sent.append($0) }
        let root = try panel(view.disclosureGroupStyle(OpenInventory()))
        try await expectButtons([true, false], in: root)
        let field = try #require(views(NSTextField.self, in: root).first { $0.isEditable })
        for invalid in ["fixture", "/" + String(repeating: "é", count: 384)] {
            enter("/fixture", in: field)
            try await expectButtons([true, true], in: root)
            enter(invalid, in: field)
            try await expectButtons([true, false], in: root)
        }
        #expect(sent.isEmpty)
        try await click(0, in: root)
        enter("/fixture", in: field)
        try await click(1, in: root)
        #expect(sent == [.scan, .scanFolder("/fixture")])
    }

    @Test func studioAdmissionSeparatesLocalChecksFromProviderAccess() async throws {
        let selection = ControlValue<StudioResource?>(nil)
        let presenting = reviewPresented(selection.binding)
        var sent: [InventoryCommand] = []
        let inventory = try #require(populatedState().inventory)
        let view = StudioInventoryView(inventory: inventory) { sent.append($0) }
        var checkout = try #require(inventory.resources.first)
        checkout.status = .observed
        let access = try panel(VStack { view.access(checkout, selection: selection.binding) })
        try await click(0, in: access)
        #expect(presenting.wrappedValue && selection.value == checkout && sent.isEmpty)
        let review = try panel(VStack { view.warning(checkout); view.choices(checkout) })
        try await click(2, in: review)
        presenting.wrappedValue = false
        #expect(selection.value == nil && sent.isEmpty)
        try await click(0, in: access)
        try await click(0, in: review)
        #expect(sent == [.admit(checkout.id, provider: false)])
        presenting.wrappedValue = false
        try await click(0, in: access)
        try await click(1, in: review)
        #expect(sent.last == .admit(checkout.id, provider: true))
        try await click(1, in: access)
        checkout.status = .excluded
        let excluded = try panel(VStack { view.access(checkout, selection: selection.binding) })
        try await click(0, in: excluded)
        #expect(buttons(in: excluded).count == 2)
        checkout.status = .unavailable
        let unavailable = try panel(VStack { view.access(checkout, selection: selection.binding) })
        try await click(1, in: unavailable)
        #expect(buttons(in: unavailable).count == 2)
        #expect(sent == [.admit(checkout.id, provider: false), .admit(checkout.id, provider: true),
                         .exclude(checkout.id), .include(checkout.id), .forget(checkout.id)])
    }
}
