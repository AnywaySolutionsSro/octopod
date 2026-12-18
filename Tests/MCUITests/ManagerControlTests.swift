import AppKit
import MCHost
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
final class ControlValue<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
    var binding: Binding<Value> {
        Binding(get: { self.value }, set: { self.value = $0 })
    }
}

/// SwiftUI draws some buttons itself. Keep their labels, disabled state and real
/// actions, with a marker on each one for the offscreen window to find.
struct ControlStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(Marker(trigger: configuration.trigger))
    }

    struct Marker: NSViewRepresentable {
        let trigger: () -> Void
        func makeNSView(context: Context) -> Action { Action() }
        func updateNSView(_ view: Action, context: Context) {
            view.enabled = context.environment.isEnabled
            view.trigger = trigger
        }
    }

    final class Action: NSView {
        var enabled = false
        var trigger: () -> Void = {}
    }
}

@MainActor
extension ManagerViewTests {
    @Test func sharedConversationRemembersThePinnedScopeAndNeverFallsBackToGlobal() throws {
        let model = makeModel()
        var state = populatedState()
        let project = try #require(state.inventory?.resources.last)
        state.rules["learn"] = .ask
        model.apply(.managerState(state))
        model.openProject(project.path)
        model.pinPanelContext()
        model.openProject("/fixture/local")
        model.supervisorPanel.draft = "We agreed that the gallery needs a review"
        model.sendSupervisorMessage()
        let preview = try #require(model.managerRequest)
        #expect(preview.command == .rememberFor(project.id, "Agreement · the gallery needs a review"))
        #expect(preview.summary.contains(project.path))
        model.managerRequest = nil
        model.followPanelContext()
        model.supervisorPanel.draft = "Remember that this stays local"
        model.sendSupervisorMessage()
        #expect(model.managerRequest == nil && model.supervisorPanel.draft == "Remember that this stays local")
        model.managerState?.rules["learn"] = .autonomous
        for missing in [SupervisorContextTarget.session("gone"), .decision(UUID())] {
            model.supervisorPanel.contextMode = .pinned(missing)
            model.sendSupervisorMessage()
            #expect(model.managerRequest == nil && model.supervisorPanel.draft == "Remember that this stays local")
        }
        model.managerState?.rules["learn"] = .ask
        model.supervisorPanel.draft = "Be more direct"
        model.sendSupervisorMessage()
        #expect(model.managerRequest?.command == .remember("Voice: direct"))
    }

    @Test func alfredControlsKeepCorrectionsUntilTheHostConfirms() async throws {
        var commands: [ManagerCommand] = []
        var state = populatedState()
        let note = try #require(state.learned.first)
        let info = AlfredMemoryInfo(project: nil, source: revision, confirmed: Fixtures.now)
        state.memoryDetails = [AlfredMemoryInfo.digest(note): info]
        let root = try panel(VStack { AlfredMemorySection(state: state) { commands.append($0) } })
        try await expectButtons([true, true, true, true, false], in: root)
        try await click(0, in: root)
        try await click(1, in: root)
        try await click(2, in: root)
        try await expectButtons([true, true, true, true, false, true], in: root)
        let edit = try #require(views(NSTextField.self, in: root).first { $0.stringValue == note && $0.isEditable })
        enter("Show failures first", in: edit)
        try await click(4, in: root)
        #expect(edit.stringValue == "Show failures first")
        try await click(5, in: root)
        try await click(3, in: root)
        #expect(commands == [.resetVoice, .pinMemory(0, true), .correctMemory(0, "Show failures first"), .forget(0)])
    }

    func panel(_ view: some View) throws -> NSView {
        try #require(window(view.buttonStyle(ControlStyle())).contentView)
    }

    func buttons(in root: NSView) -> [Bool] {
        views(ControlStyle.Action.self, in: root).map(\.enabled)
    }

    func firstButton(in root: NSView) -> NSView? {
        views(ControlStyle.Action.self, in: root).first
    }

