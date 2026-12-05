import MCProtocol
import SwiftUI

/// The Overview tab: what needs you, then the summary with Refresh, goal progress, the top
/// ideas and the notes. Each block links to its tab, where the full functions live.
struct ProjectOverview: View {
    let model: AppModel
    let page: ProjectPageStore
    let isLocal: Bool

    /// Blocks sit side by side once each can have this width; one column below it.
    static let blockWidth: CGFloat = 300
    /// How many goals, ideas and notes the Overview lists.
    static let topCount = 3

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.lg) {
                ProjectNeedsYou(model: model, isLocal: isLocal)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.blockWidth), spacing: Metrics.lg, alignment: .top)],
                          alignment: .leading, spacing: Metrics.lg) {
                    ProjectSummaryCard(model: model, page: page)
                    if !page.isNotConfigured {
                        if model.hostServesAssistant {
                            OverviewGoals(model: model)
                        }
                        OverviewIdeas(model: model, page: page)
                        OverviewNotes(model: model, page: page)
                    }
                }
            }
            .padding(.horizontal, Metrics.xxs)
        }
        .scrollIndicators(.never)
    }
}

/// The project's sessions waiting on you, each with Open, Review changes and its artifacts,
/// and the project's suggestions (its environment problems). Hidden when nothing needs you.
struct ProjectNeedsYou: View {
    let model: AppModel
    let isLocal: Bool

    var body: some View {
        let waiting = Self.waiting(model.projectPageSessions)
        let feed = model.projectFeed
        if !waiting.isEmpty || feed?.rows.isEmpty == false {
            VStack(alignment: .leading, spacing: Metrics.sm) {
                if !waiting.isEmpty {
                    Text(verbatim: "NEEDS YOU")
                        .font(Typography.section)
                        .tracking(Typography.sectionTracking)
                        .foregroundStyle(Palette.warning)
                        .padding(.horizontal, Metrics.sm)
                    ForEach(waiting) { row in
                        ProjectSessionRow(model: model, row: row, isSelected: row.id == model.selection.sessionId, isLocal: isLocal)
                    }
                }
                if let feed {
                    SuggestionsFeed(model: model, store: feed, showsWhenEmpty: false)
                }
            }
            .padding(Metrics.sm)
            .flatLayer(
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous),
                stroke: Self.stroke(waiting: !waiting.isEmpty))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Needs you")
        }
    }

    /// Amber while a session waits on you; the plain stroke for suggestions alone.
    static func stroke(waiting: Bool) -> Color {
        waiting ? Palette.warning.opacity(0.45) : Palette.stroke
    }

    /// The sessions waiting on you, in the board's order.
    static func waiting(_ rows: [SessionRowModel]) -> [SessionRowModel] {
        rows.filter { $0.status == .waitingOnMe }
    }
}

