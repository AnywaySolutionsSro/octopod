import MCProtocol
import SwiftUI

/// A sidebar entry can identify a folder for a local check. Only the Studio's
/// matching inventory entry can make it a candidate for admission or assignment.
struct ManagerProject: Identifiable, Equatable {
    enum Access: Equatable {
        case unchecked, unavailable, needsSetup, unsupported, noGit, excluded, forbidden
        case review(UUID, local: Bool)
        case ready
    }

    let path: String
    let label: String
    let resource: StudioResource?
    let access: Access
    var id: String { path }

    static func choices(_ projects: [ProjectInfo], state: ManagerState) -> [Self] {
        let resources = state.inventory?.resources ?? []
        var paths = Set<String>()
        var items = projects.filter { paths.insert($0.path).inserted }
        for item in resources where item.status == .managed && paths.insert(item.path).inserted {
            items.append(.init(name: (item.path as NSString).lastPathComponent, path: item.path))
        }
        let names = Dictionary(grouping: items, by: \.name)
        return items.map { project in
            let path = project.path
            let label = names[project.name]?.count == 1 ? project.name : project.name + " · " + path
            let resource = resources.first { $0.path == path }
            let access: Access
            if resources.contains(where: { $0.status == .excluded && path.hasPrefix($0.path + "/") }) {
                access = .excluded
            } else if !project.isGitRepository {
                access = .noGit
            } else if !path.hasPrefix("/") || path == "/" || path.utf8.count > 768 || path.hasPrefix("/Volumes/")
                        || path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
                        || path.rangeOfCharacter(from: .controlCharacters) != nil {
                access = .unsupported
            } else if let resource {
                switch resource.status {
                case .excluded: access = .excluded
                case .unavailable: access = .unavailable
                case .needsSetup: access = .needsSetup
                case .observed, .managed:
                    if state.authority(.delegate, project: path) == .forbidden {
                        access = .forbidden
                    } else if resource.status == .managed && resource.provider {
                        access = .ready
                    } else {
                        access = .review(resource.id, local: resource.status == .managed)
                    }
                }
            } else {
                access = .unchecked
            }
            return Self(path: path, label: label, resource: resource, access: access)
        }
    }
}

/// A review belongs to one choice in one sheet. Changing folders and coming
/// back, or cancelling and reopening, cannot revive a queued click or proof.
@MainActor @Observable
final class ManagerWorkDraft {
    enum Request: Equatable {
        case check(previous: Date?)
        case access(UUID)
    }

    var path = "" {
        didSet {
            invalidate()
            request = nil
            stale = false
        }
    }
    var worker = AgentKind.claude
    var objective = ""
    var splitTasks = false
    private(set) var review: UUID?
    private(set) var stale = false
    private(set) var request: Request?
    private(set) var generation = UUID()

    func invalidate() {
        if review != nil { stale = true }
        review = nil
        generation = UUID()
    }

    func beginReview() {
        invalidate()
        stale = false
        review = UUID()
    }

    func cancel(_ id: UUID) {
        guard review == id else { return }
        review = nil
    }

    // A rejected admission can return an error without a new inventory.
    // Remember only requests sent after authentication, never a cancelled check.
    func sent(_ command: ManagerCommand, inventory: StudioInventory?) {
        switch command {
        case .inventory(.scanFolder): request = .check(previous: inventory?.scannedAt)
        case .inventory(.admit(let id, _)): request = .access(id)
        default: break
        }
    }

    func scanCompleted(_ inventory: StudioInventory?) -> Bool {
        guard case .check(let previous) = request, let stamp = inventory?.scannedAt else { return false }
        return stamp != previous
    }
}

struct ManagerWork: View {
    let model: AppModel
    let state: ManagerState
    @Bindable var draft: ManagerWorkDraft
    let link: UUID
    let generation: UUID

    init(model: AppModel, state: ManagerState, draft: ManagerWorkDraft) {
        self.model = model
        self.state = state
        self.draft = draft
        link = model.managerLink
        generation = draft.generation
    }

