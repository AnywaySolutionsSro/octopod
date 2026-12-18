import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
struct DevelopmentServiceViewTests {
    @Test func serviceSetupAndResultsRenderWithoutDispatching() {
        let size = CGSize(width: 580, height: 480)
        func render(_ state: ManagerState) -> Bool {
            let view = DevelopmentServicesView(state: state) { _, _ in Issue.record("An action needs owner input") }
            return renderPNG(NSHostingController(rootView: view.frame(width: size.width, height: size.height)), size: size) != nil
        }
        var state = ManagerState()
        #expect(render(state))
        state.mode = .active
        #expect(render(state))
        var checkout = StudioResource(path: "/sample", identity: "fixture", evidence: ["compose.yaml"],
                                      repository: true, lastSeen: Fixtures.now)
        checkout.status = .managed
        state.inventory = StudioInventory()
        state.inventory?.resources = [checkout]
        var row = DevelopmentService(project: checkout.id, name: "sample", service: "db")
        row.checked = Fixtures.now
        row.target = .init(container: "fixture", file: "compose.yaml", definition: "example",
                           configHash: "sample", ports: [5432], volumes: 1)
        row.health = .healthy
        row.status = .running
        state.services = [row]
        #expect(render(state))
        row.enrolled = true
        state.services = [row]
        #expect(render(state))
        row.problem = .clients
        state.services = [row]
        #expect(render(state))
    }
}