    func queuedClick(_ index: Int, in root: NSView) -> () -> Void {
        views(ControlStyle.Action.self, in: root)[index].trigger
    }

    func expectButtons(_ states: [Bool], in root: NSView, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let ready = await appears { buttons(in: root) == states }
        try #require(ready, "Expected buttons \(states), found \(buttons(in: root))", sourceLocation: sourceLocation)
    }

    func click(_ index: Int, in root: NSView, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let ready = await appears {
            let states = buttons(in: root)
            return states.indices.contains(index) && states[index]
        }
        try #require(ready, "Button \(index) unavailable: \(buttons(in: root))", sourceLocation: sourceLocation)
        views(ControlStyle.Action.self, in: root)[index].trigger()
        await Task.yield()
    }

    func enter(_ value: String, in field: NSTextField) {
        field.stringValue = value
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
    }

    @Test func telegramVerificationFailureLeavesAnEmptyFieldForImmediateRetry() async throws {
        var requests: [TelegramRequest] = []
        let root = try panel(TelegramSettings { action in
            requests.append(action)
            switch action {
            case .status: return .disabled
            case .begin("first"): return .failed("Telegram rejected the token.")
            case .begin("second"): return .challenge(bot: 2, code: "fixture-code")
            default: Issue.record("Unexpected setup step"); return nil
            }
        })
        try await expectButtons([false], in: root)
        enter("first", in: try #require(views(NSSecureTextField.self, in: root).first))
        try await click(0, in: root)
        try #require(await appears { requests.count == 2 })
        try await expectButtons([false], in: root)
        let retry = try #require(views(NSSecureTextField.self, in: root).first)
        #expect(retry.stringValue.isEmpty)
        enter("second", in: retry)
        try await click(0, in: root)
        try await expectButtons([true, true], in: root)
        #expect(requests == [.status, .begin("first"), .begin("second")])
        #expect(views(NSSecureTextField.self, in: root).isEmpty)
    }

    @Test func telegramRequiresTheMatchedRevisionBeforePairingAndClearsTheTokenOnSubmit() async throws {
        var requests: [TelegramRequest] = []
        let linked = TelegramResponse.linked(studio: "Fixture", bot: 2, user: 3, chat: 4, lastPoll: Fixtures.now)
        let root = try panel(TelegramSettings { action in
            requests.append(action)
            switch action {
            case .status:
                if requests.count < 3 { return nil }
                return requests.count == 3 ? .disabled : linked
            case .begin: return .challenge(bot: 2, code: "fixture-code")
            case .check: return .matched(studio: "Fixture", bot: 2, user: 3, chat: 4, revision: revision)
            case .confirm: return .linked(studio: "Fixture", bot: 2, user: 3, chat: 4, lastPoll: nil)
            case .unlink: return .disabled
            }
        })
        try await click(0, in: root) // Refresh after the initial unavailable response.
        try #require(await appears { requests.count == 2 })
        try await click(0, in: root) // Retry after the Studio reconnects.
        try await expectButtons([false], in: root)
        let field = try #require(views(NSSecureTextField.self, in: root).first)
        enter("fixture", in: field)
        try await click(0, in: root)
        try await expectButtons([true, true], in: root)
        try await click(0, in: root) // Check the challenge.
        try #require(await appears { requests.count == 5 })
        #expect(requests == [.status, .status, .status, .begin("fixture"), .check])
        try await click(0, in: root) // Confirm the matched chat.
        try #require(await appears { requests.count == 6 })
        try await click(0, in: root) // Refresh the last successful poll.
        try #require(await appears { requests.count == 7 })
        try await click(1, in: root) // Unlink.
        try await expectButtons([false], in: root)
        #expect(views(NSSecureTextField.self, in: root).first?.stringValue == "")
        #expect(requests == [.status, .status, .status, .begin("fixture"), .check, .confirm(revision), .status, .unlink])
    }
}
