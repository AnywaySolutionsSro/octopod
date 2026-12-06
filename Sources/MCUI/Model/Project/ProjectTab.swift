import MCProtocol
import SwiftUI

/// The tabs of a project page (layout B): Overview, Sessions, Goals, Ideas, Notes, Git and
/// Artifacts.
/// ⌘1–⌘7 switch them while the page is shown (`ShortcutCatalog.projectTabs`).
public enum ProjectTab: Int, CaseIterable, Hashable, Sendable, Identifiable {
    case overview, sessions, goals, ideas, notes, git, artifacts

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .overview: "Overview"
        case .sessions: "Sessions"
        case .goals: "Goals"
        case .ideas: "Ideas"
        case .notes: "Notes"
        case .git: "Git"
        case .artifacts: "Artifacts"
        }
    }

    /// ⌘1 for Overview … ⌘6 for Git, ⌘7 for Artifacts.
    public var key: KeyInput {
        KeyInput(key: Character("\(rawValue + 1)"), modifiers: .command)
    }

    /// The tab needs the supervisor: until it is set up it says so instead.
    var needsSupervisor: Bool {
        self == .goals || self == .ideas || self == .notes
    }
}

extension ProjectPageStore {
    /// Shows `tab`. Nothing else moves: the caller says where the keyboard goes.
    /// A request for the note field that was not used goes with the tab it was made for.
    func select(_ tab: ProjectTab) {
        self.tab = tab
        noteFieldWantsKeyboard = false
    }

    /// "Add a note…" is drawn: the project has fewer than its twenty notes.
    var noteFieldShows: Bool {
        noteCount < SupervisorNoteLimits.maxNotes
    }

    /// The note field takes the keyboard when it is drawn (⌘5); never while it is not, so the
    /// request can't outlive it and take the keyboard later unasked.
    func focusNoteField() {
        noteFieldWantsKeyboard = noteFieldShows
    }

    /// The field acted on the request.
    func noteFieldTookKeyboard() {
        noteFieldWantsKeyboard = false
    }

    /// The first idea's card takes the keyboard (⌘4): a one-shot request, as "Open Idea" makes.
    func requestKeyboardOnFirstIdea() {
        revealToken &+= 1
        keyboardRequest = ideas.first.map { KeyboardRequest(ideaId: $0.id, token: revealToken) }
    }
}
