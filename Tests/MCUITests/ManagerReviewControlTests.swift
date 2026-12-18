import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
extension ManagerViewTests {
    @Test func deploymentReviewBindsTheCandidateAndDisablesStaleConfirmations() async throws {
        let target = DeploymentTarget(repository: "sample/site", environment: .staging, tag: "release-3",
                                      deploy: "ship.yml", recover: "restore.yml", healthHost: "app.example.org")
        let sha = String(repeating: "a", count: 40)
        let candidate = String(repeating: "b", count: 40)
        var state = populatedState()
        var item = DeploymentState(target: target)
        item.enrolled = true
        item.pin = .init(repository: 1, environment: 2, release: 3, deploy: 4, recover: 5, commit: sha,
                         deployBlob: sha, recoverBlob: sha, environmentDigest: "fixture")
        item.live = try JSONDecoder().decode(DeploymentState.Live.self, from: Data("""
            {"repository":"sample/site","environment":"staging","revision":"\(sha)","healthy":true}
            """.utf8))
        state.deployment = item
        var sent: [DeploymentCommand] = []
        let pending = ControlValue<DeploymentForm.Preview?>(nil)
        func form(_ snapshot: ManagerState) -> DeploymentForm {
            DeploymentForm(state: snapshot, send: { command, id in
                #expect(id == revision)
                sent.append(command)
            }, preview: pending.binding)
        }
        let editor = form(state)
        let root = try panel(editor)
        try await expectButtons([true, false], in: root)
        let field = try #require(views(NSTextField.self, in: root).first { $0.isEditable })
        enter(String(candidate.prefix(20)) + " " + String(candidate.suffix(20)), in: field)
        try await click(1, in: root)
        let request = try #require(pending.value)
        #expect(request.command == .deploy(candidate) && request.id == revision)
        #expect(request.summary.contains(target.summary) && sent.isEmpty)
        var changed = state
        changed.revision = Fixtures.id(907)
        let stale = try panel(form(changed).confirmation(request))
        try await expectButtons([true, false], in: stale)
        try await click(0, in: stale)
        #expect(pending.value == nil && sent.isEmpty)
        try await click(1, in: root)
        let next = try #require(pending.value)
        try await click(1, in: panel(editor.confirmation(next)))
        #expect(pending.value == nil && sent == [.deploy(candidate)])
    }
}

@MainActor
extension ManagerViewTests {
    @Test func composeInspectionChecksTheSelectedProjectsAuthority() async throws {
        var state = populatedState()
        let checkout = try #require(state.inventory?.resources.first)
        var commands: [ServiceCommand] = []
        func inspector(_ snapshot: ManagerState) throws -> NSView {
            let editor = DevelopmentServicesForm(state: snapshot, send: { command, id in
                #expect(id == revision)
                commands.append(command)
            }, preview: .constant(nil), project: checkout.id)
            let root = try panel(editor)
            let fields = views(NSTextField.self, in: root).filter(\.isEditable)
            try #require(fields.count == 2)
            enter("sample", in: fields[0])
            enter("db", in: fields[1])
            return root
        }
        try await click(0, in: inspector(state))
        #expect(commands == [.inspect(project: checkout.id, name: "sample", service: "db")])
        state.rules["services|" + checkout.path] = .forbidden
        try await expectButtons([false], in: inspector(state))
    }

    @Test func composeReviewBindsEnrollmentAndRestartToTheSelectedContainer() async throws {
        var state = populatedState()
        let checkout = try #require(state.inventory?.resources.first)
        var row = DevelopmentService(project: checkout.id, name: "sample", service: "db")
        row.target = .init(container: "fixture", file: "compose.yaml", definition: "example",
                           configHash: "sample", ports: [5432], volumes: 1)
        row.status = .running
        row.checked = Fixtures.now
        state.services = [row]
        var sent: [ServiceCommand] = []
        let pending = ControlValue<DevelopmentServicesForm.Preview?>(nil)
        func form(_ snapshot: ManagerState) -> DevelopmentServicesForm {
            DevelopmentServicesForm(state: snapshot, send: { command, id in
                #expect(id == revision)
                sent.append(command)
            }, preview: pending.binding)
        }
        let editor = form(state)
        let root = try panel(editor)
        try await click(1, in: root)
        try await click(2, in: root)
        let request = try #require(pending.value)
        #expect(request.command == .enroll(row.id) && request.id == revision)
        #expect(request.text.contains(checkout.path) && request.text.contains(row.summary))
        #expect(sent == [.refresh(row.id)])
        let review = try panel(VStack { editor.message(request); editor.confirmation(request) })
        try await click(0, in: review)
        #expect(sent == [.refresh(row.id), .enroll(row.id)])
        row.enrolled = true
        state.services = [row]
        let active = try panel(form(state))
        try await expectButtons([false, true, false, true, true, true], in: active)
        try await click(4, in: active)
        let restart = try #require(pending.value)
        #expect(restart.text == checkout.path + "\n" + row.confirmation(.restart))
        #expect(restart.command == .run(row.id, .restart))
        var changed = state
        changed.revision = Fixtures.id(907)
        let stale = try panel(VStack { form(changed).confirmation(restart) })
        try await expectButtons([false, true], in: stale)
        try await click(1, in: stale)
        #expect(sent.count == 2)
        try await click(5, in: active)
        #expect(sent.last == .forget(row.id))
        state.inventory = nil
        try await expectButtons([false, false, false, false, true], in: panel(form(state)))
    }
}
