import MCProtocol
import SwiftUI

/// The page's header strip: the logo (a click offers Find a logo, Choose file… and Remove),
/// the name and path, the branch and pull request (opens Git…), the supervisor's state, the
/// project's parallel limit (with a host that keeps limits), and Ports, MCP servers and Back.
struct ProjectHeader: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        HStack(spacing: Metrics.md) {
            ProjectLogoButton(model: model, page: page)
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(verbatim: page.name)
                    .font(Typography.headline.weight(.bold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                Text(verbatim: page.displayPath)
                    .font(Typography.monoSmall)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Metrics.md)
            ProjectGitChip(model: model, projectPath: page.projectPath)
            if let budget = page.budget {
                BudgetPill(budget: budget)
                    .fixedSize()
            }
            ProjectParallelMenu(parallel: model.parallel, projectPath: page.projectPath)
            ProjectPortsButton(ports: model.ports, sessionIds: model.projectPageSessions.map(\.id))
            Button(action: mcpServers) {
                PillLabel(title: "MCP servers", symbol: "server.rack", key: nil)
            }
            .buttonStyle(PillStyle(kind: .outline))
            .fixedSize()
            .disabled(model.mcpServersUnavailable != nil)
            .help(model.mcpServersUnavailable ?? "Add, edit, remove and sign in to this project's MCP servers")
            Button(action: close) {
                PillLabel(title: "Back", symbol: "chevron.left", key: "esc")
            }
            .buttonStyle(PillStyle(kind: .outline))
            .fixedSize()
            .help("Leave the project page (Escape)")
        }
    }

    func close() {
        model.closeProjectPage()
    }

    func mcpServers() {
        model.openMcpServers(projectPath: page.projectPath)
    }
}

/// The small project logo. A click opens the logo's panel (`ProjectLogoCard`): Find a logo,
/// Choose file… and Remove, and what a search found. The file picker hangs here, outside
/// the panel, which closes as it opens.
struct ProjectLogoButton: View {
    static let size: CGFloat = 40
    /// The logo panel's width.
    static let panelWidth: CGFloat = 360

    let model: AppModel
    let page: ProjectPageStore
    @State var isOpen = false

    var body: some View {
        @Bindable var logos = model.logos
        Button(action: toggle) {
            ProjectBadge(logos: model.logos, projectPath: page.projectPath, name: page.name, size: Self.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("The project's logo: Find a logo, Choose file…, Remove")
        .accessibilityLabel("Project logo")
        .accessibilityHint("Find a logo, choose a file, or remove it")
        .popover(isPresented: $isOpen, arrowEdge: .bottom, content: panel)
        .fileImporter(isPresented: $logos.isPickingFile, allowedContentTypes: ProjectLogoCard.fileTypes, onCompletion: model.logoFilePicked)
        .onChange(of: model.logos.isPickingFile, pickingChanged)
    }

    func panel() -> some View {
        ProjectLogoCard(model: model, page: page)
            .padding(Metrics.sm)
            .frame(width: Self.panelWidth + 2 * Metrics.sm)
    }

    func toggle() {
        isOpen.toggle()
    }

    /// Choose file… was pressed: the panel makes way for the file picker.
    func pickingChanged(_ old: Bool, _ picking: Bool) {
        if picking {
            isOpen = false
        }
    }
}

/// The project's branch and pull request, as a chip that opens Git…; "no git" for a folder
/// that is not a repository. It keeps the project's Git facts fresh while the page shows.
struct ProjectGitChip: View {
    let model: AppModel
    let projectPath: String

    var body: some View {
        if model.isGitProject(projectPath) {
            let info = model.git.info[.project(path: projectPath)]
            Button(action: open) {
                HStack(spacing: Metrics.xs + 1) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10, weight: .bold))
                    Text(verbatim: Self.label(info))
                        .font(Typography.small.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220)
                    if let pr = info?.pullRequest {
                        Chip(text: Self.pullRequest(pr), tone: GitStyle.tone(pr.state)).fixedSize()
                    }
                }
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, Metrics.sm + 2)
                .frame(height: 26)
                .background(Palette.neutralSoft, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Branch and pull request: opens Git…")
            .modifier(GitRefresh(model: model.git, target: .project(path: projectPath)))
        } else {
            NoGitTag()
        }
    }

    /// The branch ("main"), or "Git" until the host has answered.
    static func label(_ info: GitInfo?) -> String {
        info.map(GitStyle.branchLabel) ?? "Git"
    }

    /// The pull request and its state, toned as its state: "#41 Open", "#41 Merged", "#41 Draft".
    static func pullRequest(_ pr: PullRequestInfo) -> String {
        "#\(pr.number) " + GitStyle.label(pr.state)
    }

    func open() {
        model.git.showProject(projectPath)
    }
}

/// "Supervisor · Active", "Limited · $162 of $200", "Stopped", or "Not configured" with a
/// way into Settings. The reason is the tooltip.
struct BudgetPill: View {
    let budget: BudgetPillModel

    var body: some View {
        HStack(spacing: Metrics.sm) {
            Chip(text: "Supervisor · " + budget.label, tone: Self.tone(budget.tone))
                .help(budget.reason)
            if budget.state == .notConfigured {
                SettingsLink {
                    Text("Set up in Settings")
                        .font(Typography.small.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: Metrics.pillHeight)
    }

    static func tone(_ tone: BudgetPillModel.Tone) -> ChipTone {
        switch tone {
        case .success: .success
        case .warning: .signal
        case .neutral: .neutral
        case .danger: .danger
        }
    }
}

/// The dev servers of the project's sessions, once it has any session.
struct ProjectPortsButton: View {
    let ports: PortsModel
    let sessionIds: [String]

    var body: some View {
        if !sessionIds.isEmpty {
            // A new button per set of sessions, so what it watches follows them.
            PortsButton(ports: ports, sessionIds: sessionIds)
                .id(sessionIds)
                .fixedSize()
        }
    }
}
