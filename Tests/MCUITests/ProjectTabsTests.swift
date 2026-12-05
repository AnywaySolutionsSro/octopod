import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// PRJ2, layout B: the project page's tabs. A click shows one; ⌘1–⌘7 show one and move the
/// keyboard into it; leaving a tab lets go of what held the keyboard there; "Open Idea" and
/// the Overview's ideas bring the Ideas tab forward.
@MainActor
struct ProjectTabsTests {
    typealias F = ProjectFixtures
    typealias A = AssistantFixtures
    typealias S = SuggestionFixtures

    /// A project page of a host that serves the board, with the board loaded.
    func opened(features: Set<HostFeature> = [.supervisorAssistant, .assistantEdits], budget: SupervisorBudget = F.budget(.active),
                state: ProjectSupervisorState = F.state()) -> (AppModel, ProjectPageStore) {
        let model = Models.projectPage(budget: budget, state: state)
        model.apply(hostFeatures: features)
        model.apply(.boardState([A.plan]))
        return (model, model.projectPage!)
    }

    static func command(_ digit: Character) -> KeyInput {
        KeyInput(key: digit, modifiers: .command)
    }

    // MARK: Switching

    @Test func aPageOpensOnOverviewAndAClickShowsATab() {
        let (model, page) = opened()
        #expect(page.tab == .overview)
        model.selectProjectTab(.notes)
        #expect(page.tab == .notes)
        ProjectTabButton(model: model, tab: .git, count: nil, isSelected: false).select()
        #expect(page.tab == .git)
        model.selectProjectTab(.git)
        #expect(page.tab == .git)
        // A page opened again starts on Overview.
        model.closeProjectPage()
        model.openProject(F.path)
        #expect(model.projectPage?.tab == .overview)
    }

    @Test func goalsIsOfferedOnlyByAHostThatServesTheBoard() {
        let (model, page) = opened(features: [])
        #expect(model.projectTabs == [.overview, .sessions, .ideas, .notes, .git, .artifacts])
        model.selectProjectTab(.goals)
        #expect(page.tab == .overview)
        #expect(!model.handle(Self.command("3")))
        #expect(page.tab == .overview && model.isShowingProject)
        let (served, _) = opened()
        #expect(served.projectTabs == ProjectTab.allCases)
    }

    @Test func eachTabHasItsCommandDigit() {
        #expect(ProjectTab.allCases.map(\.key.display) == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6", "⌘7"])
        #expect(ProjectTab.allCases.map(\.title) == ["Overview", "Sessions", "Goals", "Ideas", "Notes", "Git", "Artifacts"])
        #expect(ProjectTab.allCases.filter(\.needsSupervisor) == [.goals, .ideas, .notes])
        #expect(ProjectTab.allCases.map(\.id) == [0, 1, 2, 3, 4, 5, 6])
    }

    // MARK: Keys

    @Test func commandDigitsShowATabWithTheKeyboardInIt() throws {
        let (model, page) = opened()
        #expect(model.handle(Self.command("3")))
        #expect(page.tab == .goals && model.board.hasKeyboard)
        #expect(model.handle(Self.command("4")))
        #expect(page.tab == .ideas && !model.board.hasKeyboard, "the board lets go as its tab goes")
        let first = try #require(page.ideas.first)
        #expect(page.keyboardRequest?.ideaId == first.id)
        #expect(model.handle(Self.command("5")))
        #expect(page.tab == .notes && page.noteFieldWantsKeyboard)
        #expect(model.handle(Self.command("2")))
        #expect(page.tab == .sessions)
        #expect(model.handle(Self.command("6")))
        #expect(page.tab == .git)
        #expect(model.handle(Self.command("7")))
        #expect(page.tab == .artifacts)
        #expect(model.handle(Self.command("1")))
        #expect(page.tab == .overview)
        #expect(model.isShowingProject, "the areas' ⌘1–⌘5 wait while the page shows")
        // ⌘0 is still Home.
        #expect(model.handle(Self.command("0")))
        #expect(!model.isShowingProject && model.selection.area == .home)
    }

    @Test func offThePageTheDigitsAreTheAreas() {
        let (model, _) = opened()
        model.closeProjectPage()
        #expect(model.projectTabIntent(for: Self.command("1")) == nil)
        #expect(model.handle(Self.command("1")))
        #expect(model.selection.area == .inbox)
        #expect(!model.perform(.projectTab(.ideas), isCommandChord: true))
    }

