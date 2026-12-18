import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
struct DeploymentViewTests {
    @Test func openingOrReconnectingCannotSendADeployment() throws {
        let target = DeploymentTarget(repository: "sample/site", environment: .production, tag: "release-3",
                                      deploy: "ship.yml", recover: "restore.yml", healthHost: "app.example.org")
        let sha = String(repeating: "a", count: 40)
        let candidate = String(repeating: "b", count: 40)
        var state = ManagerState()
        var snapshots = [state]
        state.mode = .active
        var item = DeploymentState(target: target)
        item.pin = .init(repository: 1, environment: 2, release: 3, deploy: 4, recover: 5, commit: sha,
                         deployBlob: sha, recoverBlob: sha, environmentDigest: "fixture")
        item.live = try JSONDecoder().decode(DeploymentState.Live.self, from: Data("""
            {"repository":"sample/site","environment":"production","revision":"\(sha)","healthy":true}
            """.utf8))
        state.deployment = item
        snapshots.append(state)
        item.enrolled = true
        state.deployment = item
        snapshots.append(state)
        item.operation = .init(recovering: false, revision: candidate, started: Fixtures.now)
        item.problem = .uncertain
        item.recovery = sha
        state.deployment = item
        snapshots.append(state)
        for snapshot in snapshots {
            for scheme in [ColorScheme.light, .dark] {
                let view = DeploymentView(state: snapshot) { _, _ in Issue.record("A view update tried to dispatch a command") }
                    .environment(\.colorScheme, scheme)
                let controller = NSHostingController(rootView: view)
                #expect(renderPNG(controller, size: CGSize(width: 610, height: 390)) != nil)
            }
        }
    }
}