    var body: some View {
        let projects = ManagerProject.choices(model.projects, state: state)
        let selected = projects.first { $0.path == draft.path }
        Section {
            if state.mode == .active {
                if projects.isEmpty && draft.path.isEmpty {
                    if model.hasProjectList {
                        VStack(alignment: .leading, spacing: Metrics.sm) {
                            Label("No projects yet", systemImage: "folder").font(.headline)
                            Text("Add a Git project in Settings → Projects, then return here to assign work.")
                        }.padding(.vertical, Metrics.xs)
                    } else {
                        ProgressView("Reading projects from the Studio…").controlSize(.small)
                    }
                } else {
                    Picker("Project", selection: $draft.path) {
                        Text("Choose a project").tag("")
                        ForEach(projects) { item in
                            Text(verbatim: item.label).tag(item.path)
                        }
                        if !draft.path.isEmpty && selected == nil {
                            Text("Unavailable").tag(draft.path)
                        }
                    }.help(selected?.label ?? "Choose a project")
                    if let selected {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: selected.path).textSelection(.enabled).font(.callout)
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if selected.access == .ready {
                                Spacer()
                                Label("Ready for new work", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green).font(.callout).fixedSize()
                            }
                        }
                        setup(selected)
                    } else if !draft.path.isEmpty {
                        Text("This project is no longer available. Check Settings → Projects or choose another project.")
                    } else {
                        let count = projects.count
                        let ready = projects.count { $0.access == .ready }
                        let summary = count == 1 ? "Alfred sees 1 project." : "Alfred sees \(count) projects."
                        Text(summary + (ready == 0 ? " Choose a project to review access." : " \(ready) ready for work."))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Metrics.sm) {
                    Label(state.mode == .off ? "Let Alfred supervise sessions" : "Continue managing work", systemImage: "person.crop.circle.badge.clock")
                        .font(.headline)
                    Text(state.mode == .off ? "Choose Enable Manager above to get started."
                         : "Choose Resume above to let Alfred supervise sessions and take on work again.")
                    Text("New assignments need separate access for each project.").foregroundStyle(.secondary)
                }.padding(.vertical, Metrics.sm)
            }
        } header: {
            if state.mode == .active { Text("New assignment in a separate worktree") }
        } footer: {
            VStack(alignment: .leading, spacing: Metrics.sm) {
                Label("Press ⌘J to chat with Alfred, even with Manager off.", systemImage: "bubble.left")
                Label(state.automaticSessions == true
                      ? "Already have a session? Open Sessions. This form only starts new work."
                      : "Open Sessions to give Alfred control of an existing session.", systemImage: "person.2")
            }.font(.callout).foregroundStyle(.secondary).padding(.top, Metrics.sm)
        }
        .onChange(of: selected) { draft.invalidate() }
        .onDisappear { draft.invalidate() }
    }

    private func current(_ item: ManagerProject) -> Bool {
        guard draft.generation == generation, draft.path == item.path, link == model.managerLink,
              model.connection == .connected, model.hostFeatures.contains(.developmentManager),
              let latest = model.managerState, latest.mode == .active, latest.revision == state.revision else { return false }
        return ManagerProject.choices(model.projects, state: latest).contains(item)
    }

    private func send(_ command: ManagerCommand, for item: ManagerProject) {
        guard current(item) else { return }
        model.managerChange(command, revision: state.revision, stillCurrent: { current(item) }) {
            draft.sent(command, inventory: state.inventory)
        }
    }

    @ViewBuilder private func setup(_ item: ManagerProject) -> some View {
        switch item.access {
        case .unchecked, .unavailable, .needsSetup:
            VStack(alignment: .leading, spacing: Metrics.sm) {
                if state.inventory?.truncated == true {
                    Text("Scan limit reached. Forget unused entries in Advanced → Studio, then try again.")
                } else if item.access == .needsSetup {
                    Text("The Studio needs a complete Git checkout. Check its Git files and try again.")
                } else if item.access == .unavailable || draft.scanCompleted(state.inventory) {
                    Text("The Studio couldn’t verify this folder. Check that it’s a local, readable Git checkout and try again.")
                }
                Text("The Studio checks this folder and rechecks earlier entries locally. No code is shared.").foregroundStyle(.secondary)
                Button("Check folder") {
                    send(.inventory(.scanFolder(item.path)), for: item)
                }
            }.padding(.vertical, Metrics.xs)
        case .review(let id, let local):
            VStack(alignment: .leading, spacing: Metrics.sm) {
                if let review = draft.review {
                    Label("Allow access to this checkout?", systemImage: "lock.open").font(.headline)
                    Text("Alfred can share project context, including code, with Anthropic and enrolled agents for assignments and reviews. Your approval rules still apply.")
                    Text("The Studio verifies this checkout before granting access. You can revoke access in Advanced → Studio.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel") { draft.cancel(review) }
                        Button("Allow access") {
                            guard draft.review == review else { return }
                            draft.cancel(review)
                            send(.inventory(.admit(id, provider: true)), for: item)
                        }
                    }
                } else {
                    Text(local ? "Local checks only. Review access before assigning work." : "Git project found. Review access before assigning work.")
                    if draft.stale { Text("The Studio changed. Review access again.").foregroundStyle(.secondary) }
                    Button("Review access…") {
                        if current(item) { draft.beginReview() }
                    }
                    if draft.request == .access(id) {
                        Text("If access failed, check this folder again. The Studio also rechecks earlier entries locally. No code is shared.")
                            .foregroundStyle(.secondary)
                        Button("Check folder again") { send(.inventory(.scanFolder(item.path)), for: item) }
                    }
                }
            }.padding(.vertical, Metrics.xs)
        case .ready: assignment(item)
        case .excluded:
            Text("In Advanced → Studio, choose Include for observation for any excluded parent, then for this folder if listed. Return here to check it.")
        case .noGit:
            Text("New assignments need Git. Choose a Git project or start a regular session in this folder.")
        case .unsupported:
            Text("Choose a local Git folder on the Studio with a short, absolute path outside hidden folders and mounted volumes.")
        case .forbidden:
            Text(state.authority(.delegate) == .forbidden
                 ? "Assignments are blocked for all projects. Check Delegate under Advanced → Authority → All projects."
                 : "Assignments are blocked. In Advanced → Authority, select this project and review Delegate.")
        }
    }

    @ViewBuilder private func assignment(_ item: ManagerProject) -> some View {
        Picker("Worker", selection: $draft.worker) {
            Text("Claude").tag(AgentKind.claude)
            Text("Codex").tag(AgentKind.codex)
        }
        TextField("Describe what you want done", text: $draft.objective, axis: .vertical).lineLimit(2...5)
        Toggle("One assignment per line", isOn: $draft.splitTasks)
        let lines = draft.splitTasks ? draft.objective.split(whereSeparator: \.isNewline).map(String.init) : [draft.objective]
        let tasks = draft.splitTasks ? lines.enumerated().compactMap { index, line in
            ManagerTask.listEntry(project: item.path, agent: draft.worker, line: line, index: index)
        } : [ManagerTask(project: item.path, objective: draft.objective.trimmingCharacters(in: .whitespacesAndNewlines), agent: draft.worker)]
        Button(draft.splitTasks ? "Queue \(tasks.count) assignments" : "Assign in a worktree") {
            send(.assignList(tasks), for: item)
        }.disabled(!(1...12).contains(tasks.count) || lines.count != tasks.count
            || !ManagerTask.distinct(tasks) || tasks.contains { $0.objective.isEmpty })
        if draft.splitTasks {
            Text(tasks.count == lines.count
                 ? "Up to 12 tasks. Start a line with after=1,2 to wait for earlier reviews. Each gets a separate worktree."
                 : "Check every line. Only earlier line numbers can follow after=, without spaces or repeats.").font(.caption)
        }
        Text("Alfred starts a worker in a separate worktree under your project rules, then requests a separate review.")
            .font(.callout).foregroundStyle(.secondary)
    }
}
