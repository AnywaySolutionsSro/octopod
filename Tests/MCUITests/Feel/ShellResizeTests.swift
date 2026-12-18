import AppKit
import SwiftUI
import Testing
@testable import MCUI

/// The session header and inspector adapt to the width of the window. Their state
/// changes must leave the board's list and search field alone.
@MainActor
@Suite(.testWindows, .serialized)
struct ShellResizeTests {
    typealias P = PanelMotionTests

    @Test(.timeLimit(.minutes(15))) func resizingAndTogglingTheInspectorLeaveTheBoardAlone() async throws {
        let model = P.model()
        model.composerDraft = "Keep this draft"
        let probe = RenderProbe()
        let sidebar = SidebarLayout(isPinned: true)
        let window = P.window(
            RootView(model: model, terminalHost: nil, sidebar: sidebar)
                .environment(\.renderProbe, probe),
            resizable: true)
        defer { window.close() }
        _ = try await P.ready(window)
        let editor = try #require(P.composer(in: window))
        let list = try #require(P.list(in: window))
        let reader = try #require(P.all(LiveResizeView.self, in: window.contentView).first)
        let frame = reader.frame
        try #require(await eventually { window.firstResponder === editor })
        try #require(probe.count(.sessionsBoard) > 0)
        probe.reset()

        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        _ = await P.frames(window)
        let sidebarDraws = probe.count(.sidebar)
        window.setContentSize(PanelReflowTests.wide)
        _ = await P.frames(window)
        #expect(reader.isResizing)
        #expect(reader.frame == frame)
        #expect(model.sessionInspector.placement == .column)
        window.setContentSize(P.size)
        _ = await P.frames(window)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        _ = await P.frames(window)
        #expect(!reader.isResizing)
        #expect(model.sessionInspector.placement == .hidden)
        #expect(model.toggleInspector())
        _ = await P.frames(window)
        #expect(model.sessionInspector.placement == .overlay)

        #expect(probe.count(.sessionHeader) > 0)
        #expect(probe.count(.sidebar) == sidebarDraws)
        sidebar.setPinned(false)
        _ = await P.frames(window)
        #expect(probe.count(.sidebar) > sidebarDraws)
        #expect(probe.count(.sessionsBoard) == 0)
        #expect(P.list(in: window) === list)
        #expect(P.composer(in: window) === editor && window.firstResponder === editor)
        #expect(editor.string == "Keep this draft")
    }

    private struct OpenerReader: View {
        @Environment(\.tableOpener) private var opener
        let read: (TableOpener?) -> Void

        var body: some View {
            let _ = read(opener)
            Color.clear
        }
    }

    /// A closed viewer must keep its opener stable, but still open at the current width.
    @Test(.timeLimit(.minutes(15))) func resizingKeepsTheTableOpenerStableUntilItIsUsed() async throws {
        var reads = 0
        var opener: TableOpener?
        let content = OpenerReader {
            reads += 1
            opener = $0
        }.modifier(TableViewerHost(pasteboard: PasteboardWriter { _ in }))
        let host = LayoutCountingHost(rootView: AnyView(content))
        let window = TestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        defer { window.close() }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        await IdleClientTests.settle(host)
        let action = try #require(opener)
        let before = reads
        for width in stride(from: 910.0, through: 1_000.0, by: 10) {
            window.setContentSize(CGSize(width: width, height: 700))
            host.layoutSubtreeIfNeeded()
            await IdleClientTests.settle(host, quiet: 5)
        }
        #expect(reads == before)
        action.open(TableSamples.table(TableSamples.narrow))
        #expect(await eventually { window.attachedSheet?.frame.width == 1_000 - 2 * TableViewerHost.inset })
        window.attachedSheet.map { window.endSheet($0) }
    }
}
