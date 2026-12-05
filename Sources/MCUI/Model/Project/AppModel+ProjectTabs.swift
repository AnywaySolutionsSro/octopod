import Foundation

/// The project page's tabs (layout B): a click shows one; ⌘1–⌘7 show one and move the
/// keyboard into it, so its keys work at once. Leaving a tab lets go of what held the
/// keyboard in it (the board, the feed, an idea card), and the window takes it back: the
/// keyboard is never left in a view that is gone.
extension AppModel {
    /// The tabs the page offers. Goals only with a host that serves the board, as before.
    public var projectTabs: [ProjectTab] {
        ProjectTab.allCases.filter { $0 != .goals || hostServesAssistant }
    }

    /// A click on a tab: it shows, and nothing else takes the keyboard.
    public func selectProjectTab(_ tab: ProjectTab) {
        selectProjectTab(tab, keyboardGoesIn: false)
    }

    /// Shows `tab`. What held the keyboard in the tab it leaves lets go; the window takes the
    /// keyboard back unless the new tab is about to take it (`keyboardGoesIn`), so the two never
    /// race for it.
    private func selectProjectTab(_ tab: ProjectTab, keyboardGoesIn: Bool) {
        guard let page = projectPage, projectTabs.contains(tab), page.tab != tab else { return }
        if releaseKeyboard(leaving: page.tab, page: page), !keyboardGoesIn {
            blurToken += 1
        }
        page.select(tab)
    }

    /// ⌘1–⌘7: the tab shows with the keyboard in it: the board (Goals), the first idea's card
    /// (Ideas) or the note field (Notes); elsewhere the window keeps it. False when the page
    /// is not shown or does not offer the tab.
    func selectProjectTabByKey(_ tab: ProjectTab) -> Bool {
        guard let page = projectPage, projectTabs.contains(tab) else { return false }
        // Goals, Ideas and Notes have something to hold the keyboard, once the supervisor is set
        // up: Ideas only with an idea, Notes only while its field shows (not at 20 notes).
        let takesKeyboard = tab.needsSupervisor && !page.isNotConfigured && (tab != .ideas || !page.ideas.isEmpty)
            && (tab != .notes || page.noteFieldShows)
        selectProjectTab(tab, keyboardGoesIn: takesKeyboard)
        guard takesKeyboard else { return true }
        guard isTextInputFocused else {
            moveKeyboard(into: tab, page: page)
            return true
        }
        // A text field has the keyboard (the note field may be going with its tab): the tab
        // claims it on the next turn, once the field has let go, so the claim is not lost.
        DispatchQueue.main.async { [weak self] in
            self?.moveKeyboard(into: tab, page: page)
        }
        return true
    }

    /// The board, the first idea's card or the note field takes the keyboard, while `page` is
    /// still shown on `tab`.
    func moveKeyboard(into tab: ProjectTab, page: ProjectPageStore) {
        guard projectPage === page, page.tab == tab else { return }
        if tab == .goals {
            takeBoard()
        } else if tab == .ideas {
            page.requestKeyboardOnFirstIdea()
        } else {
            page.focusNoteField()
        }
    }

    /// What held the keyboard in the tab being left lets go of it. True when something did.
    private func releaseKeyboard(leaving tab: ProjectTab, page: ProjectPageStore) -> Bool {
        var released = false
        if tab == .goals, board.hasKeyboard {
            board.hasKeyboard = false
            released = true
        }
        if tab == .overview, let feed = projectFeed, feed.hasKeyboard {
            feed.keyboardChanged(false)
            released = true
        }
        if tab == .ideas, page.ideaWithKeyboard != nil {
            page.ideaWithKeyboard = nil
            released = true
        }
        return released
    }

    /// An idea's row on the Overview: the Ideas tab shows it, outlined, with the keyboard on
    /// its card, as "Open Idea" does.
    public func showIdeaOnPage(_ id: UUID) {
        guard let page = projectPage else { return }
        selectProjectTab(.ideas)
        page.reveal(id, now: clock())
    }

    /// The tab a ⌘-digit asks for while the page is shown; nil for any other key.
    func projectTabIntent(for input: KeyInput) -> KeyIntent? {
        guard isShowingProject else { return nil }
        return ShortcutCatalog.intent(for: input.canonical, in: [.projectPage])
    }

    /// A project page's tab is taking the keyboard: the board holds it, or an idea card or the
    /// note field is asked to take it. The window then leaves it to them (`RootView.focusKeyboard`).
    public var projectTabClaimsKeyboard: Bool {
        guard let page = projectPage else { return false }
        return board.hasKeyboard || page.keyboardRequest != nil || page.noteFieldWantsKeyboard
    }

    /// Something inside the tabs holds the keyboard: the board, the project's feed, an idea
    /// card or the note field (`ProjectPageStore.tabKeyboardIsTaken`).
    var tabKeyboardIsTaken: Bool {
        board.hasKeyboard || projectFeed?.hasKeyboard == true || projectPage?.ideaWithKeyboard != nil
            || editingFields.contains(.noteText)
    }
}