/// A block's header: its label, what sits beside it, and a link to its tab with the tab's key.
struct OverviewBlockHeader<Accessory: View>: View {
    let title: String
    let link: String
    let tab: ProjectTab
    let model: AppModel
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: Metrics.sm) {
            SectionLabel(title: title)
            accessory
            Spacer(minLength: Metrics.sm)
            Button(action: open) {
                HStack(spacing: Metrics.xs) {
                    Text(verbatim: link)
                        .font(Typography.small.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                    KeyCap(label: tab.key.display)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open the \(tab.title) tab (\(tab.key.display))")
        }
    }

    func open() {
        model.selectProjectTab(tab)
    }
}

/// A block of the Overview, on a flat layer.
struct OverviewBlock<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            content
        }
        .padding(Metrics.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// The open goals' progress: done steps of all, a bar, and the next step.
struct OverviewGoals: View {
    let model: AppModel

    var body: some View {
        let open = Self.openGoals(model.board)
        OverviewBlock {
            OverviewBlockHeader(title: "Goals", link: "Open board", tab: .goals, model: model) { EmptyView() }
            if !model.board.hasLoaded {
                quiet(BoardView.loadingText)
            } else if open.isEmpty {
                quiet("No open goals. Add one on the board, or ask the Supervisor for a plan.")
            }
            ForEach(open.prefix(ProjectOverview.topCount)) { plan in
                OverviewGoalRow(plan: plan)
            }
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Typography.secondary)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The page's goals still open, in the board's order.
    static func openGoals(_ board: GoalBoardStore) -> [GoalWithSteps] {
        board.shownGoals.filter { GoalBoardStore.isOpen($0.goal) }
    }
}

/// One goal's progress on the Overview.
struct OverviewGoalRow: View {
    let plan: GoalWithSteps

    var body: some View {
        let counts = BoardProgress.counts(plan)
        VStack(alignment: .leading, spacing: Metrics.xs + 2) {
            HStack(spacing: Metrics.sm) {
                Text(verbatim: GoalRow.title(plan.goal))
                    .font(Typography.bodyEmphasis)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: Metrics.sm)
                if plan.goal.status == .paused {
                    Chip(text: "Paused", tone: .neutral, symbol: nil).fixedSize()
                } else if plan.goal.follows {
                    Chip(text: "Following", tone: .accent, symbol: "eye.fill").fixedSize()
                }
                Text(verbatim: GoalRow.progress(plan))
                    .font(Typography.monoSmall)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize()
            }
            if counts.total > 0 {
                ProgressView(value: Double(counts.done), total: Double(counts.total))
                    .progressViewStyle(.linear)
                    .tint(Palette.accent)
            }
            if let next = Self.next(plan) {
                Text(verbatim: next)
                    .font(Typography.small)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Next: step 3 · End-to-end test for a dropped host", or nil when no step is next.
    static func next(_ plan: GoalWithSteps) -> String? {
        guard let step = BoardProgress.next(in: plan.steps) else { return nil }
        let number = plan.steps.sorted { $0.order < $1.order }.prefix { $0.id != step.id }.count + 1
        return "Next: step \(number) · " + SupervisorText.line(step.title, maxLength: BoardLimits.titleBytes)
    }
}

/// The newest ideas, with the supervisor's state beside the label. A click on one shows it in
/// the Ideas tab with the keyboard on its card, as "Open Idea" does.
struct OverviewIdeas: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        OverviewBlock {
            OverviewBlockHeader(title: "Ideas", link: "All \(page.ideas.count)", tab: .ideas, model: model) {
                ProjectSupervisorStatus(page: page)
            }
            if page.ideas.isEmpty {
                Text(verbatim: ProjectIdeasTab.noIdeas(page))
                    .font(Typography.secondary)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(page.ideas.prefix(ProjectOverview.topCount)) { idea in
                OverviewIdeaRow(model: model, idea: idea)
            }
        }
    }
}

/// One idea on the Overview: its kind, title and state.
struct OverviewIdeaRow: View {
    let model: AppModel
    let idea: IdeaCardModel

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: Metrics.xs + 2) {
                HStack(spacing: Metrics.xs + 2) {
                    Chip(text: idea.kind.label, tone: .neutral, symbol: idea.kind.symbol).fixedSize()
                    if let status = IdeaCard.statusChip(idea.status) {
                        Chip(text: status.text, tone: status.tone, symbol: status.symbol).fixedSize()
                    }
                }
                Text(verbatim: idea.title)
                    .font(Typography.secondary.weight(.medium))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.md)
            .padding(.vertical, Metrics.sm)
            .background(Palette.well, in: RoundedRectangle(cornerRadius: Metrics.rowRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show this idea in the Ideas tab")
    }

    func open() {
        model.showIdeaOnPage(idea.id)
    }
}

/// The first notes, how many there are, and "Add a note…".
struct OverviewNotes: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        OverviewBlock {
            OverviewBlockHeader(title: "Notes", link: "Edit", tab: .notes, model: model) {
                Text(verbatim: ProjectNotes.count(page))
                    .font(Typography.small)
                    .foregroundStyle(Palette.textTertiary)
            }
            ForEach(page.notes.prefix(ProjectOverview.topCount)) { note in
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    Text(verbatim: "•").foregroundStyle(Palette.textTertiary)
                    Text(verbatim: note.text)
                        .font(Typography.secondary)
                        .foregroundStyle(Palette.textPrimary)
                        .lineLimit(2)
                }
            }
            if let more = Self.more(page) {
                Text(verbatim: more)
                    .font(Typography.small)
                    .foregroundStyle(Palette.textTertiary)
            }
            NoteField(model: model, page: page)
        }
    }

    /// "and 2 more" past the notes listed here; nil when every note is listed.
    static func more(_ page: ProjectPageStore) -> String? {
        let rest = page.notes.count - ProjectOverview.topCount
        return rest > 0 ? "and \(rest) more" : nil
    }
}
