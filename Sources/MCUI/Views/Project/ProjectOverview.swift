import MCProtocol
import SwiftUI

/// The Overview tab, the left half of the page beside the Thread: what needs you, then the
/// summary with Refresh. Goals, ideas and notes have their own tabs.
struct ProjectOverview: View {
    let model: AppModel
    let page: ProjectPageStore
    let isLocal: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.lg) {
                ProjectNeedsYou(model: model, isLocal: isLocal)
                ProjectSummaryCard(model: model, page: page)
            }
            .padding(.horizontal, Metrics.xxs)
        }
        .revealSelectedSuggestion(model.projectFeed)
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
