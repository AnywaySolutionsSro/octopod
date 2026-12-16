import MCProtocol
import SwiftUI

/// The project's sessions (the Sessions tab): the board's rows, `j`/`k` to move, Open (or
/// `o`) to watch one.
struct ProjectSessionsSection: View {
    let model: AppModel
    let isLocal: Bool

    var body: some View {
        let rows = model.projectPageSessions
        VStack(alignment: .leading, spacing: Metrics.xs) {
            SectionLabel(title: "Sessions")
                .padding(.horizontal, Metrics.md)
                .padding(.bottom, Metrics.xs)
            if rows.isEmpty {
                Text("No sessions in this project. Start one with New session (⌘N).")
                    .font(Typography.secondary)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(Metrics.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(rows) { row in
                ProjectSessionRow(model: model, row: row, isSelected: row.id == model.selection.sessionId, isLocal: isLocal)
            }
        }
        .padding(Metrics.sm)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// A session row with an Open button beside it, and its changes and artifacts below.
struct ProjectSessionRow: View {
    let model: AppModel
    let row: SessionRowModel
    let isSelected: Bool
    let isLocal: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.xs) {
            HStack(spacing: Metrics.xs) {
                SessionRow(model: model, row: row, isSelected: isSelected)
                Button(action: open) {
                    Text("Open")
                }
                .buttonStyle(PillStyle(kind: .quiet))
                .help("Watch this session live")
            }
            HStack(spacing: Metrics.sm) {
                ReviewChangesButton(model: model, sessionId: row.id)
                ArtifactsButton(model: model, sessionId: row.id, projectName: row.projectName, isLocal: isLocal)
            }
            .padding(.leading, Metrics.md)
            .padding(.bottom, Metrics.xs)
        }
    }

    func open() {
        model.openLiveView(sessionId: row.id)
    }
}

/// The supervisor's summary of the project, as of a commit and a time, with Refresh.
struct ProjectSummaryCard: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            HStack(spacing: Metrics.sm) {
                SectionLabel(title: "Summary")
                Spacer(minLength: Metrics.sm)
                if page.busy {
                    ProgressView().controlSize(.small)
                }
                Button(action: refresh) {
                    PillLabel(title: "Refresh", symbol: "arrow.clockwise", key: nil)
                }
                .buttonStyle(PillStyle(kind: .outline))
                .disabled(!model.canRefreshProject)
            }
            content
        }
        .padding(Metrics.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    @ViewBuilder private var content: some View {
        if let summary = page.summary {
            Text(verbatim: Self.asOf(summary, now: model.now))
                .font(Typography.small)
                .foregroundStyle(Palette.textTertiary)
            ProjectMarkdown(text: summary.body, font: Typography.secondary, color: Palette.textPrimary, rendersMarkdown: true)
        } else {
            Text(verbatim: Self.placeholder(page))
                .font(Typography.secondary)
                .foregroundStyle(Palette.textSecondary)
        }
    }

    func refresh() {
        model.refreshProjectSummary()
    }

    static func asOf(_ summary: SummaryCardModel, now: Date) -> String {
        let age = Age.format(from: summary.generatedAt, to: now)
        let when = age == "now" ? "just now" : age + " ago"
        return summary.sha.map { "As of " + $0 + " · " + when } ?? "As of " + when
    }

    static func placeholder(_ page: ProjectPageStore) -> String {
        if page.isNotConfigured {
            return "The supervisor writes a summary of this project once it is set up."
        }
        if !page.hasLoaded {
            return "Loading the supervisor’s summary…"
        }
        return page.busy ? "The supervisor is writing a summary…" : "No summary yet. Refresh asks the supervisor for one."
    }
}

/// The Git tab: the project's Git panel in place (branch, pull request, checks, commits, kept
/// worktrees and its actions), or why a folder without git has none. The header's chip keeps
/// the facts fresh.
struct ProjectGitTab: View {
    let model: AppModel
    let projectPath: String

    var body: some View {
        if model.isGitProject(projectPath) {
            GitPanel(model: model.git, target: .project(path: projectPath), projectPath: nil)
                .padding(Metrics.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        } else {
            NoGitCard()
        }
    }
}
