import AppKit
import MCProtocol
import SnapshotTesting
import SwiftUI
import Testing
@testable import MCUI

/// The project page's buttons, editor and helpers, called directly.
@MainActor
@Suite(.testWindows)
struct ProjectPageActionTests {
    typealias F = ProjectFixtures
    let sent = SentMessages()

    func opened(budget: SupervisorBudget? = F.budget(.active)) -> (AppModel, ProjectPageStore) {
        let model = Models.projectPage(budget: budget)
        let sent = sent
        model.onSend = { sent.record($0) }
        return (model, model.projectPage!)
    }

    @Test func theSidebarProjectRowOpensThePage() {
        let model = Models.typical()
        let project = model.sidebarProjects[0]
        ProjectRow(model: model, project: project, isSelected: false, isExpanded: true).open()
        #expect(model.selection.projectPath == project.id)
    }

    @Test func headerSessionsAndSummaryButtons() {
        let (model, page) = opened()
        let row = model.projectPageSessions[0]
        ProjectSummaryCard(model: model, page: page).refresh()
        #expect(sent.all == [.refreshProjectSummary(projectPath: F.path)])
        ProjectSessionRow(model: model, row: row, isSelected: false, isLocal: true).open()
        #expect(model.selection == InboxSelection(area: .sessions, sessionId: row.id))
        let (other, otherPage) = opened()
        ProjectHeader(model: other, page: otherPage).close()
        #expect(!other.isShowingProject)
    }

    @Test func ideaCardButtons() {
        let (model, page) = opened()
        let card = IdeaCard(model: model, idea: page.ideas[0], isDiscussing: false)
        card.discuss()
        #expect(page.discussingIdeaId == page.ideas[0].id)
        card.dismiss()
        #expect(sent.all.isEmpty) // held back while its Undo toast shows
        model.dismissToast()
        #expect(sent.all == [.dismissIdea(id: Fixtures.id(101), reason: nil)])
    }

    @Test func composerButtons() {
        let (model, page) = opened()
        let composer = ThreadComposer(model: model, page: page)
        composer.askForIdeas()
        page.discuss(Fixtures.id(102))
        composer.stopDiscussing()
        #expect(page.discussingIdeaId == nil)
        page.draft = "Why this?"
        composer.send()
        #expect(sent.all == [.requestIdeas(projectPath: F.path), .sendThreadMessage(projectPath: F.path, text: "Why this?", ideaId: nil)])
    }

    @Test func statusChipsAndPlaceholders() {
        #expect(IdeaCard.statusChip(.new) == nil)
        #expect(IdeaCard.statusChip(.dismissed) == nil)
        #expect(IdeaCard.statusChip(.accepted)?.text == "Accepted")
        #expect(IdeaCard.statusChip(.discussing)?.tone == .accent)
        #expect(IdeaCard.statusChip(.snoozed) == nil)
        #expect(BudgetPill.tone(.success) == .success)
        #expect(BudgetPill.tone(.warning) == .signal)
        #expect(BudgetPill.tone(.neutral) == .neutral)
        #expect(BudgetPill.tone(.danger) == .danger)

        let store = ProjectPageStore(projectPath: F.path, name: "mc", budget: nil)
        #expect(ProjectSummaryCard.placeholder(store) == "Loading the supervisor’s summary…")
        #expect(ProjectIdeasTab.noIdeas(store) == "Loading the supervisor’s ideas…")
        store.apply(F.state(summary: nil, ideas: [], busy: true))
        #expect(ProjectSummaryCard.placeholder(store) == "The supervisor is writing a summary…")
        #expect(ProjectIdeasTab.noIdeas(store).hasPrefix("The supervisor is thinking"))
        store.apply(F.state(summary: nil, ideas: []))
        #expect(ProjectSummaryCard.placeholder(store).hasPrefix("No summary yet"))
        #expect(ProjectIdeasTab.noIdeas(store).hasPrefix("No ideas yet"))
        store.apply(F.budget(.notConfigured))
        #expect(ProjectSummaryCard.placeholder(store).hasSuffix("once it is set up."))

        #expect(ThreadComposer.placeholder(store) == "The supervisor is stopped for this month.")
        store.apply(F.budget(.active))
        #expect(ThreadComposer.placeholder(store) == "Ask the supervisor about this project…")
        store.apply(F.state())
        store.discuss(Fixtures.id(101))
        #expect(ThreadComposer.placeholder(store) == "What do you think of this idea?")
    }

