import MCProtocol
import SwiftUI

/// The project page's **Artifacts** tab (⌘7, ART2): the newest artifacts across the project's
/// sessions (`ProjectArtifacts`), each with its session, folder and age, and Preview, Open
/// and Download (Show in Finder on the Studio). A click selects a row; ⌘O opens it.
struct ProjectArtifactsTab: View {
    let model: AppModel
    let isLocal: Bool

    var artifacts: ArtifactsModel { model.artifacts }
    var sessions: [SessionRowModel] { model.projectPageSessions }
    var rows: [ProjectArtifact] { ProjectArtifacts.rows(sessions, listings: artifacts.listings) }

    /// The tab's count: the rows, once a session has been listed.
    static func count(model: AppModel) -> String? {
        let sessions = model.projectPageSessions
        guard ProjectArtifacts.listed(sessions).contains(where: { model.artifacts.listings[$0.id] != nil }) else { return nil }
        return "\(ProjectArtifacts.rows(sessions, listings: model.artifacts.listings).count)"
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: Metrics.sm) {
            header(rows)
            if rows.isEmpty {
                Text(verbatim: artifacts.isLoading(sessions) ? "Looking for artifacts…" : Self.emptyText)
                    .font(Typography.secondary)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(Metrics.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProjectTabScroll {
                    LazyVStack(alignment: .leading, spacing: Metrics.sm) {
                        ForEach(rows) { row in
                            ArtifactRow(
                                model: artifacts, artifact: row.artifact, sessionId: row.sessionId, isLocal: isLocal, now: model.now,
                                isSelected: row.id == selected(rows)?.id, sessionName: row.sessionName)
                        }
                    }
                }
            }
            if let notice = artifacts.notice {
                Label {
                    Text(verbatim: notice)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(Typography.small)
                .foregroundStyle(Palette.danger)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: refresh)
        .sheet(isPresented: isPreviewing, content: previewSheet)
    }

    static let emptyText = "No artifacts yet. Files the project’s sessions create or change, build outputs and files they mention show up here."

    private func header(_ rows: [ProjectArtifact]) -> some View {
        HStack(spacing: Metrics.sm) {
            SectionLabel(title: "Newest artifacts")
            Spacer(minLength: Metrics.sm)
            if artifacts.isLoading(sessions) {
                ProgressView().controlSize(.small)
            }
            ArtifactOpenSelectedButton(isEnabled: selected(rows).map { ArtifactsModel.canOpen($0.artifact) } == true, action: openSelected)
            Button(action: refresh) {
                PillLabel(title: "Refresh", symbol: "arrow.clockwise", key: nil)
            }
            .buttonStyle(PillStyle(kind: .outline))
        }
        .padding(.horizontal, Metrics.xs)
    }

    func selected(_ rows: [ProjectArtifact]) -> ProjectArtifact? {
        artifacts.selected(rows, key: \.id)
    }

    func refresh() {
        artifacts.refresh(sessions: sessions)
    }

    /// ⌘O: opens the selected row.
    func openSelected() {
        guard let row = selected(rows) else { return }
        artifacts.open(row.artifact, sessionId: row.sessionId, isLocal: isLocal)
    }

    /// A preview opened from a row shows in its own sheet (`ArtifactsModel.Preview.isInline`).
    var isPreviewing: Binding<Bool> {
        Binding(get: { artifacts.preview?.isInline == true }, set: { if !$0 { closePreview() } })
    }

    @ViewBuilder func previewSheet() -> some View {
        if let preview = artifacts.preview {
            ArtifactPreviewView(preview: preview, isLocal: isLocal, onBack: closePreview, backTitle: "Close")
                .padding(Metrics.lg)
                .frame(width: ArtifactsPanel.size.width, height: ArtifactsPanel.size.height, alignment: .topLeading)
                .background(Palette.canvas)
        }
    }

    func closePreview() {
        artifacts.closePreview(isLocal: isLocal)
    }
}
