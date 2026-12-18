import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// Sample the actual viewport and a mounted message during motion. The document's
/// estimated height alone can change even when no visible text has wrapped.
@MainActor
@Suite(.testWindows, .serialized)
struct PanelReflowTests {
    typealias P = PanelMotionTests
    /// Wide enough for the inspector's column.
    static let wide = CGSize(width: 1_500, height: 640)

    static func window(_ view: some View, size: CGSize, probe: RenderProbe) -> NSWindow {
        let window = TestWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: view
                .environment(\.terminalLauncher, .inert)
                .environment(\.terminalSurface, .preview)
                .environment(\.renderProbe, probe)
                .frame(width: size.width, height: size.height))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    struct Frame: Equatable {
        let viewport: ObjectIdentifier
        let scroll: CGRect
        let overflow: CGFloat
        let composer: CGRect
        let readingRow: CGRect?
    }

    static func frame(_ window: NSWindow) -> Frame? {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let scroll = P.conversation(in: window), let composer = P.composer(in: window),
              let document = scroll.documentView else { return nil }
        let row = P.all(BenchmarkMarker.View.self, in: document).first {
            guard case .row("r-39", _) = $0.content else { return false }
            return !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }
        return Frame(
            viewport: ObjectIdentifier(scroll), scroll: scroll.convert(scroll.bounds, to: nil),
            overflow: document.frame.width - scroll.contentView.bounds.width,
            composer: composer.convert(composer.bounds, to: nil),
            readingRow: row.map { $0.convert($0.bounds, to: nil) })
    }