    @Test func theTabKeysWorkWhileTyping() async {
        let (model, page) = opened()
        model.setEditing(.threadMessage, true)
        #expect(model.perform(.projectTab(.ideas), isCommandChord: true))
        #expect(page.tab == .ideas)
        #expect(KeyIntent.projectTab(.ideas).isWindowShortcut)
        // The card is asked once the field has let go: on the next turn.
        #expect(page.keyboardRequest == nil)
        #expect(await eventually { page.keyboardRequest?.ideaId == page.ideas.first?.id })
        // A claim that comes after the user moved on is dropped.
        #expect(model.perform(.projectTab(.notes), isCommandChord: true))
        model.selectProjectTab(.git)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!page.noteFieldWantsKeyboard)
        model.moveKeyboard(into: .notes, page: page)
        #expect(!page.noteFieldWantsKeyboard)
    }

    @Test func ideasWithNoIdeasAskNoCardForTheKeyboard() {
        let (model, page) = opened(state: F.state(ideas: []))
        #expect(model.handle(Self.command("4")))
        #expect(page.tab == .ideas && page.keyboardRequest == nil)
    }

    @Test func withTheSupervisorNotSetUpItsTabsTakeNoKeyboard() {
        let (model, page) = opened(budget: F.budget(.notConfigured))
        #expect(model.handle(Self.command("3")))
        #expect(page.tab == .goals && !model.board.hasKeyboard)
        #expect(model.handle(Self.command("4")))
        #expect(page.tab == .ideas && page.keyboardRequest == nil)
        #expect(model.handle(Self.command("5")))
        #expect(page.tab == .notes && !page.noteFieldWantsKeyboard)
    }

    // MARK: Focus

    /// PRJ3: at 20 notes "Add a note…" is not drawn, so ⌘5 asks nothing of it: the window
    /// keeps every hand-off, and Escape still leaves the page.
    @Test func commandFiveWithTwentyNotesClaimsNothing() {
        let (model, page) = opened(state: F.state(notes: ProjectNotesTests.notes(SupervisorNoteLimits.maxNotes)))
        #expect(!page.noteFieldShows)
        #expect(model.handle(Self.command("5")))
        #expect(page.tab == .notes && !page.noteFieldWantsKeyboard && !model.projectTabClaimsKeyboard)
        model.blurToken += 1
        #expect(model.handle(KeyInput.escape))
        #expect(!model.isShowingProject)
    }

    /// A note deleted later never brings back a request nobody made.
    @Test func deletingANoteTakesNoKeyboard() {
        let full = ProjectNotesTests.notes(SupervisorNoteLimits.maxNotes)
        let (model, page) = opened(state: F.state(notes: full))
        #expect(model.handle(Self.command("5")))
        model.apply(.projectState(F.state(notes: Array(full.dropLast()))))
        #expect(page.noteFieldShows && !page.noteFieldWantsKeyboard)
    }

    /// A request not yet used goes with its tab.
    @Test func aTabChangeDropsTheNoteFieldsRequest() {
        let (model, page) = opened()
        #expect(model.handle(Self.command("5")))
        #expect(page.noteFieldWantsKeyboard)
        model.selectProjectTab(.git)
        #expect(!page.noteFieldWantsKeyboard && !model.projectTabClaimsKeyboard)
    }

    /// The notes reach 20 before the field is drawn: the "full" chip drops the request.
    @Test func theFullChipDropsARequestMadeBeforeTheNotesFilledUp() {
        let (model, page) = opened(state: F.state(notes: ProjectNotesTests.notes(SupervisorNoteLimits.maxNotes - 1)))
        #expect(model.handle(Self.command("5")))
        #expect(page.noteFieldWantsKeyboard)
        model.apply(.projectState(F.state(notes: ProjectNotesTests.notes(SupervisorNoteLimits.maxNotes))))
        #expect(renderPNG(NSHostingController(rootView: ProjectNotes(model: model, page: page).frame(width: 360)), size: SnapshotSize.card) != nil)
        #expect(!page.noteFieldWantsKeyboard)
    }

    @Test func leavingATabLetsGoOfWhatHeldTheKeyboard() throws {
        let (model, page) = opened(state: ProjectSupervisorState(
            projectPath: F.path, summary: nil, ideas: F.ideas, thread: [], busy: false, suggestions: [S.env]))
        // The board.
        model.takeBoard()
        #expect(page.tab == .goals, "the board never takes the keyboard out of sight")
        var blur = model.blurToken
        model.selectProjectTab(.overview)
        #expect(!model.board.hasKeyboard && model.blurToken == blur + 1)
        // The project's feed, on the Overview.
        let feed = try #require(model.projectFeed)
        feed.keyboardChanged(true)
        blur = model.blurToken
        model.selectProjectTab(.ideas)
        #expect(!feed.hasKeyboard && model.blurToken == blur + 1)
        // An idea card.
        page.ideaKeyboardChanged(page.ideas[0].id, has: true)
        blur = model.blurToken
        model.selectProjectTab(.notes)
        #expect(page.ideaWithKeyboard == nil && model.blurToken == blur + 1)
        // Nothing held: the window's focus stays as it is.
        blur = model.blurToken
        model.selectProjectTab(.git)
        #expect(model.blurToken == blur)
    }

    @Test func theKeyboardComingBackBringsItsTabForward() {
        let (model, page) = opened(state: ProjectSupervisorState(
            projectPath: F.path, summary: nil, ideas: F.ideas, thread: [], busy: false, suggestions: [S.env]))
        model.selectProjectTab(.notes)
        model.returnFocus(.board(row: A.plan.id))
        #expect(page.tab == .goals && model.board.hasKeyboard && model.board.selection == A.plan.id)
        model.returnFocus(.feed(row: nil, project: true))
        #expect(page.tab == .overview && model.projectFeed?.hasKeyboard == true)
        // Home's feed leaves the page's tab alone.
        model.selectProjectTab(.git)
        model.returnFocus(.feed(row: nil, project: false))
        #expect(page.tab == .git)
    }

    @Test func tabKeyboardIsTakenByTheBoardTheFeedAnIdeaOrTheNoteField() {
        let (model, page) = opened()
        #expect(!model.tabKeyboardIsTaken)
        model.setEditing(.noteText, true)
        #expect(model.tabKeyboardIsTaken && page.tabKeyboardIsTaken?() == true)
        model.setEditing(.noteText, false)
        page.ideaKeyboardChanged(page.ideas[0].id, has: true)
        #expect(model.tabKeyboardIsTaken)
    }

    // MARK: Ideas

    @Test func openIdeaBringsTheIdeasTabForward() {
        let base = OpenIdeaTests()
        let model = base.makeModel()
        base.click(OpenIdeaTests.row, in: model)
        model.apply(.projectState(F.state()))
        #expect(model.projectPage?.tab == .ideas)
        #expect(model.projectPage?.revealedIdeaId == OpenIdeaTests.ideaId)
    }

    @Test func aLateIdeaLeavesAFieldInAnotherTabAlone() throws {
        let base = OpenIdeaTests()
        let model = base.makeModel()
        base.click(OpenIdeaTests.row, in: model)
        let page = try #require(model.projectPage)
        model.selectProjectTab(.notes)
        model.setEditing(.noteText, true)
        model.apply(.projectState(F.state()))
        #expect(page.revealedIdeaId == OpenIdeaTests.ideaId)
        #expect(page.tab == .notes && page.keyboardRequest == nil, "the note being typed keeps the keyboard and its tab")
    }

    @Test func aLateIdeaWithTheComposerTypingStillShowsTheIdeasTab() throws {
        let base = OpenIdeaTests()
        let model = base.makeModel()
        base.click(OpenIdeaTests.row, in: model)
        let page = try #require(model.projectPage)
        model.setEditing(.threadMessage, true)
        model.apply(.projectState(F.state()))
        #expect(page.tab == .ideas && page.keyboardRequest == nil, "the Thread is beside every tab: its keyboard stays")
    }

    @Test func anIdeaOnTheOverviewOpensInTheIdeasTab() throws {
        let (model, page) = opened()
        let idea = try #require(page.ideas.last)
        OverviewIdeaRow(model: model, idea: idea).open()
        #expect(page.tab == .ideas && page.revealedIdeaId == idea.id)
        #expect(page.keyboardRequest?.ideaId == idea.id)
        model.closeProjectPage()
        model.showIdeaOnPage(idea.id)
        #expect(!model.isShowingProject)
    }

    // MARK: The overlay

    @Test func theOverlayListsTheTabsInPlaceOfTheAreas() {
        let (model, _) = opened()
        let onPage = model.activeShortcuts
        #expect(onPage.contains { $0.intent == .projectTab(.git) })
        #expect(!onPage.contains { $0.intent == .showArea(.inbox) })
        #expect(onPage.contains { $0.intent == .showArea(.home) })
        model.closeProjectPage()
        let off = model.activeShortcuts
        #expect(!off.contains { $0.scope == .projectPage })
        #expect(off.contains { $0.intent == .showArea(.inbox) })
        #expect(ShortcutGroup.title(for: .projectPage) == "Project page")
        #expect(ShortcutCatalog.hint(for: .projectTab(.notes)) == "⌘5")
    }

    // MARK: What the views show

    @Test func theTabBarCounts() {
        let (model, page) = opened(state: F.state(notes: [ProjectNotesTests.note(1, "Fridays")]))
        let count = { (tab: ProjectTab) in ProjectTabBar.count(tab, model: model, page: page) }
        #expect(count(.overview) == nil && count(.git) == nil)
        #expect(count(.sessions) == "\(model.projectPageSessions.count)")
        #expect(count(.goals) == "1")
        #expect(count(.ideas) == "3")
        #expect(count(.notes) == "1/20")
        let loading = Models.projectPage(state: nil)
        let loadingPage = loading.projectPage!
        #expect(ProjectTabBar.count(.ideas, model: loading, page: loadingPage) == nil)
        #expect(ProjectTabBar.count(.notes, model: loading, page: loadingPage) == nil)
        #expect(ProjectTabBar.count(.goals, model: loading, page: loadingPage) == nil)
        let unsetModel = Models.projectPage(budget: F.budget(.notConfigured))
        #expect(ProjectTabBar.count(.ideas, model: unsetModel, page: unsetModel.projectPage!) == nil)
        // A board not loaded yet counts nothing.
        let (noBoard, noBoardPage) = (Models.projectPage(), Models.projectPage().projectPage!)
        #expect(ProjectTabBar.count(.goals, model: noBoard, page: noBoardPage) == nil)
        #expect(ProjectTabButton.accessibilityLabel(.ideas, count: "4") == "Ideas, 4")
        #expect(ProjectTabButton.accessibilityLabel(.git, count: nil) == "Git")
    }

    @Test func theOverviewsHelpers() throws {
        let (model, page) = opened(state: F.state(notes: ProjectNotesTests.notes(5)))
        #expect(OverviewNotes.more(page) == "and 2 more")
        let (few, fewPage) = opened(state: F.state(notes: ProjectNotesTests.notes(3)))
        _ = few
        #expect(OverviewNotes.more(fewPage) == nil)
        #expect(OverviewGoalRow.next(A.plan) == "Next: step 4 · SessionBrain")
        #expect(OverviewGoalRow.next(GoalWithSteps(goal: A.goal(), steps: [])) == nil)
        let done = GoalWithSteps(goal: A.goal("Done", id: Fixtures.id(902), status: .done), steps: [])
        model.apply(.boardState([A.plan, done]))
        #expect(OverviewGoals.openGoals(model.board).map(\.id) == [A.plan.id])
        let rows = model.projectPageSessions
        #expect(ProjectNeedsYou.waiting(rows).allSatisfy { $0.status == .waitingOnMe })
        #expect(ProjectNeedsYou.stroke(waiting: false) == Palette.stroke)
        #expect(ProjectNeedsYou.stroke(waiting: true) != Palette.stroke)
        #expect(ProjectNeedsYou.waiting(rows).count == rows.filter { $0.status == .waitingOnMe }.count)
    }

    @Test func theGitChipNamesTheBranchAndThePullRequest() {
        #expect(ProjectGitChip.label(nil) == "Git")
        let info = GitFixtures.info(.project(path: F.path), branch: "main", worktree: nil)
        #expect(ProjectGitChip.label(info) == "main")
        #expect(ProjectGitChip.pullRequest(GitFixtures.pr) == "#128 Open")
        let bare = GitFixtures.info(.project(path: F.path), branch: "main", pr: nil, worktree: nil)
        #expect(ProjectGitChip.label(bare) == "main")
    }

    @Test func theViewsButtonsAskTheModel() {
        let (model, page) = opened()
        OverviewBlockHeader(title: "Notes", link: "Edit", tab: .notes, model: model) { EmptyView() }.open()
        #expect(page.tab == .notes)
        let logo = ProjectLogoButton(model: model, page: page)
        logo.toggle()
        logo.pickingChanged(false, true)
        logo.pickingChanged(true, false)
        _ = logo.panel()
        let keeper = ProjectBoardKeeper(model: model, projectPath: F.path)
        keeper.open()
        #expect(model.board.projectPath == F.path)
        keeper.projectChanged(F.path, F.other)
        #expect(model.board.projectPath == F.other)
        model.closeBoard()
        // The note field acts on ⌘5's request once.
        let field = NoteField(model: model, page: page)
        field.takeKeyboard()
        page.focusNoteField()
        field.takeKeyboard()
        #expect(!page.noteFieldWantsKeyboard)
    }
}

