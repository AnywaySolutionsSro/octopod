import MCProtocol
import SwiftUI

struct ManagerButton: View {
    let model: AppModel
    @State private var showing = false
    var body: some View {
        entry($showing)
            .buttonStyle(.borderless)
            .sheet(isPresented: $showing, content: sheet)
    }

    func entry(_ presented: Binding<Bool>) -> some View {
        Button {
            model.followManager()
            presented.wrappedValue = true
        } label: {
            Label("Manager", systemImage: "person.crop.circle.badge.clock")
        }
        .onAppear { model.followManager() }
    }

    func sheet() -> ManagerView { ManagerView(model: model) }
}

struct ManagerUpdatesMenu: View {
    let model: AppModel
    var body: some View {
        Menu("Review updates…") { choices }
            .fixedSize()
            .disabled(model.managerState?.authority(.updates) == .forbidden)
    }

    var choices: some View {
        ForEach(UpdateSelection.allCases, id: \.self) { scope in
            let matches = model.suggestions.items.filter { $0.kind == scope.kind }
            if !matches.isEmpty {
                Button("All visible \(scope.rawValue) (\(matches.count))") { model.prepareUpdates(scope) }
                if scope == .casks {
                    ForEach(matches) { item in
                        Button(item.subject) { model.prepareUpdates(scope, only: item.id) }
                    }
                }
            }
        }
    }
}

struct ManagerUpdateConfirmation: View {
    let model: AppModel
    let preview: ManagerPreview

    private var current: Bool {
        model.managerState?.revision == preview.revision && model.managerPreview?.reviewID == preview.reviewID
            && preview.matches(model.suggestions.items)
    }

