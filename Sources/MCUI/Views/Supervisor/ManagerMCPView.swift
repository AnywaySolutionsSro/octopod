import CryptoKit
import MCProtocol
import SwiftUI

/// The only copy of a newly issued signing key lives in this view. The Studio
/// receives a public key and the exact scope confirmed by the owner.
struct ManagerMCPView: View {
    let state: ManagerState
    let paths: [String]
    let change: (MCPAccessChange) -> Void
    @Observable final class Scope {
        var project = ""
        var role = MCPGrant.Role.manager
        var assignment: UUID?
        var send = false
        var interrupt = false
        var hours = 1
    }

    @Bindable var scope: Scope
    @State private var issued: (id: UUID, key: Curve25519.Signing.PrivateKey)?
    @State private var revealing = false

    private var jobs: [ManagerAssignment] {
        state.jobs.filter { job in
            guard job.project == scope.project else { return false }
            if job.phase == .queued { return scope.role == .manager }
            guard job.phase == .running, let worker = job.worker else { return false }
            return state.owners[worker] == .managed
        }
    }

    private var selected: ManagerAssignment? { jobs.first { $0.id == scope.assignment } }

    private var controls: [MCPGrant.Control] {
        guard scope.role == .manager, let selected else { return [] }
        if selected.phase == .queued { return [.start] }
        var result: [MCPGrant.Control] = []
        if scope.send { result.append(.send) }
        if scope.interrupt { result.append(.interrupt) }
        return result
    }

    private var eligible: Bool {
        guard state.mode == .active, paths.contains(scope.project) else { return false }
        if scope.role == .worker { return selected?.worker != nil }
        return scope.assignment == nil || !controls.isEmpty
    }

    var body: some View {
        Form {
            if let issued, let client = state.mcpClients?.first(where: { $0.id == issued.id }),
               client.publicKey == issued.key.publicKey.rawRepresentation {
                Section("New MCP client · " + String(issued.id.uuidString.prefix(8))) {
                    Text("Run octopod-mcp on the Studio. Inject MC_OCTOPOD_MCP_KEY from the client’s secret store. Keep it out of prompts and configuration files.")
                    if revealing {
                        Text(verbatim: issued.key.rawRepresentation.base64EncodedString())
                            .font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                        Button("Hide permanently") { forget() }
                    } else {
                        Button("Reveal key once") { revealing = true }
                    }
                }
            } else {
                enrollment
            }
            ForEach(state.mcpClients ?? []) { client in
                Section(client.role.rawValue.capitalized + " · " + String(client.id.uuidString.prefix(8))) {
                    Text(verbatim: client.project)
                    if let id = client.assignment { Text(verbatim: id.uuidString).textSelection(.enabled) }
                    if let session = client.session { Text(verbatim: "Worker " + session) }
                    if !client.controls.isEmpty {
                        Text(verbatim: "Controls · " + client.controls.map(\.rawValue).joined(separator: ", "))
                    }
                    Text("Expires \(Date(timeIntervalSince1970: TimeInterval(client.expires)).formatted())")
                    Button("Revoke access", role: .destructive) { change(.revoke(client.id)) }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: scope.project) { scope.assignment = nil }
        .onChange(of: scope.role) { scope.assignment = nil }
        .onChange(of: scope.assignment) { scope.send = false; scope.interrupt = false }
        .onDisappear { forget() }
    }

    private var enrollment: some View {
        Section("MCP clients on the Studio") {
            Picker("Git project", selection: $scope.project) {
                Text("Choose a project").tag("")
                ForEach(paths, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            Picker("Client", selection: $scope.role) {
                Text("External manager").tag(MCPGrant.Role.manager)
                Text("Development worker").tag(MCPGrant.Role.worker)
            }
            Text(scope.role == .manager
                 ? "Read session status and assignment objectives in this project and request review."
                 : "Read one worker’s brief and submit progress or results for verification.")
            Picker(scope.role == .manager ? "Additional control" : "Assignment", selection: $scope.assignment) {
                Text(scope.role == .manager ? "None" : "Select a worker").tag(UUID?.none)
                ForEach(jobs) { job in
                    Text(verbatim: String(job.id.uuidString.prefix(8)) + " · " + job.objective).tag(Optional(job.id))
                }
            }
            if let selected {
                Text(verbatim: selected.objective)
                Text(verbatim: selected.id.uuidString).textSelection(.enabled)
                if let worker = selected.worker {
                    Text(verbatim: "Worker " + worker)
                    if scope.role == .manager {
                        Toggle("Allow sending messages", isOn: $scope.send)
                        Toggle("Allow interrupting a turn", isOn: $scope.interrupt)
                    }
                } else {
                    Text("Allow requesting dispatch of this queued assignment.")
                }
            }
            Stepper("Access for \(scope.hours) h", value: $scope.hours, in: 1...24)
            Button("Enroll MCP client") {
                let key = Curve25519.Signing.PrivateKey()
                let client = MCPGrant(publicKey: key.publicKey.rawRepresentation, role: scope.role, project: scope.project,
                                      assignment: scope.assignment, session: selected?.worker, controls: controls,
                                      expires: Int(Date().timeIntervalSince1970) + scope.hours * 3600)
                issued = (client.id, key)
                revealing = false
                change(.enroll(client))
            }.disabled(!eligible)
        }
    }

    private func forget() {
        revealing = false
        issued = nil
    }
}
