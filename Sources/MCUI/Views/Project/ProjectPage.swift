import MCProtocol
import SwiftUI

/// A project's page, layout B: the header strip on top; below it the tabs (Overview,
/// Sessions, Goals, Ideas, Notes, Git, Artifacts) on the left and the Thread with the supervisor always
/// docked on the right. On Overview the two share the width equally; on the other tabs the
/// Thread is `threadWidth` wide. Drawn on flat layers.
struct ProjectPage: View {
    let model: AppModel
    let page: ProjectPageStore
    /// The host runs on this Mac (artifacts are revealed, not downloaded).
    let isLocal: Bool

    /// The docked Thread's width beside every tab but Overview. The tabs keep at least
    /// `CardTextLayout.minColumnWidth`, the width an idea card's text is measured at, even in
    /// the narrowest window.
    static let threadWidth: CGFloat = 380

    var body: some View {
        let width = Self.threadWidths(page.tab)
        VStack(alignment: .leading, spacing: Metrics.lg) {
            ProjectHeader(model: model, page: page)
            HStack(alignment: .top, spacing: Metrics.lg) {
                VStack(alignment: .leading, spacing: Metrics.md) {
                    ProjectTabBar(model: model, page: page)
                    ProjectTabContent(model: model, page: page, isLocal: isLocal)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(minWidth: CardTextLayout.minColumnWidth, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                // The same column on every tab, only its width changes: the Thread keeps its
                // scroll position, its draft and the keyboard.
                ProjectThreadColumn(model: model, page: page)
                    .frame(minWidth: width.min, maxWidth: width.max, maxHeight: .infinity)
            }
        }
        .padding(Metrics.contentInset)
        .background { ProjectBoardKeeper(model: model, projectPath: page.projectPath) }
    }
}

extension ProjectPage {
    /// The Thread's width on `tab`: as flexible as the tabs' column on Overview, which it
    /// halves; `threadWidth` on the others.
    static func threadWidths(_ tab: ProjectTab) -> (min: CGFloat?, max: CGFloat) {
        tab == .overview ? (nil, .infinity) : (threadWidth, threadWidth)
    }
}

/// The tab bar: each tab with its count, the shown one underlined with its key. A click
/// shows a tab; ⌘1–⌘7 also move the keyboard into it (`AppModel.selectProjectTabByKey`).
/// Where the full row does not fit (Overview's half of a narrow window) the tabs sit closer
/// and the key goes; it stays in each tab's tooltip.
struct ProjectTabBar: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // At its full width or not at all: a tab never squeezes into two lines.
            row(spacing: Metrics.lg, showsKey: true).fixedSize(horizontal: true, vertical: false)
            row(spacing: Metrics.md, showsKey: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.xs)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.stroke).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project tabs")
    }

    private func row(spacing: CGFloat, showsKey: Bool) -> some View {
        HStack(spacing: spacing) {
            ForEach(model.projectTabs) { tab in
                ProjectTabButton(
                    model: model, tab: tab, count: Self.count(tab, model: model, page: page), isSelected: page.tab == tab,
                    showsKey: showsKey)
            }
            Spacer(minLength: 0)
        }
    }

    /// What a tab counts: sessions, open goals, ideas, notes ("3/20"), artifacts; nothing for Overview
    /// and Git, nor for the supervisor's tabs until it is set up and has loaded.
    static func count(_ tab: ProjectTab, model: AppModel, page: ProjectPageStore) -> String? {
        let supervisorReady = page.hasLoaded && !page.isNotConfigured
        switch tab {
        case .overview, .git: return nil
        case .sessions: return "\(model.projectPageSessions.count)"
        case .artifacts: return ProjectArtifactsTab.count(model: model)
        case .goals:
            guard supervisorReady, model.board.hasLoaded else { return nil }
            return "\(model.board.shownGoals.filter { GoalBoardStore.isOpen($0.goal) }.count)"
        case .ideas: return supervisorReady ? "\(page.ideas.count)" : nil
        case .notes: return supervisorReady ? "\(page.noteCount)/\(SupervisorNoteLimits.maxNotes)" : nil
        }
    }
}

/// One tab: its title and count, underlined while shown, with its key beside it then.
struct ProjectTabButton: View {
    let model: AppModel
    let tab: ProjectTab
    let count: String?
    let isSelected: Bool
    /// The shown tab's key beside it; not where the row is tight (`ProjectTabBar`).
    var showsKey = true

    var body: some View {
        Button(action: select) {
            HStack(spacing: Metrics.xs + 2) {
                Text(verbatim: tab.title)
                    .font(Typography.bodyEmphasis)
                    .lineLimit(1)
                    .foregroundStyle(isSelected ? Palette.textPrimary : Palette.textSecondary)
                if let count {
                    Text(verbatim: count)
                        .font(Typography.numeric)
                        .foregroundStyle(Palette.textTertiary)
                }
                if isSelected, showsKey {
                    KeyCap(label: tab.key.display)
                }
            }
            .padding(.vertical, Metrics.sm + 2)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isSelected ? Palette.accent : .clear)
                    .frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tab.title + " (" + tab.key.display + ")")
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(tab, count: count)))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// A click: the tab shows (`AppModel.selectProjectTab`).
    func select() {
        model.selectProjectTab(tab)
    }

    /// "Ideas, 4", for VoiceOver.
    static func accessibilityLabel(_ tab: ProjectTab, count: String?) -> String {
        count.map { tab.title + ", " + $0 } ?? tab.title
    }
}

/// The shown tab's content. Goals, Ideas and Notes say the supervisor isn't set up until it is.
struct ProjectTabContent: View {
    let model: AppModel
    let page: ProjectPageStore
    let isLocal: Bool

    var body: some View {
        if page.tab.needsSupervisor, page.isNotConfigured {
            ProjectTabScroll { SupervisorNotConfiguredNote() }
        } else {
            switch page.tab {
            case .overview: ProjectOverview(model: model, page: page, isLocal: isLocal)
            case .sessions: ProjectTabScroll { ProjectSessionsSection(model: model, isLocal: isLocal) }
            case .goals: ProjectTabScroll { BoardView(model: model, projectPath: page.projectPath) }
            case .ideas: ProjectIdeasTab(model: model, page: page)
            case .notes: ProjectTabScroll { ProjectNotes(model: model, page: page) }
            case .git: ProjectTabScroll { ProjectGitTab(model: model, projectPath: page.projectPath) }
            case .artifacts: ProjectArtifactsTab(model: model, isLocal: isLocal)
            }
        }
    }
}

/// A tab's own scroll view.
struct ProjectTabScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, Metrics.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}

/// Keeps the project's goals coming while the page shows, whichever tab is in front: the
/// Goals tab's count reads them. Only with a host that serves the
/// board.
struct ProjectBoardKeeper: View {
    let model: AppModel
    let projectPath: String

    var body: some View {
        if model.hostServesAssistant {
            Color.clear
                .onAppear(perform: open)
                .onDisappear(perform: model.closeBoard)
                .onChange(of: projectPath, projectChanged)
        }
    }

    func open() {
        model.openBoard(projectPath: projectPath)
    }

    /// Another project's page in the same place: the board follows it.
    func projectChanged(_ old: String, _ path: String) {
        model.showBoard(projectPath: path)
    }
}
