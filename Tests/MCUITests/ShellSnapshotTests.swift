import AppKit
import MCProtocol
import SnapshotTesting
import SwiftUI
import Testing
@testable import MCUI

/// CMD1: the `!` cards in dark and light (starting, running with Stop, done, failed with the
/// terminal hint and cut output, folded), and the composer in "Run on the Studio" mode.
@MainActor
@Suite(.snapshots(record: .missing))
struct ShellSnapshotTests {
    static let size = CGSize(width: 760, height: 620)

    static func run(_ command: String, _ output: String, _ state: ShellRunUpdate.State?, status: Int32? = nil, truncated: Bool = false,
                    expanded: Bool = true) -> ShellRunView {
        var run = ShellRunView(id: UUID(), sessionId: "s", command: command)
        if let state {
            run = run.applying(ShellRunUpdate(
                runId: run.id, sessionId: "s", command: command, directory: "/Users/me/code/atelier", output: output, state: state,
                exitStatus: status, truncated: truncated))
        }
        run.isExpanded = expanded
        return run
    }

    @Test func cards() {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        let runs = [
            Self.run("gcloud auth list", "", nil),
            Self.run("npm test", "> atelier@1.0.0 test\n> vitest run\n\n ✓ grid.test.ts (4)\n", .running),
            Self.run("git status --short", " M Sources/Grid.swift\n?? notes.md\n", .exited, status: 0),
            Self.run("npm login", "npm ERR! could not read password: not a tty\n", .exited, status: 1, truncated: true),
            Self.run("ls -la", "total 0\n", .exited, status: 0, expanded: false),
        ]
        let view = ShellRunCards(runs: runs, actions: ShellRunActions(model: model, sessionId: "s"))
            .padding(16).frame(width: Self.size.width).background(Palette.canvas)
        assertAppearances(of: view, size: Self.size, named: "shell-cards")
    }

    @Test func composerInShellMode() {
        let view = Composer(
            text: .constant("!gcloud auth login"), isFocused: .constant(true), agent: .claude, permissionMode: .rules,
            runsShell: true, onSend: {})
            .padding(16).frame(width: 760).background(Palette.canvas)
        assertAppearances(of: view, size: CGSize(width: 760, height: 200), named: "composer-shell-mode")
    }
}
