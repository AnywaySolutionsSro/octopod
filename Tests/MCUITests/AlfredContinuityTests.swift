import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@Suite(.testWindows)
@MainActor struct AlfredContinuityTests {
    @Test func boardBriefsAlwaysOpenInTheVisibleProjectDiscussion() {
        let (model, sent) = AssistantFixtures.page([])
        model.apply(hostFeatures: HostFeature.current)
        let step = AssistantFixtures.plan.steps[3]
        #expect(model.usesSharedAlfred)
        model.takeBoard(row: step.id)
        #expect(model.boardKey(.return))
        #expect(!model.usesSharedAlfred)
        #expect(sent.all.contains(.sendThreadMessage(projectPath: AssistantFixtures.path, text: "Write the brief for step 4", ideaId: nil)))
        let message = AssistantFixtures.message(18, .startBrief(AssistantFixtures.brief("Review", step: step.id)))
        model.apply(.threadMessage(message))
        model.apply(.proposalUpdated(AssistantFixtures.record(message)))
        model.chooseProjectThread(false)
        model.takeBoard(row: step.id)
        #expect(model.boardKey(.return))
        #expect(!model.usesSharedAlfred && model.assistantCards.focused == AssistantFixtures.record(message).id)
    }

    @Test func oneConversationFollowsNavigationWithoutOverwritingEitherDraft() throws {
        let model = Models.supervisorPanel()
        let sent = SentMessages()
        model.apply(hostFeatures: HostFeature.current)
        model.onSend = { sent.record($0) }
        let history = model.supervisorPanel.thread.map(\.id)
        model.supervisorPanel.draft = "Continue the review"
        model.openProject("/example/one")
        let page = try #require(model.projectPage)
        #expect(model.usesSharedAlfred && model.isSupervisorDocked && !model.drawsSupervisorPanel)
        #expect(model.panelTarget == .project("/example/one"))
        #expect(model.supervisorPanel.thread.map(\.id) == history)
        #expect(model.supervisorPanel.draft == "Continue the review")
        #expect(!sent.all.contains(.closeSupervisor))
        model.chooseProjectThread(true)
        #expect(!model.isSupervisorDocked && !model.drawsSupervisorPanel)
        page.draft = "Private project note"
        model.toggleSupervisorPanel()
        #expect(model.usesSharedAlfred && model.supervisorPanel.isFocused)
        #expect(page.draft == "Private project note")
        #expect(model.supervisorPanel.draft == "Continue the review")
        model.pinPanelContext()
        model.openProject("/example/two")
        #expect(model.panelTarget == .project("/example/one"))
        model.followPanelContext()
        #expect(model.panelTarget == .project("/example/two"))
        model.sendSupervisorMessage()
        guard case .sendSupervisorMessage(let body, let context) = sent.all.last else {
            Issue.record("Expected shared message")
            return
        }
        #expect(body == "Continue the review" && context?.projectPath == "/example/two")
        model.closeProjectPage()
        #expect(model.supervisorPanel.thread.map(\.id) == history)
    }

    @Test func projectCanOpenFirstReconnectAndReturnToItsOwnTools() throws {
        let model = Models.typical()
        let sent = SentMessages()
        model.apply(.connected)
        model.show(.inbox)
        model.closeSupervisorPanel()
        model.onSend = { sent.record($0) }
        model.apply(hostFeatures: HostFeature.current)
        model.openProject("/example")
        let page = try #require(model.projectPage)
        model.supervisorPanel.isFocused = false
        model.focusProjectAssistant()
        #expect(model.supervisorPanel.isFocused)
        #expect(sent.all.filter { $0 == .openSupervisor }.count == 1)
        model.supervisorPanel.draft = "Keep this"
        model.apply(.reconnecting(attempt: 1))
        sent.clear()
        model.apply(.connected)
        #expect(sent.all.filter { $0 == .openSupervisor }.count == 1)
        #expect(model.supervisorPanel.draft == "Keep this")
        model.chooseProjectThread(true)
        #expect(!model.usesSharedAlfred && sent.all.contains(.closeSupervisor))
        #expect(!model.revealGlobalThread())
        #expect(model.projectPage === page && model.usesSharedAlfred)
        model.chooseProjectThread(true)
        model.askFromPalette("Question", context: model.supervisorContext(for: .project("/example")), returnTo: .supervisorComposer)
        #expect(model.projectPage === page && !model.usesSharedAlfred)
        model.chooseProjectThread(false)
        model.askFromPalette("Global", context: model.supervisorContext(for: .project("/example")), returnTo: .supervisorComposer)
        #expect(model.projectPage === page && model.usesSharedAlfred)
        #expect(model.supervisorPanel.isFocused)
    }
}
