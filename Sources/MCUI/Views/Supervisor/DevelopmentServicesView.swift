import MCProtocol
import SwiftUI

struct DevelopmentServicesView: View {
    let state: ManagerState
    let send: (ServiceCommand, UUID) -> Void
    @State private var preview: DevelopmentServicesForm.Preview?

    var body: some View {
        let form = DevelopmentServicesForm(state: state, send: send, preview: $preview)
        form.alert("Review Compose service", isPresented: reviewPresented($preview),
                   presenting: preview, actions: form.confirmation, message: form.message)
    }
}

struct DevelopmentServicesForm: View {
    let state: ManagerState
    let send: (ServiceCommand, UUID) -> Void
    @Binding var preview: Preview?
    @State var project: UUID?
    @State private var name = ""
    @State private var service = ""

    struct Preview: Identifiable {
        let id: UUID
        let command: ServiceCommand
        let text: String
    }

    private var projects: [StudioResource] {
        state.inventory?.resources.filter { $0.status == .managed } ?? []
    }

    private var enabled: Bool { state.mode == .active && state.authority(.services) != .forbidden }

    private func allowed(_ id: UUID?) -> Bool {
        guard enabled, let checkout = projects.first(where: { $0.id == id }) else { return false }
        return state.authority(.services, project: checkout.path) != .forbidden
    }

    var body: some View {
        Form {
            Section("Local Docker Compose") {
                if !enabled {
                    Text("Resume Manager and allow Services in Authority to check or run a service.")
                } else if projects.isEmpty {
                    Text("In Studio, scan the checkout and grant local management first.")
                } else {
                    Picker("Managed checkout", selection: $project) {
                        Text("Select a project").tag(nil as UUID?)
                        ForEach(projects) { item in Text(verbatim: item.path).tag(Optional(item.id)) }
                    }
                    TextField("Compose project name", text: $name)
                    TextField("Service name", text: $service)
                    Text("Inspect checks the local Compose file and one existing container. It does not create containers or run project files.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Inspect") {
                        if let project { send(.inspect(project: project, name: name, service: service), state.revision) }
                    }.disabled(!allowed(project) || name.isEmpty || service.isEmpty)
                }
            }
            ForEach(state.services ?? []) { item in
                Section {
                    let path = projects.first(where: { $0.id == item.project })?.path ?? "Checkout unavailable"
                    Text(verbatim: path).foregroundStyle(.secondary)
                    Text(verbatim: item.summary).textSelection(.enabled)
                    if let checked = item.checked {
                        Text("Checked \(checked.formatted())").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Refresh") { send(.refresh(item.id), state.revision) }.disabled(!allowed(item.project))
                        if !item.enrolled {
                            Button("Enroll…") {
                                preview = Preview(id: state.revision, command: .enroll(item.id),
                                    text: "Enroll this existing container for individual start, stop and restart confirmations?\n\n\(path)\n\(item.summary)")
                            }.disabled(!allowed(item.project) || !item.canEnroll)
                        } else {
                            ForEach(ServiceOperation.allCases, id: \.self) { action in
                                Button(action.rawValue.capitalized + "…") {
                                    preview = Preview(id: state.revision, command: .run(item.id, action),
                                                      text: path + "\n" + item.confirmation(action))
                                }.disabled(!allowed(item.project) || !item.permits(action))
                            }
                        }
                        Spacer()
                        Button("Forget", role: .destructive) { send(.forget(item.id), state.revision) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder func confirmation(_ request: Preview) -> some View {
        Button("Confirm") { send(request.command, request.id) }.disabled(request.id != state.revision)
        Button("Cancel", role: .cancel) {}
    }

    func message(_ request: Preview) -> Text {
        Text(verbatim: request.text)
    }
}
