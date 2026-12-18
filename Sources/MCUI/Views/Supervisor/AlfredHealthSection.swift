import MCProtocol
import SwiftUI

struct AlfredHealthSection: View {
    let state: ManagerState

    var body: some View {
        Section("Development health") {
            if state.mode != .active {
                Text("Checks are \(state.mode.rawValue).")
            } else if let report = state.health {
                Text(verbatim: report.overview).fixedSize(horizontal: false, vertical: true)
                LabeledContent("Last check") {
                    Text(report.sampledAt, style: .relative)
                }
                ForEach(report.projects) { project in
                    if let item = state.inventory?.resources.first(where: { $0.id == project.id && $0.status == .managed }),
                       !project.issues.isEmpty || !project.checked {
                        VStack(alignment: .leading) {
                            Text(verbatim: "\(item.path) · \(item.id.uuidString.prefix(8))")
                            Text(verbatim: project.issues.isEmpty ? "Check incomplete" : project.issues.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !report.decisions.isEmpty {
                    DisclosureGroup("Updates for your review") {
                        ForEach(Array(report.decisions.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                        }
                        Text("Open Suggestions to inspect the available updates.").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Eligible routine updates", value: String(report.routine))
            } else {
                Text("Waiting for Alfred’s first health check.")
            }
            if state.mode == .active {
                Text(state.automaticMaintenance
                     ? "Automatic maintenance is on. See Activity for results."
                     : "For quiet routine updates, choose Autonomous under Authority → Updates.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