/// The tabs' keys in the real window: the keyboard lands in the tab each key shows, and
/// comes back to the window when the tab that held it goes.
@MainActor
@Suite(.testWindows)
struct ProjectTabsWindowTests {
    typealias A = AssistantFixtures

    let base = OpenIdeaWindowTests()

    @Test(.timeLimit(.minutes(15))) func theTabKeysPutTheKeyboardInTheTab() async throws {
        let model = Models.projectPage()
        model.apply(hostFeatures: [.supervisorAssistant, .assistantEdits])
        model.apply(.boardState([A.plan]))
        let page = try #require(model.projectPage)
        let first = try #require(page.ideas.first)
        let window = base.window(model)
        defer { window.close() }
        let root = await base.rootResponder(window)
        // ⌘4: the first idea's card.
        #expect(model.handle(ProjectTabsTests.command("4")))
        #expect(await base.settled { page.ideaWithKeyboard == first.id && window.firstResponder !== root })
        #expect(page.keyboardRequest == nil, "used once")
        // ⌘5: the note field.
        #expect(model.handle(ProjectTabsTests.command("5")))
        #expect(await base.settled { model.editingFields.contains(.noteText) && window.firstResponder is NSText })
        // ⌘3: the board, from the field.
        #expect(model.handle(ProjectTabsTests.command("3")))
        #expect(await base.settled {
            model.board.hasKeyboard && !model.editingFields.contains(.noteText) && !(window.firstResponder is NSText)
        })
        // ⌘1: the board's tab goes and the window has the keyboard again.
        #expect(model.handle(ProjectTabsTests.command("1")))
        #expect(await base.settled { page.tab == .overview && !model.board.hasKeyboard && window.firstResponder === root })
    }
}

