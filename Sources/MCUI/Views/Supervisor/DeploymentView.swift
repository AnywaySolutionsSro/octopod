import MCProtocol
import SwiftUI

struct DeploymentView: View {
    let state: ManagerState
    let send: (DeploymentCommand, UUID) -> Void
    @State private var preview: DeploymentForm.Preview?

    var body: some View {
        let form = DeploymentForm(state: state, send: send, preview: $preview)
        form.sheet(item: $preview, content: form.confirmation)
    }
}

struct DeploymentForm: View {
    let state: ManagerState
    let send: (DeploymentCommand, UUID) -> Void
    @Binding var preview: Preview?
    @State private var repository = ""
    @State private var environment = DeploymentTarget.Environment.staging
    @State private var tag = ""
    @State private var deploy = ""
    @State private var recover = ""
    @State private var host = ""
    @State private var candidate = ""

    struct Preview: Identifiable {
        let id: UUID
        let command: DeploymentCommand
        let summary: String
    }

    var body: some View {
        Form {
            if state.mode != .active {
                Text("Enable and resume Manager before enrolling or dispatching a workflow.")
            }
            if let current = state.deployment {
                Section("GitHub Actions") {
                    Text(verbatim: current.summary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if !current.enrolled { review("Enroll…", .enroll) }
                        if current.operation?.unresolved == true { review("Refresh…", .refresh) }
                        Spacer()
                        review("Forget…", .forget)
                    }
                }
            }
            if state.deployment?.enrolled == true {
                Section("Release") {
                    TextField("Commit to deploy", text: $candidate, prompt: Text("40 lowercase hex digits"))
                    Text("Deploy and Recover each require confirmation. Check Authority if a control is unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        review("Deploy…", .deploy(candidate.replacingOccurrences(of: " ", with: "")))
                        if state.deployment?.recovery != nil { review("Recover…", .recover) }
                    }
                }
            } else {
                Section("One GitHub Actions target") {
                    Text("Use a trusted workflow pair in an immutable release. Provision the repository credential in the Studio Keychain first.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Repository", text: $repository, prompt: Text("owner/repository"))
                    Picker("Environment", selection: $environment) {
                        ForEach(DeploymentTarget.Environment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    TextField("Workflow release tag", text: $tag)
                    TextField("Deployment workflow", text: $deploy, prompt: Text("deploy.yml"))
                    TextField("Recovery workflow", text: $recover, prompt: Text("recover.yml"))
                    TextField("Health host", text: $host, prompt: Text("staging.example.org"))
                    review("Inspect…", .inspect(DeploymentTarget(repository: repository, environment: environment, tag: tag,
                        deploy: deploy, recover: recover, healthHost: host)))
                }
            }
        }
        .formStyle(.grouped)
    }

    func confirmation(_ request: Preview) -> some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            Text("Review GitHub Actions").font(.title2.bold())
            ScrollView {
                Text(verbatim: request.summary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel") { preview = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if request.id != state.revision { Text("Manager changed. Review again.") }
                Button("Confirm") {
                    preview = nil
                    send(request.command, request.id)
                }.disabled(request.id != state.revision)
            }
        }.padding(24).frame(width: 550, height: 440)
    }

    private func review(_ title: String, _ command: DeploymentCommand) -> some View {
        let summary = command.confirmation(in: state)
        return Button(title) {
            if let summary { preview = Preview(id: state.revision, command: command, summary: summary) }
        }.disabled(summary == nil)
    }
}
