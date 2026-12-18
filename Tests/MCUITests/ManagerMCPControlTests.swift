import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor @Observable
private final class MCPHostFixture {
    var state: ManagerState
    var changes: [MCPAccessChange] = []
    var visible = true
    let scope = ManagerMCPView.Scope()

    init(_ state: ManagerState) { self.state = state }

    var grant: MCPGrant? {
        guard case .enroll(let client) = changes.last else { return nil }
        return client
    }
}

private struct MCPFormFixture: View {
    let host: MCPHostFixture

    var body: some View {
        if host.visible {
            ManagerMCPView(state: host.state, paths: ["/fixture/gallery", "/fixture/local"],
                           change: { host.changes.append($0) }, scope: host.scope)
                .toggleStyle(.switch)
        }
    }
}

@MainActor
extension ManagerViewTests {
    @Test func mcpDraftSurvivesNavigationOnlyAtTheSameRevision() async throws {
        let model = makeModel()
        model.apply(.managerState(populatedState()))
        let root = try panel(ManagerView(model: model).pickerStyle(.segmented))
        var page = try await selectSection("MCP", in: root)
        func project() -> NSSegmentedControl? {
            views(NSSegmentedControl.self, in: page).first { $0.label(forSegment: 0) == "Choose a project" }
        }
        try #require(await appears { project() != nil })
        let picker = try #require(project())
        #expect(picker.label(forSegment: 1) == "/fixture/gallery")
        picker.selectedSegment = 1
        #expect(picker.sendAction(picker.action, to: picker.target))
        try await expectButtons([true], in: page)
        try await selectSection("Work", in: root)
        page = try await selectSection("MCP", in: root)
        try await expectButtons([true], in: page)
        #expect(project()?.selectedSegment == 1)
        model.managerState?.revision = UUID()
        try await expectButtons([false], in: page)
        #expect(project()?.selectedSegment == 0)
        #expect(sent.all.isEmpty)
    }

    @Test func mcpEnrollmentSeparatesQueuedDispatchManagedSessionsAndWorkerReports() async throws {
        let host = MCPHostFixture(populatedState())
        var running = try #require(host.state.jobs.first)
        running.phase = .running
        let queued = ManagerAssignment(project: running.project, objective: "Next", agent: .claude)
        let sibling = ManagerAssignment(project: "/fixture/local", objective: "Sibling", agent: .codex)
        host.state.jobs = [running, queued, sibling]
        host.state.owners["worker"] = .managed
        let root = try panel(MCPFormFixture(host: host))
        try await expectButtons([false], in: root)
        host.scope.project = running.project
        try await expectButtons([true], in: root)
        #expect(host.changes.isEmpty)
        try await click(0, in: root)
        let read = try #require(host.grant)
        #expect(read.project == running.project && read.role == .manager)
        #expect(read.controls.isEmpty && read.session == nil && read.assignment == nil)
        host.scope.assignment = queued.id
        root.layoutSubtreeIfNeeded()
        try await click(0, in: root)
        let dispatch = try #require(host.grant)
        #expect(dispatch.controls == [.start] && dispatch.assignment == queued.id && dispatch.session == nil)

        host.scope.assignment = running.id
        try await expectButtons([false], in: root)
        try #require(await appears { views(NSSwitch.self, in: root).count == 2 })
        let toggles = views(NSSwitch.self, in: root)
        for toggle in toggles { toggle.performClick(nil) }
        let hours = try #require(views(NSStepper.self, in: root).first)
        hours.doubleValue += hours.increment
        #expect(hours.sendAction(hours.action, to: hours.target))
        host.visible = false
        try #require(await appears { views(NSStepper.self, in: root).isEmpty })
        host.visible = true
        try await expectButtons([true], in: root)
        let earliest = Int(Date().timeIntervalSince1970) + 7200
        try await click(0, in: root)
        let manager = try #require(host.grant)
        #expect(manager.controls == [.send, .interrupt])
        #expect(manager.assignment == running.id && manager.session == "worker")
        #expect(manager.expires >= earliest && manager.expires <= Int(Date().timeIntervalSince1970) + 7200)

        host.scope.role = .worker
        try #require(await appears { host.scope.assignment == nil })
        try await expectButtons([false], in: root)
        host.scope.assignment = running.id
        try await click(0, in: root)
        let worker = try #require(host.grant)
        #expect(worker.role == .worker && worker.controls.isEmpty)
        #expect(worker.session == "worker" && worker.assignment == running.id)
        host.state.owners["worker"] = .manual
        try await expectButtons([false], in: root)
        host.scope.project = sibling.project
        try #require(await appears { host.scope.assignment == nil })
        #expect(host.changes.count == 4)
    }

    @Test func onlyTheAcknowledgedMCPKeyCanBeRevealedThenPermanentlyHiddenAndRevoked() async throws {
        let host = MCPHostFixture(populatedState())
        let assignment = try #require(host.state.jobs.first)
        host.scope.project = assignment.project
        let root = try panel(MCPFormFixture(host: host))
        try await click(0, in: root)
        let requested = try #require(host.grant)
        #expect(requested.publicKey.count == 32)
        // The signing key never leaves the view or appears in a snapshot or a test message.
        host.state.mcpClients = [MCPGrant(id: requested.id, publicKey: Data(repeating: 0, count: 32),
            role: .manager, project: requested.project, assignment: assignment.id, session: assignment.worker,
            controls: [.send], expires: requested.expires)]
        try await expectButtons([true, true], in: root)
        #expect(!views(NSStepper.self, in: root).isEmpty)
        host.state.mcpClients = [requested]
        try #require(await appears { views(NSStepper.self, in: root).isEmpty })
        let reveal = try #require(firstButton(in: root))
        try await click(0, in: root) // Reveal once.
        try #require(await appears { firstButton(in: root) !== reveal && buttons(in: root) == [true, true] })
        try await click(0, in: root) // Hide permanently.
        try #require(await appears { !views(NSStepper.self, in: root).isEmpty })
        #expect(host.changes.count == 1)
        try await click(1, in: root)
        #expect(host.changes == [.enroll(requested), .revoke(requested.id)])
        try await click(0, in: root)
        host.state.mcpClients = [try #require(host.grant)]
        try #require(await appears { views(NSStepper.self, in: root).isEmpty })
        host.visible = false
        try await expectButtons([], in: root)
        host.visible = true
        try #require(await appears { !views(NSStepper.self, in: root).isEmpty })
        #expect(host.changes.count == 3)
    }
}