    @Test func asOfNamesTheCommitAndTheAge() {
        let summary = SummaryCardModel(F.summary)
        #expect(ProjectSummaryCard.asOf(summary, now: Fixtures.now) == "As of f9fe721 · 1h ago")
        let fresh = SummaryCardModel(ProjectSummary(projectPath: F.path, generatedAt: Fixtures.now, headSha: nil, body: ""))
        #expect(ProjectSummaryCard.asOf(fresh, now: Fixtures.now) == "As of just now")
    }

    // MARK: Editor

    /// The text view outlives its coordinator (the view goes while it resigns the keyboard).
    @Test func aFocusChangeAfterTheThreadEditorIsGoneIsIgnored() {
        let (model, page) = opened()
        weak var gone: ThreadEditorCoordinator?
        let textView = autoreleasepool {
            let editor = ThreadEditorCoordinator(model: model, page: page)
            gone = editor
            return editor.textView
        }
        #expect(gone == nil)
        textView.onFocusChange?(true)
        #expect(textView.onOptionArrow?(KeyInput(key: KeyEquivalent.upArrow.character, modifiers: .option)) == false)
    }

    @Test func theEditorSendsOnReturnAndBreaksLinesOnShiftReturn() {
        let (model, page) = opened()
        let editor = ThreadEditorCoordinator(model: model, page: page)
        let textView = editor.textView
        #expect(editor.perform(#selector(NSResponder.insertNewline(_:)), shift: true))
        #expect(textView.string == "\n")
        textView.string = "Line one\nLine two"
        editor.textDidChange(Notification(name: NSText.didChangeNotification))
        #expect(page.draft == "Line one\nLine two")
        #expect(editor.textView(textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(sent.all == [.sendThreadMessage(projectPath: F.path, text: "Line one\nLine two", ideaId: nil)])
        #expect(textView.string.isEmpty)
        #expect(!editor.perform(#selector(NSResponder.moveUp(_:)), shift: false))
    }

    @Test func theEditorTakesTheKeyboardWhenAskedAndEscapeGivesItBack() {
        let (model, page) = opened()
        let editor = ThreadEditorCoordinator(model: model, page: page)
        // Outside a window there is nothing to move.
        page.focusComposer()
        editor.sync(focusToken: page.composerFocusToken)

        let window = TestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.contentView?.addSubview(PromptEditor.scrollView(around: editor.textView))
        editor.sync(focusToken: page.composerFocusToken)
        #expect(window.firstResponder !== editor.textView)
        page.focusComposer()
        editor.sync(focusToken: page.composerFocusToken)
        #expect(window.firstResponder === editor.textView)
        #expect(model.isEditingText)

        #expect(editor.perform(#selector(NSResponder.cancelOperation(_:)), shift: false))
        #expect(window.firstResponder !== editor.textView)
        #expect(!model.isEditingText)
        #expect(model.isShowingProject)
    }
}

/// The project page (layout B) in dark and light: each tab, and the empty, not configured,
/// busy, loading, no-git and hostile states.
@MainActor
@Suite(.testWindows, .serialized, .snapshots(record: .missing))
struct ProjectPageSnapshotTests {
    typealias F = ProjectFixtures
    typealias A = AssistantFixtures

    static func window(_ model: AppModel) -> RootView {
        RootView(model: model, terminalHost: HostAddress("studio.local"), sidebar: SidebarLayout(isPinned: true))
    }

    /// Notes the supervisor keeps in mind, for the Overview and the Notes tab.
    static let notes = [
        ProjectNotesTests.note(1, "We release on Fridays."),
        ProjectNotesTests.note(2, "Never touch the -L mission-control tmux server in tests."),
        ProjectNotesTests.note(3, "Docs change in the same commit as behaviour."),
        ProjectNotesTests.note(4, "CI runs on the Studio."),
    ]