/// The tabs' quiet states draw: no sessions, no ideas, goals still loading, no open goal,
/// and a paused goal on the Overview.
@MainActor
@Suite(.serialized)
struct ProjectTabsEmptyStateTests {
    typealias F = ProjectFixtures
    typealias A = AssistantFixtures

    func drawn(_ model: AppModel) -> Bool {
        renderPNG(NSHostingController(rootView: ProjectPageSnapshotTests.window(model)), size: SnapshotSize.window) != nil
    }

    @Test func quietTabsDraw() {
        // ingest-worker has no sessions; its ideas have not come yet.
        let empty = Models.projectPage(state: F.state(ideas: []), path: "/Users/me/code/ingest-worker")
        empty.selectProjectTab(.sessions)
        #expect(drawn(empty))
        empty.selectProjectTab(.ideas)
        #expect(drawn(empty))
        // The board not loaded yet, then with only a paused goal and a done one.
        let goals = Models.projectPage()
        goals.apply(hostFeatures: [.supervisorAssistant])
        #expect(drawn(goals))
        goals.apply(.boardState([]))
        #expect(drawn(goals))
        let paused = GoalWithSteps(goal: A.goal("Paused", id: Fixtures.id(903), status: .paused), steps: [])
        goals.apply(.boardState([paused]))
        #expect(drawn(goals))
    }
}

/// PRJ3 in the real window: ⌘5 with 20 notes leaves the keyboard with the window, so a blur
/// hands it back and Escape leaves the page.
@MainActor
@Suite(.testWindows)
struct ProjectNotesLimitWindowTests {
    let base = OpenIdeaWindowTests()

    @Test(.timeLimit(.minutes(15))) func commandFiveAtTheLimitLeavesTheKeyboardWithTheWindow() async throws {
        let model = Models.projectPage(state: ProjectFixtures.state(notes: ProjectNotesTests.notes(SupervisorNoteLimits.maxNotes)))
        let window = base.window(model)
        defer { window.close() }
        let root = await base.rootResponder(window)
        #expect(model.handle(ProjectTabsTests.command("5")))
        model.blurToken += 1
        #expect(await base.settled { model.projectPage?.tab == .notes && window.firstResponder === root })
        #expect(model.handle(KeyInput.escape))
        #expect(!model.isShowingProject)
    }
}
