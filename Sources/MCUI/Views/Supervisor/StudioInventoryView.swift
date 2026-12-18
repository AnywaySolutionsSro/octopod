import MCProtocol
import SwiftUI

struct StudioInventoryView: View {
    let inventory: StudioInventory?
    let send: (InventoryCommand) -> Void
    @State private var folder = ""
    @State private var admission: StudioResource?

    var body: some View {
        DisclosureGroup("Studio inventory · \(inventory?.resources.count ?? 0)") {
            VStack(alignment: .leading, spacing: Metrics.md) {
                Text("Scan project sources and common development folders on the Studio. Only local folder identities and file names are checked. Discovery grants no access to providers.")
                    .foregroundStyle(Palette.textSecondary)
                HStack {
                    Button("Scan Studio") { send(.scan) }
                    TextField("Absolute development folder on Studio", text: $folder)
                    Button("Scan folder") { send(.scanFolder(folder)) }
                        .disabled(!folder.hasPrefix("/") || folder.utf8.count > 768)
                }
                if let date = inventory?.scannedAt {
                    Text("Last scan \(date.formatted())").foregroundStyle(Palette.textSecondary)
                }
                if inventory?.truncated == true {
                    Text("Scan limit reached. Choose a smaller folder or forget unused entries.").foregroundStyle(Palette.warning)
                }
                ForEach(inventory?.resources ?? []) { item in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: Metrics.xxs) {
                            Text(verbatim: item.path).textSelection(.enabled)
                            Text(verbatim: item.kind + " · " + item.status.rawValue + (item.provider ? " · Provider access" : ""))
                            Text(verbatim: item.evidence.joined(separator: " · ")).foregroundStyle(Palette.textSecondary)
                            Text("Last seen \(item.lastSeen.formatted())").foregroundStyle(Palette.textSecondary)
                        }
                        Spacer()
                        Menu("Access") {
                            access(item, selection: $admission)
                        }
                        .fixedSize()
                    }
                }
            }
            .font(Typography.small)
            .confirmationDialog("Manage this checkout?", isPresented: reviewPresented($admission),
                                presenting: admission, actions: choices, message: warning)
        }
    }

    @ViewBuilder func access(_ item: StudioResource, selection: Binding<StudioResource?>) -> some View {
        if item.status == .excluded {
            Button("Include for observation") { send(.include(item.id)) }
        } else {
            if item.status == .observed || item.status == .managed {
                Button("Manage access…") { selection.wrappedValue = item }
            }
            Button("Exclude") { send(.exclude(item.id)) }
        }
        Button("Forget", role: .destructive) { send(.forget(item.id)) }
    }

    @ViewBuilder func choices(_ item: StudioResource) -> some View {
        Button("Local management only") { send(.admit(item.id, provider: false)) }
        Button("Allow Anthropic and enrolled agents") { send(.admit(item.id, provider: true)) }
        Button("Cancel", role: .cancel) {}
    }

    func warning(_ item: StudioResource) -> Text {
        Text("This applies only to \(item.path). Local access permits identity and metadata checks. Provider access also permits project context for manager assignments and workers. Existing approval rules still apply.")
    }
}

/// Dismissing a review clears the exact target. Opening one requires an explicit selection.
@MainActor
func reviewPresented<Value>(_ selection: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } })
}