    var runButton: some View {
        Button("Run on Studio") {
            guard current else { return }
            model.managerPreview = nil
            model.managerChange(.update(preview.batch.selection, only: preview.only, digest: preview.id),
                                revision: preview.revision, stillCurrent: {
                if preview.batch.allPages && !preview.matches(model.suggestions.items) {
                    model.showToast(.error, "The update list changed. Review the updates again.")
                    return false
                }
                return true
            })
        }
        .disabled(!current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            Text("Review updates").font(.title2.bold())
            ScrollView {
                if let report = preview.report {
                    Text(verbatim: report).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Divider().padding(.vertical, Metrics.sm)
                }
                Text(verbatim: preview.batch.summary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !current {
                Text("The Studio state or update list changed. Cancel and review the updates again.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") {
                    if model.managerPreview?.reviewID == preview.reviewID { model.managerPreview = nil }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                runButton.buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 520, height: 440)
    }
}

struct ManagerView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var draft = ManagerWorkDraft()
    @State private var advanced = false
    @State private var pendingPolicy: ManagerCommand?
    @State private var policyProject = ""
    @State private var mcpScope = ManagerMCPView.Scope()

    private enum Pane: String, CaseIterable {
        case work = "Work", sessions = "Sessions", memory = "Memory & updates", activity = "Activity"
        case authority = "Authority", studio = "Studio", services = "Services", deploy = "Deploy", mcp = "MCP"

        static let main: [Self] = [.sessions, .work, .memory, .activity]
        static let advanced: [Self] = [.authority, .studio, .services, .deploy, .mcp]

        var symbol: String {
            switch self {
            case .work: "checklist"
            case .sessions: "bubble.left.and.bubble.right"
            case .authority: "hand.raised"
            case .studio: "desktopcomputer"
            case .services: "server.rack"
            case .deploy: "paperplane"
            case .memory: "brain"
            case .mcp: "point.3.connected.trianglepath.dotted"
            case .activity: "waveform.path.ecg"
            }
        }
    }

    @State private var selected = Pane.sessions
    @State private var editingExceptions = false
    @State private var retained = Set<Pane>()

    private var available: Bool {
        model.connection == .connected && model.hostFeatures.contains(.developmentManager)
    }

    private func rows(_ destinations: [Pane]) -> some View {
        ForEach(destinations, id: \.self) { pane in
            Label(pane.rawValue, systemImage: pane.symbol)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(pane == selected ? Color.white : Color.primary)
                .tag(pane)
        }
    }

    func advancedButton(_ expanded: Binding<Bool>) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack(spacing: Metrics.sm) {
                Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).frame(width: 16)
                Text("Advanced")
            }.font(.body).foregroundStyle(.primary)
        }
        .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Metrics.md) {
                HStack {
                    Text("Alfred · Manager").font(.title2.bold())
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if available, let state = model.managerState { controls(state) }
            }
            .padding(.horizontal, Metrics.xl)
            .padding(.vertical, Metrics.lg)
            Divider()
            if model.connection != .connected {
                ContentUnavailableView("Studio disconnected", systemImage: "wifi.slash",
                                       description: Text("Reconnect to the Studio to check projects and manage work."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !available {
                ContentUnavailableView("Manager unavailable", systemImage: "desktopcomputer",
                                       description: Text("Update Octopod on the Studio and reconnect."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let state = model.managerState {
                HStack(spacing: 0) {
                    List(selection: $selected) {
                        rows(Pane.main)
                        Section(isExpanded: $advanced) {
                            rows(Pane.advanced)
                        } header: {
                            advancedButton($advanced).buttonStyle(.plain)
                        }
                    }
                    .onChange(of: advanced) {
                        if !advanced && Pane.advanced.contains(selected) { selected = .sessions }
                    }
                    .listStyle(.sidebar)
                    .disclosureGroupStyle(.automatic)
                    .onKeyPress(.rightArrow) { advanced = true; return .handled }
                    .onKeyPress(.leftArrow) { advanced = false; return .handled }
                    .frame(width: 208)
                    .accessibilityLabel("Manager sections")
                    .accessibilityHint("Use Right Arrow to show Advanced and Left Arrow to hide it.")
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        Text(selected.rawValue).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, Metrics.xl).padding(.top, Metrics.lg)
                        ZStack {
                            ForEach(Pane.allCases, id: \.self) { pane in
                                if pane == selected || retained.contains(pane) {
                                    detail(pane, state)
                                        .disabled(pane != selected)
                                        .allowsHitTesting(pane == selected)
                                        .accessibilityHidden(pane != selected)
                                        .opacity(pane == selected ? 1 : 0)
                                }
                            }
                        }
                    }
                }
                .onChange(of: selected) { _, pane in
                    if [.memory, .studio, .services, .deploy].contains(pane) { retained.insert(pane) }
                }
            } else {
                ProgressView("Reading Studio status…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Button("Refresh") { model.followManager() }.padding()
            }
        }
        .frame(minWidth: 740, idealWidth: 880, minHeight: 520, idealHeight: 620)
        // Never carry an unconfirmed change into a new revision or a host
        // with a different interpretation of the Updates permission.
        .onChange(of: model.managerState?.revision) {
            draft.invalidate()
            pendingPolicy = nil
            mcpScope = ManagerMCPView.Scope()
        }
        .onChange(of: model.managerLink) { draft.invalidate() }
        .onChange(of: model.hostFeatures.contains(.automaticUpdates)) { pendingPolicy = nil }
    }

    @ViewBuilder private func detail(_ pane: Pane, _ state: ManagerState) -> some View {
        switch pane {
        case .work: work(state)
        case .sessions: sessions(state)
        case .authority: policy(state)
        case .studio:
            Form {
                AlfredHealthSection(state: state)
                StudioInventoryView(inventory: state.inventory) { send(.inventory($0), state) }
            }.formStyle(.grouped)
        case .services:
            DevelopmentServicesView(state: state) { command, revision in
                model.managerChange(.service(command), revision: revision)
            }.disabled(model.connection != .connected)
        case .deploy:
            DeploymentView(state: state, send: sendDeployment)
                .disabled(model.connection != .connected)
        case .memory: preferences(state)
        case .mcp:
            ManagerMCPView(state: state, paths: projectPaths(state), change: { send(.mcp($0), state) }, scope: mcpScope)
                .disabled(model.connection != .connected)
        case .activity:
            List(Array(state.recentEvents.enumerated()), id: \.offset) { _, event in
                Text(verbatim: event)
            }
        }
    }

    private func send(_ command: ManagerCommand, _ state: ManagerState) {
        model.managerChange(command, revision: state.revision)
    }

    func sendDeployment(_ command: DeploymentCommand, revision: UUID) {
        model.managerChange(.deployment(command), revision: revision)
    }

    func enableButton(_ state: ManagerState) -> some View {
        Button("Enable Manager") { send(.enable, state) }
    }

    @ViewBuilder func controls(_ state: ManagerState) -> some View {
        if let claim = state.updateClaim {
            Text(verbatim: "Running or interrupted update · " + claim.label)
            Button("I checked this interrupted update. Clear the hold without retrying") {
                send(.acknowledgeUpdate(claim.id), state)
            }
        }
        HStack {
            Circle().fill(state.mode == .active ? Color.green : Color.secondary).frame(width: 8, height: 8)
            Text(state.mode.rawValue.capitalized).font(.headline)
            Spacer()
            if state.mode == .off {
                enableButton(state).buttonStyle(.borderedProminent)
            } else {
                if state.mode == .active {
                    Button("Pause") { send(.pause, state) }
                } else {
                    Button("Resume") { send(.resume, state) }
                }
                Button("Disable") { send(.disable, state) }
                Button("Emergency stop", role: .destructive) { send(.stop, state) }
            }
        }
    }

    private func projectPaths(_ state: ManagerState) -> [String] {
        (state.inventory?.resources ?? []).filter { $0.status == .managed && $0.provider }.map(\.path).sorted()
    }

    private func work(_ state: ManagerState) -> some View {
        Form {
            ManagerWork(model: model, state: state, draft: draft)
            if !model.pending.isEmpty {
                Label("Approvals are waiting in Inbox.", systemImage: "hand.raised").foregroundStyle(Palette.warning)
            }
            if let report = state.health, !report.host.isEmpty || !report.decisions.isEmpty || report.projects.contains(where: { !$0.issues.isEmpty }) {
                Section("Needs attention") {
                    Text(verbatim: report.overview)
                    if !report.decisions.isEmpty { Text("Open Suggestions to review available updates.") }
                }
            }
            ForEach(state.jobs.reversed()) { job in
                let phase = job.phase == .ownerHold ? "Owner hold" : job.phase.rawValue.capitalized
                Section(phase + " · " + job.agent.rawValue.capitalized) {
                    Text(verbatim: job.objective)
                    if let refs = job.prerequisites {
                        Text("After review of " + refs.map { String($0.uuidString.prefix(8)) }.joined(separator: ", ")).font(.caption)
                    }
                    Text(verbatim: job.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                        .foregroundStyle(.secondary).accessibilityLabel("Assignment ID \(job.id.uuidString)")
                    ForEach(Array((state.mcpReports ?? []).filter { $0.assignment == job.id }.enumerated()), id: \.offset) { _, report in
                        Text(report.result ? "Unverified worker result" : "Unverified worker progress").font(.caption.bold())
                        Text(verbatim: report.text).foregroundStyle(.secondary)
                    }
                    if let reason = job.reason { Text(verbatim: reason).foregroundStyle(.secondary) }
                    if job.phase == .ownerHold, job.worker != nil {
                        if let candidate = job.candidate { Text(verbatim: candidate).font(.caption.monospaced()) }
                        Button(job.candidate == nil ? "Return to Manager" : "Return to Manager and approve review") {
                            send(.continueJob(job.id), state)
                        }
                    }
                    if ![.cancelled, .complete].contains(job.phase) {
                        Button("Cancel assignment", role: .destructive) { send(.cancel(job.id), state) }
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private func sessions(_ state: ManagerState) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Metrics.sm) {
                    if state.managesAllModes != true {
                        Text("Update the Studio to manage sessions in every permission mode.")
                    } else if state.mode == .active {
                        Label("Automatic supervision is on", systemImage: "checkmark.circle.fill").font(.headline)
                        Text("Alfred follows current and new Claude and Codex sessions. Each keeps its permissions.")
                        Text("In Telegram, try “Tell Claude in my project to run the tests.” Use the project’s name.").foregroundStyle(.secondary)
                    } else {
                        Text(state.mode == .off ? "Choose Enable Manager to supervise current and future sessions."
                             : "Choose Resume to let Alfred manage sessions again.")
                    }
                    Text("Allow everything sessions can run commands without further approval.")
                        .font(.callout).foregroundStyle(.secondary)
                    if !model.sessions.isEmpty {
                        Button(editingExceptions ? "Hide controls" : "Edit exceptions") { editingExceptions.toggle() }
                        if editingExceptions {
                            Text("Manual leaves control with you. Assisted covers routine approvals. Managed restores supervision.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, Metrics.xs)
            }
            Section {
                if model.sessions.isEmpty { Text("No sessions yet.").foregroundStyle(.secondary) }
                ForEach(model.sessions) { session in
                    ownership(session, state)
                }
            }
        }.formStyle(.grouped)
    }

    private func ownership(_ session: SessionInfo, _ state: ManagerState) -> some View {
        let title = session.title ?? session.name
        let context = session.agent.rawValue.capitalized + " · " + session.projectPath
        let reason = unavailableReason(session, state)
        return HStack(spacing: Metrics.md) {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                Text(verbatim: title).fontWeight(.medium).lineLimit(2).help(title)
                Text(verbatim: context).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(context)
                Text(PermissionModeStyle.of(session.permissionMode).title).font(.callout)
                    .foregroundStyle(session.permissionMode == .bypass ? Color.red : Color.secondary)
                if let reason { Text(reason).foregroundStyle(.secondary).font(.callout) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if editingExceptions {
                Picker("Ownership for \(title) · \(context)", selection: Binding(
                    get: { state.control(of: session) },
                    set: { send(.transfer(session: session.id, to: $0), state) }
                )) {
                    ForEach(SessionControlMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(state.mode == .off || reason != nil)
            } else {
                Text(state.control(of: session).rawValue.capitalized).font(.callout.weight(.medium)).fixedSize()
            }
        }.padding(.vertical, Metrics.xs)
    }

    private func unavailableReason(_ session: SessionInfo, _ state: ManagerState) -> String? {
        guard session.drive == .structured else { return "Only structured sessions can change ownership." }
        guard session.restriction == nil else { return "This session is restricted." }
        guard session.agent != .unknown else { return "Only Claude and Codex are supported." }
        if state.managesAllModes != true && session.permissionMode.runNeedsPresence { return "Update the Studio first." }
        return nil
    }

    /// A restricted checkout can move back to Ask before provider admission.
    /// Do not add these paths to the provider list used by MCP.
    private func localPolicyPaths(_ state: ManagerState) -> [String] {
        guard state.authority(.delegate) != .forbidden else { return [] }
        return ManagerProject.choices(model.projects, state: state).filter { project in
            switch project.access {
            case .forbidden: project.resource?.provider == false
            case .review: state.authority(.delegate, project: project.path) == .ask
            default: false
            }
        }.map(\.path)
    }

    private func policy(_ state: ManagerState) -> some View {
        Form {
            Section("Permissions") {
                let localPaths = localPolicyPaths(state)
                let local = localPaths.contains(policyProject)
                let projects = (projectPaths(state) + localPaths).sorted()
                let missing = !policyProject.isEmpty && !projects.contains(policyProject)
                Picker("Scope", selection: $policyProject) {
                    Text("All projects").tag("")
                    ForEach(projects, id: \.self) { path in Text(verbatim: path).tag(path) }
                    if missing { Text("Unavailable · \(policyProject)").tag(policyProject) }
                }.onChange(of: policyProject) { pendingPolicy = nil }
                if local {
                    Text("This project has no provider access. Choose Ask to review access separately in Work.")
                        .foregroundStyle(.secondary)
                }
                ForEach(local ? [.delegate] : ManagerCapability.allCases, id: \.self) { kind in
                    let scope = policyProject.isEmpty ? nil : policyProject
                    Picker(kind.rawValue.capitalized, selection: Binding(
                        get: { state.authority(kind, project: scope) },
                        set: { pendingPolicy = .policy(kind, $0, project: scope) }
                    )) {
                        ForEach(local ? [.forbidden, .ask] : ManagerAuthority.allCases, id: \.self) {
                            Text($0.rawValue.capitalized).tag($0)
                        }
                    }.disabled(missing || (scope != nil && ![.delegate, .review, .initiative, .tests, .services].contains(kind)))
                }
                if model.hostFeatures.contains(.automaticUpdates), policyProject.isEmpty,
                   state.routineUpdates != true, [.notify, .autonomous].contains(state.authority(.updates)) {
                    Button("Review automatic maintenance…") {
                        pendingPolicy = .policy(.updates, state.authority(.updates), project: nil)
                    }
                }
                if !missing, case .policy(let kind, let level, let scope) = pendingPolicy {
                    Text("Change \(kind.rawValue) from \(state.authority(kind, project: scope).rawValue) to \(level.rawValue) for \(scope ?? "all projects") until changed?")
                    if kind == .tests && [.notify, .autonomous].contains(level) {
                        Text("Test runners execute project code with your account’s access. Enable this only for trusted projects.")
                    }
                    let automatic = kind == .updates && scope == nil && [.notify, .autonomous].contains(level)
                        && model.hostFeatures.contains(.automaticUpdates)
                    if automatic { Text(ManagerState.routineConsent) }
                    Button("Apply change") {
                        send(automatic ? .automaticUpdates(level) : .policy(kind, level, project: scope), state)
                        pendingPolicy = nil
                    }
                    Button("Discard") { pendingPolicy = nil }
                }
            }
            Stepper("Workers · \(state.workerLimit)", value: Binding(
                get: { state.workerLimit }, set: { send(.limit($0), state) }), in: 1...16)
        }.formStyle(.grouped)
    }

    private func preferences(_ state: ManagerState) -> some View {
        Form {
            Section("Telegram briefings · Studio time") {
                Stepper("Morning · \(state.morning):00", value: Binding(
                    get: { state.morning }, set: { send(.schedule(morning: $0, evening: state.evening), state) }), in: 0...state.evening - 1)
                Stepper("Evening · \(state.evening):00", value: Binding(
                    get: { state.evening }, set: { send(.schedule(morning: state.morning, evening: $0), state) }), in: state.morning + 1...23)
            }
            AlfredMemorySection(state: state) { send($0, state) }
                .disabled(model.connection != .connected)
        }.formStyle(.grouped)
    }
}
