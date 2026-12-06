import MCProtocol
import Testing
@testable import MCUI

/// PRJ4: where a page embeds a Supervisor conversation (Home's docked panel, the Supervisor
/// page, a project page's Thread), the ⌘J slide-out panel is not drawn and its swipe is off.
/// ⌘J there moves the keyboard into the embedded thread's composer; what needs the global
/// thread from a project page (Doctor) goes to the Supervisor page, and a question asked from
/// the palette goes to the project's own Thread.
@MainActor
struct EmbeddedSupervisorTests {
    typealias F = ProjectFixtures

    let sent = SentMessages()

    func listening(_ model: AppModel) -> AppModel {
        let sent = sent
        model.onSend = { sent.record($0) }
        return model
    }

    // MARK: Where the panel is drawn

    @Test func thePagesThatEmbedTheSupervisorDrawNoPanel() {
        let model = listening(Models.typical())
        for area in [AppArea.inbox, .sessions, .decided, .dashboard] {
            model.show(area)
            #expect(!model.isSupervisorEmbedded && model.drawsSupervisorPanel, "\(area)")
        }
        // Home docks it in a wide window; narrow, Home draws the panel itself.
        model.show(.home)
        model.setHomeDockFits(true)
        #expect(model.isSupervisorEmbedded && !model.drawsSupervisorPanel)
        model.setHomeDockFits(false)
        #expect(!model.isSupervisorEmbedded && !model.drawsSupervisorPanel)
        model.show(.supervisor)
        #expect(model.isSupervisorEmbedded && !model.drawsSupervisorPanel)
        // A project page, over any area: its Thread is docked.
        model.openProject(F.path)
        #expect(model.isSupervisorEmbedded && !model.drawsSupervisorPanel)
        #expect(!model.canSwipeSupervisorPanel)
        model.show(.inbox)
        model.openProject(F.path)
        #expect(model.isSupervisorEmbedded && !model.canSwipeSupervisorPanel)
        // A committed swipe there does nothing.
        model.swipeSupervisorPanel(.dismiss)
        #expect(!model.supervisorPanel.isOpen)
        model.closeProjectPage()
        #expect(model.drawsSupervisorPanel && model.canSwipeSupervisorPanel)
    }

    // MARK: ⌘J

    @Test func commandJOnAProjectPageFocusesItsThread() throws {
        let model = listening(Models.projectPage())
        let page = try #require(model.projectPage)
        let token = page.composerFocusToken
        #expect(model.perform(.toggleSupervisor))
        #expect(page.composerFocusToken == token + 1)
        #expect(!model.supervisorPanel.isOpen && !model.supervisorPanel.isFocused)
        #expect(!sent.all.contains(.openSupervisor))
    }

    @Test func aPanelLeftOpenIsHiddenOnAProjectPageAndLetsGoOfTheKeyboard() throws {
        let model = listening(Models.typical())
        model.toggleSupervisorPanel()
        #expect(model.supervisorPanel.isOpen && model.supervisorPanel.isFocused)
        let blur = model.blurToken
        model.openProject(F.path)
        #expect(!model.drawsSupervisorPanel)
        #expect(!model.supervisorPanel.isFocused && model.blurToken == blur + 1)
        #expect(model.supervisorPanel.isOpen, "it is back when the page is left")
        // Nothing hands the keyboard to the hidden panel.
        model.returnFocus(.supervisorComposer)
        #expect(!model.supervisorPanel.isFocused)
        model.closeProjectPage()
        #expect(model.drawsSupervisorPanel && model.supervisorPanel.isOpen)
    }

    // MARK: The global thread from a project page

    @Test func doctorOnAProjectPageShowsTheSupervisorPage() {
        let model = listening(Models.projectPage())
        model.toggleSupervisorDoctor()
        #expect(model.isShowingSupervisorPage && !model.isShowingProject)
        #expect(model.supervisorPanel.isDoctor && model.supervisorPanel.isFocused)
        #expect(!model.supervisorPanel.isOpen, "docked there, not the ⌘J panel")
    }

    @Test func aDoctorSuggestionOnAProjectPageShowsTheSupervisorPage() {
        let model = listening(Models.projectPage())
        let row = SuggestionRowModel(SuggestionFixtures.env)
        model.openSuggestion(row)
        if case .doctor(let prompt) = row.action {
            #expect(model.isShowingSupervisorPage && model.supervisorPanel.draft == prompt)
            #expect(model.supervisorPanel.isDoctor && model.supervisorPanel.isFocused && !model.supervisorPanel.isOpen)
        } else {
            Issue.record("the fixture is a Doctor suggestion")
        }
    }

    @Test func aQuestionFromThePaletteOnAProjectPageGoesToItsThread() throws {
        let model = listening(Models.projectPage())
        let page = try #require(model.projectPage)
        let token = page.composerFocusToken
        model.askFromPalette("What next?", context: model.supervisorContext(for: model.supervisorTarget), returnTo: .projectComposer)
        #expect(sent.all.last == .sendThreadMessage(projectPath: F.path, text: "What next?", ideaId: nil))
        #expect(model.isShowingProject && !model.supervisorPanel.isOpen && !model.supervisorPanel.isFocused)
        #expect(page.composerFocusToken == token + 1)
        #expect(model.supervisorPanel.askedFrom == nil)
    }

    @Test func aQuestionThatCannotGoNowWaitsInTheThreadsComposer() throws {
        let model = listening(Models.projectPage(budget: F.budget(.stopped)))
        let page = try #require(model.projectPage)
        page.draft = "Earlier"
        model.askFromPalette("What next?", context: model.supervisorContext(for: model.supervisorTarget), returnTo: .none)
        #expect(page.draft == "Earlier\nWhat next?")
        page.draft = ""
        model.askFromPalette("Again?", context: model.supervisorContext(for: model.supervisorTarget), returnTo: .none)
        #expect(page.draft == "Again?")
        #expect(!sent.all.contains { if case .sendThreadMessage = $0 { true } else { false } })
    }

    @Test func aQuestionOnAPageWithoutASupervisorGoesToTheSupervisorPage() {
        let model = listening(Models.projectPage(budget: F.budget(.notConfigured)))
        model.askFromPalette("What next?", context: model.supervisorContext(for: model.supervisorTarget), returnTo: .projectComposer)
        #expect(model.isShowingSupervisorPage && model.supervisorPanel.isFocused)
        #expect(model.supervisorPanel.askedFrom == nil, "the page it came from has gone")
        #expect(!model.supervisorPanel.isOpen)
    }

    @Test func whatNeedsMeOnAProjectPageAsksItsThread() {
        let model = listening(Models.projectPage())
        model.performSupervisorRow(.whatNeedsMe)
        #expect(sent.all.last == .sendThreadMessage(projectPath: F.path, text: SupervisorPaletteRows.whatNeedsMePrompt, ideaId: nil))
        #expect(model.isShowingProject)
    }
}