    /// A page of a host that serves the board, with a goal on it, notes, its branch and pull
    /// request, on `tab`.
    static func full(_ tab: ProjectTab = .overview) -> AppModel {
        let model = Models.projectPage(state: F.state(notes: notes))
        model.apply(hostFeatures: [.supervisorAssistant, .assistantEdits])
        model.apply(.boardState([A.plan, GoalWithSteps(goal: A.goal("Cut cold start under a second", id: Fixtures.id(901), follows: true), steps: [])]))
        model.apply(.gitInfo(GitFixtures.info(.project(path: F.path), branch: "main", worktree: nil, upstream: "origin/main")))
        model.selectProjectTab(tab)
        return model
    }

    @Test func populated() {
        let model = Self.full()
        model.projectPage?.discuss(Fixtures.id(102))
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project")
    }

    /// The Overview in a wide window: its blocks side by side.
    @Test func overviewWide() {
        let model = Self.full()
        assertAppearances(of: Self.window(model), size: CGSize(width: 1440, height: 900), named: "project-overview-wide")
    }

    @Test func sessionsTab() {
        assertAppearances(of: Self.window(Self.full(.sessions)), size: SnapshotSize.window, named: "project-sessions")
    }

    @Test func goalsTab() {
        assertAppearances(of: Self.window(Self.full(.goals)), size: SnapshotSize.window, named: "project-goals")
    }

    @Test func ideasTab() {
        let model = Self.full(.ideas)
        model.projectPage?.discuss(Fixtures.id(102))
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-ideas")
    }

    @Test func notesTab() {
        assertAppearances(of: Self.window(Self.full(.notes)), size: SnapshotSize.window, named: "project-notes-tab")
    }

    @Test func gitTab() {
        assertAppearances(of: Self.window(Self.full(.git)), size: SnapshotSize.window, named: "project-git")
    }

    /// A folder without git: "no git" in the header, and the reason in the Git tab.
    @Test func noGit() {
        let model = Self.full()
        model.apply(.projects([ProjectInfo(name: "mission-control", path: F.path, hasGit: false)]))
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-no-git")
        model.selectProjectTab(.git)
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-no-git-tab")
    }

    @Test func empty() {
        let model = Models.projectPage(state: F.state(summary: nil, ideas: [], thread: []))
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-empty")
    }

    @Test func notConfigured() {
        let model = Models.projectPage(budget: F.budget(.notConfigured), state: F.state(summary: nil, ideas: [], thread: []))
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-not-configured")
        model.selectProjectTab(.ideas)
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-not-configured-ideas")
    }

    @Test func busyAndLimited() {
        let model = Models.projectPage(
            budget: F.budget(.limited, spent: 162, reason: "Past the 80 % warning: only on-demand work runs"),
            state: F.state(ideas: [], busy: true)
        )
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-busy")
    }

    /// The last run failed: the Ideas tab says why beside its label.
    @Test func lastRunFailed() {
        let model = Self.full(.ideas)
        model.projectPage?.noteRunFailure(path: F.path, "supervisor: the API refused the request")
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-run-failed")
    }

    @Test func loadingAndStopped() {
        // ingest-worker has no sessions.
        let model = Models.projectPage(budget: F.budget(.stopped), state: nil, path: "/Users/me/code/ingest-worker")
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-loading")
    }

    @Test func hostileText() {
        let hostile = F.idea(
            7, kind: .opinion,
            title: "\u{1B}[1m**Totally safe** [ok](https://evil.example)\u{202E}",
            rationale: Fixtures.hostileDetail, prompt: Fixtures.hostileDetail, businessLogic: true, age: 1
        )
        let model = Models.projectPage(
            budget: nil,
            state: F.state(
                summary: ProjectSummary(projectPath: F.path, generatedAt: Fixtures.now, headSha: "\u{1B}[31mdeadbeef", body: Fixtures.hostileDetail),
                ideas: [hostile],
                thread: [F.message(1, .supervisor, Fixtures.hostileDetail)]
            )
        )
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-hostile")
        model.selectProjectTab(.ideas)
        assertAppearances(of: Self.window(model), size: SnapshotSize.window, named: "project-hostile-ideas")
    }
}