    static func frames(_ window: NSWindow, probe: RenderProbe, _ action: () -> Void) async -> [Frame] {
        probe.reset()
        action()
        var frames: [Frame] = []
        var still = 0
        #expect(await eventually {
            guard let next = frame(window) else { return false }
            if next == frames.last {
                still += 1
            } else {
                frames.append(next)
                still = 0
            }
            return still >= 40
        })
        #expect(probe.count(.timelineRow) < 80, "reflow should not build the whole history")
        return frames
    }

    /// The editor has padding on both sides. Each viewport edge travels as far
    /// as the matching editor edge. The two origins can each round by a point.
    /// The difference in widths must stay within one point.
    static func expectAligned(_ frames: [Frame], from start: Frame) {
        #expect(frames.allSatisfy { $0.viewport == start.viewport })
        #expect(frames.allSatisfy { $0.overflow <= 0.5 }, "rows cut: \(frames.map(\.overflow))")
        let totalInset = start.scroll.width - start.composer.width
        #expect(frames.allSatisfy { abs($0.scroll.width - $0.composer.width - totalInset) <= 1 })
        for edge in [\CGRect.minX, \CGRect.maxX] {
            let inset = start.scroll[keyPath: edge] - start.composer[keyPath: edge]
            let errors = frames.map { $0.scroll[keyPath: edge] - $0.composer[keyPath: edge] - inset }
            #expect(errors.allSatisfy { abs($0) <= 2 }, "edge drift: \(errors)")
        }
        #expect(frames.allSatisfy { frame in
            guard let row = frame.readingRow else { return false }
            return row.intersects(frame.scroll) && row.minX >= frame.scroll.minX && row.maxX <= frame.scroll.maxX
        }, "the selected turn left the viewport")
    }

    static func expectReflow(_ frames: [Frame], from start: Frame) throws {
        expectAligned(frames, from: start)
        let end = try #require(frames.last)
        let initialHeight = try #require(start.readingRow?.height)
        let finalHeight = try #require(end.readingRow?.height)
        let travel = end.scroll.width - start.scroll.width
        #expect(abs(travel) > 100)
        #expect((finalHeight - initialHeight) * travel < 0)
        let moving = frames.filter {
            abs($0.scroll.width - start.scroll.width) > 1 && abs($0.scroll.width - end.scroll.width) > 1
        }
        #expect(Set(moving.map { $0.scroll.width.rounded() }).count >= 2, "widths: \(frames.map(\.scroll.width))")
        let heights = moving.compactMap(\.readingRow?.height)
        #expect(heights.contains { ($0 - initialHeight) * travel < 0 }, "row heights: \(initialHeight) \(heights) \(finalHeight)")
    }

    /// Back at the start's width, how far the reading row is from where it was (its distance
    /// from the content's bottom). The lazy stack may estimate a gap above the viewport.
    static func drift(_ scroll: NSScrollView, from start: P.Sample) -> CGFloat {
        let height = scroll.documentView?.frame.height ?? 0
        return (height - scroll.contentView.bounds.origin.y) - (start.contentHeight - start.offset)
    }

    // MARK: Each panel

    @Test(.timeLimit(.minutes(15))) func theConversationWrapsAsTheSessionsListMoves() async throws {
        let probe = RenderProbe()
        probe.conversation = BenchmarkConversation()
        let model = P.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), size: Self.wide, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let start = try #require(Self.frame(window))
        let place = try #require(P.sample(window))

        try Self.expectReflow(await Self.frames(window, probe: probe, model.toggleSessionList), from: start)
        let hidden = try #require(Self.frame(window))
        try Self.expectReflow(await Self.frames(window, probe: probe, model.toggleSessionList), from: hidden)

        #expect(P.conversation(in: window) === scroll)
        #expect(model.activeTurnCursor == "r-39")
        #expect(model.timelines[P.session.id]?.follower.isFollowing == false)
        #expect(SlowRunner.isSet || abs(Self.drift(scroll, from: place)) <= ConversationList.rowSpacing)
    }

    @Test(.timeLimit(.minutes(15))) func theConversationWrapsAsTheInspectorMoves() async throws {
        let probe = RenderProbe()
        probe.conversation = BenchmarkConversation()
        let model = P.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), size: Self.wide, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        #expect(model.sessionInspector.placement == .column)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let composer = try #require(P.composer(in: window))
        let start = try #require(Self.frame(window))
        let place = try #require(P.sample(window))

        try Self.expectReflow(await Self.frames(window, probe: probe) { model.toggleInspector() }, from: start)
        let closed = try #require(Self.frame(window))
        try Self.expectReflow(await Self.frames(window, probe: probe) { model.toggleInspector() }, from: closed)

        #expect(P.conversation(in: window) === scroll && P.composer(in: window) === composer)
        #expect(model.activeTurnCursor == "r-39")
        #expect(SlowRunner.isSet || abs(Self.drift(scroll, from: place)) <= ConversationList.rowSpacing)
    }

    @Test(.timeLimit(.minutes(15))) func theConversationWrapsAsTheSidebarMoves() async throws {
        let probe = RenderProbe()
        probe.conversation = BenchmarkConversation()
        let model = P.model()
        let layout = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: layout), size: P.size, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let start = try #require(Self.frame(window))
        let place = try #require(P.sample(window))

        try Self.expectReflow(await Self.frames(window, probe: probe) { layout.setPinned(false) }, from: start)
        let unpinned = try #require(Self.frame(window))
        try Self.expectReflow(await Self.frames(window, probe: probe) { layout.setPinned(true) }, from: unpinned)

        #expect(P.conversation(in: window) === scroll)
        #expect(SlowRunner.isSet || P.heldPlace(scroll, as: place))
    }

    // MARK: The window's edge dragged

    @Test(.timeLimit(.minutes(15))) func aDragWrapsBothWaysBeforeRelease() async throws {
        let model = P.model()
        let probe = RenderProbe()
        probe.conversation = BenchmarkConversation()
        let window = P.window(
            RootView(model: model, terminalHost: nil, sidebar: SidebarLayout(isPinned: true))
                .environment(\.renderProbe, probe), resizable: true)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let start = try #require(Self.frame(window))
        let height = try #require(start.readingRow?.height)
        let scroll = try #require(P.conversation(in: window))
        let composer = try #require(P.composer(in: window))
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        window.contentView?.layoutSubtreeIfNeeded()
        var heights: [CGFloat] = []
        for delta: CGFloat in [-60, -120, -180, -60, 60, 120, 0] {
            window.setContentSize(CGSize(width: P.size.width + delta, height: P.size.height))
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            let frame = try #require(Self.frame(window))
            Self.expectAligned([frame], from: start)
            #expect(abs(frame.composer.maxX - start.composer.maxX - delta) <= 1)
            heights.append(try #require(frame.readingRow?.height))
            #expect(P.composer(in: window) === composer)
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(heights[2] > height && heights[5] < height, "heights: \(height) \(heights)")
        #expect(heights[0] == heights[3] && heights.last == height)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        _ = await P.frames(window)
        let end = try #require(Self.frame(window))
        let startTop = try #require(start.readingRow?.maxY)
        let endTop = try #require(end.readingRow?.maxY)
        #expect(abs(startTop - endTop) <= 1)
        Self.expectAligned([end], from: start)
        #expect(P.conversation(in: window) === scroll)
        #expect(model.activeTurnCursor == "r-39")
        #expect(model.timelines[P.session.id]?.follower.isFollowing == false)
    }

    @Test(.timeLimit(.minutes(15))) func reversingNestedPanelsKeepsTheSameTurnInView() async throws {
        let model = P.model()
        let probe = RenderProbe()
        probe.conversation = BenchmarkConversation()
        let sidebar = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: sidebar), size: P.size, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let start = try #require(Self.frame(window))
        sidebar.setPinned(false)
        model.toggleSessionList()
        let fullTravel = Metrics.sidebarWidth - Metrics.sidebarRailWidth + SessionsBoard.listColumnWidth
        try #require(await eventually {
            guard let frame = Self.frame(window) else { return false }
            let travel = frame.composer.width - start.composer.width
            return travel > 100 && travel < fullTravel - 1
        })
        let reversing = try #require(Self.frame(window))
        Self.expectAligned([reversing], from: start)
        let returning = await Self.frames(window, probe: probe) {
            sidebar.setPinned(true)
            model.toggleSessionList()
        }
        try Self.expectReflow(returning, from: reversing)
        let end = try #require(returning.last)
        #expect(abs(end.scroll.width - start.scroll.width) <= 1)
        #expect(end.readingRow?.height == start.readingRow?.height)
        #expect(model.activeTurnCursor == "r-39")
        #expect(model.timelines[P.session.id]?.follower.isFollowing == false)
    }

    // MARK: Streaming, following, the keyboard

    @Test(.timeLimit(.minutes(15))) func aFollowingDragKeepsTheNewestRowAndTheDraftSelection() async throws {
        let model = P.model()
        model.composerDraft = "Keep this draft"
        let probe = RenderProbe()
        let sampler = BenchmarkConversation()
        probe.conversation = sampler
        let window = P.window(
            RootView(model: model, terminalHost: nil, sidebar: SidebarLayout(isPinned: true))
                .environment(\.renderProbe, probe), resizable: true)
        defer { window.close() }
        _ = try await P.ready(window)
        let editor = try #require(P.composer(in: window))
        try #require(await eventually { window.firstResponder === editor })
        let selection = NSRange(location: 5, length: 4)
        editor.setSelectedRange(selection)
        let scroll = try #require(P.conversation(in: window))
        let width = scroll.frame.width
        let moves = sampler.snapshot().moves
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        for delta: CGFloat in [-60, -120, -180, -60, 60, 120, 0, -180, 60, 120] {
            window.setContentSize(CGSize(width: P.size.width + delta, height: P.size.height))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(abs(scroll.frame.width - width - delta) <= 1)
            #expect(sampler.snapshot().visible.last == "r-79")
            #expect(model.timelines[P.session.id]?.follower.isFollowing == true)
            #expect(window.firstResponder === editor && editor.selectedRange() == selection)
        }
        #expect(sampler.snapshot().moves == moves)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(abs((scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY) <= 1)
        _ = await P.frames(window)
        #expect(P.conversation(in: window) === scroll)
        #expect(sampler.snapshot().visible.last == "r-79")
        let bottom = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        #expect(abs(scroll.contentView.bounds.origin.y - bottom) <= TailFollower.followDistance)
    }

    @Test func aReplyArrivingEarlyInADragStaysVisibleAtRelease() async throws {
        let model = P.model()
        let probe = RenderProbe()
        let sampler = BenchmarkConversation()
        probe.conversation = sampler
        let window = P.window(
            RootView(model: model, terminalHost: nil, sidebar: SidebarLayout(isPinned: true))
                .environment(\.renderProbe, probe), resizable: true)
        defer { window.close() }
        _ = try await P.ready(window)
        let scroll = try #require(P.conversation(in: window))
        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        for delta: CGFloat in [-20, -80, 60, 120, -120, -180] {
            window.setContentSize(CGSize(width: P.size.width + delta, height: P.size.height))
            window.contentView?.layoutSubtreeIfNeeded()
            if delta == -20 {
                let reply = TimelineFixtures.assistant("r-80", 80, P.paragraph + " End.")
                model.apply(.timeline(sessionId: P.session.id, items: [reply], reset: false))
                _ = await P.frames(window)
            }
            #expect(sampler.snapshot().visible.last == "r-80")
        }
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        _ = await P.frames(window)
        #expect(sampler.snapshot().visible.last == "r-80")
        let row = try #require(P.all(BenchmarkMarker.View.self, in: scroll.documentView).first {
            if case .row("r-80", _) = $0.content { return true }
            return false
        })
        let inset = row.convert(row.bounds, to: nil).minY - scroll.convert(scroll.bounds, to: nil).minY
        #expect(abs(inset - Metrics.sm) <= 1)
    }

    /// A reply streamed in while the inspector moves is not lost: it shows once the move has
    /// settled, at the bottom of a conversation that still follows. The composer keeps the
    /// keyboard throughout.
    @Test(.timeLimit(.minutes(15))) func textStreamedDuringAMoveShowsAtTheEndAndTheComposerKeepsTheKeyboard() async throws {
        let model = P.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), size: Self.wide, probe: RenderProbe())
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        _ = try await P.ready(window)
        #expect(model.sessionInspector.placement == .column)
        let composer = try #require(P.composer(in: window))
        #expect(await eventually { window.firstResponder === composer })
        let scroll = try #require(P.conversation(in: window))

        #expect(model.toggleInspector())
        let reply = TimelineFixtures.assistant("r-80", 80, "A late reply. " + P.paragraph + P.paragraph)
        model.apply(.timeline(sessionId: P.session.id, items: [reply], reset: false))
        _ = await P.frames(window)

        #expect(model.timelines[P.session.id]?.visibleRows.last?.id == "r-80")
        #expect(model.timelines[P.session.id]?.follower.isFollowing == true)
        #expect(window.firstResponder === composer)
        #expect(await eventually {
            window.contentView?.layoutSubtreeIfNeeded()
            let bottom = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
            return abs(scroll.contentView.bounds.origin.y - bottom) <= TailFollower.followDistance
        })
    }

    /// Under Reduce Motion the inspector switches in one update: the conversation takes its
    /// new width at once.
    @Test(.timeLimit(.minutes(15))) func underReduceMotionTheConversationTakesItsWidthAtOnce() async throws {
        let model = P.model()
        let window = InspectorMotionTests.window(model, reduceMotion: true)
        defer { window.close() }
        _ = try await P.ready(window)
        let scroll = try #require(P.conversation(in: window))
        let width = scroll.frame.width
        #expect(model.toggleInspector())
        let frames = await P.frames(window)
        #expect(frames.count == 1)
        #expect(abs(scroll.frame.width - width - SessionInspectorLayout.columnTravel) < 2)
    }
}

@MainActor
@Suite(.testWindows)
struct LiveResizeReaderTests {
    /// The window's live resizes, from its own notifications only: once each, and an end
    /// when the view leaves the window during one.
    @Test func theReaderReportsItsOwnWindowsLiveResizes() {
        var reports: [Bool] = []
        let window = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let other = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let view = LiveResizeView { reports.append($0) }
        #expect(view.hitTest(.zero) == nil)
        window.contentView?.addSubview(view)
        let center = NotificationCenter.default
        center.post(name: NSWindow.willStartLiveResizeNotification, object: other)
        center.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        center.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        center.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        center.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        view.removeFromSuperview()
        center.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        #expect(reports == [true, false, true, false])
        #expect(!view.isResizing)
    }
}
