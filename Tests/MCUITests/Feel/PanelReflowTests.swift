import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// RSZ1: while a side panel moves, the conversation is laid out on no frame. The main
/// sidebar's slot, the sessions list and the inspector's column each move the session's edge
/// a little on every frame; the conversation's scroll view keeps the frame it had, pinned to
/// the edge that does not move, so no row is built or measured and no text reflows until the
/// move settles. Then it takes the session's width once, keeping the reading place.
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

    /// One drawn frame: the conversation's scroll view in the window, its content, the
    /// composer's edges, and what was built and measured since the last frame.
    struct Frame {
        let scroll: CGRect
        let contentHeight: CGFloat
        let offset: CGFloat
        let composer: CGRect
        var rowsBuilt = 0
        var sizings = 0
    }

    static func frame(_ window: NSWindow) -> Frame? {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let scroll = P.conversation(in: window), let composer = P.composer(in: window) else { return nil }
        return Frame(
            scroll: scroll.convert(scroll.bounds, to: nil), contentHeight: scroll.documentView?.frame.height ?? 0,
            offset: scroll.contentView.bounds.origin.y, composer: composer.convert(composer.bounds, to: nil))
    }

    /// Every distinct frame from `action` until the window holds still, with what was built
    /// and measured for each.
    static func frames(_ window: NSWindow, probe: RenderProbe, _ action: () -> Void) async -> [Frame] {
        probe.reset()
        action()
        var frames: [Frame] = []
        var still = 0
        var last: [CGFloat] = []
        _ = await eventually {
            guard var next = frame(window) else { return false }
            let key = [next.scroll.minX, next.scroll.width, next.contentHeight, next.offset, next.composer.minX, next.composer.maxX]
            guard key != last else {
                still += 1
                return still >= 40
            }
            next.rowsBuilt = probe.count(.timelineRow)
            next.sizings = probe.sizings.count
            frames.append(next)
            probe.reset()
            last = key
            still = 0
            return false
        }
        return frames
    }

    /// The composer's moving edge passed frames in between; on every frame before the move
    /// settled, the conversation kept the frame width, the content and the place it had at
    /// `start`, its `pinned` edge (the trailing one, or the leading one) where it was, with
    /// nothing built or measured. The settled frame has the session's new width: the text
    /// reflowed once, there.
    static func expectNoReflow(_ frames: [Frame], from start: Frame, pinsTrailing: Bool) {
        let edge = pinsTrailing ? \CGRect.minX : \CGRect.maxX
        let end = (frames.last?.composer ?? start.composer)[keyPath: edge]
        let edges = frames.map { $0.composer[keyPath: edge] }
        let between = edges.filter { abs($0 - start.composer[keyPath: edge]) > 0.5 && abs($0 - end) > 0.5 }
        #expect(between.count >= 2, "frames in between: \(edges)")
        let moving = frames.filter { abs($0.scroll.width - start.scroll.width) < 0.5 }
        let settled = frames.filter { abs($0.scroll.width - start.scroll.width) >= 0.5 }
        #expect(moving.count >= 2 && settled.count == 1, "widths: \(frames.map(\.scroll.width))")
        let pin = pinsTrailing ? \CGRect.maxX : \CGRect.minX
        #expect(moving.allSatisfy { abs($0.scroll[keyPath: pin] - start.scroll[keyPath: pin]) < 0.5 }, "the text moved")
        #expect(settled.allSatisfy { abs($0.scroll.width - start.scroll.width) > 100 })
        // Frame-exact: skipped on the slow CI runner only (SlowRunner).
        guard !SlowRunner.isSet else { return }
        #expect(moving.allSatisfy { $0.contentHeight == start.contentHeight && $0.offset == start.offset })
        #expect(
            moving.allSatisfy { $0.rowsBuilt == 0 && $0.sizings == 0 },
            "rows built \(moving.map(\.rowsBuilt)), sizings \(moving.map(\.sizings))")
        #expect(settled.allSatisfy { $0.contentHeight != start.contentHeight }, "reflowed once, at the end")
    }

    /// The window once it holds still.
    static func still(_ window: NSWindow) async throws -> Frame {
        _ = await P.frames(window)
        return try #require(frame(window))
    }

    /// Back at the start's width, how far the reading row is from where it was (its distance
    /// from the content's bottom). In the 1,500 pt window a round trip comes back 16 pt off
    /// (one row gap), the same with the list's own hold before RSZ1: a lazily estimated row.
    static func drift(_ scroll: NSScrollView, from start: P.Sample) -> CGFloat {
        let height = scroll.documentView?.frame.height ?? 0
        return (height - scroll.contentView.bounds.origin.y) - (start.contentHeight - start.offset)
    }

    // MARK: Each panel

    @Test(.timeLimit(.minutes(15))) func theSessionsListNeverReflowsTheConversationWhileItMoves() async throws {
        let probe = RenderProbe()
        let model = P.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), size: Self.wide, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let start = try await Self.still(window)
        let place = try #require(P.sample(window))

        Self.expectNoReflow(await Self.frames(window, probe: probe, model.toggleSessionList), from: start, pinsTrailing: true)
        let hidden = try await Self.still(window)
        Self.expectNoReflow(await Self.frames(window, probe: probe, model.toggleSessionList), from: hidden, pinsTrailing: true)

        #expect(P.conversation(in: window) === scroll)
        #expect(model.activeTurnCursor == "r-39")
        #expect(model.timelines[P.session.id]?.follower.isFollowing == false)
        #expect(SlowRunner.isSet || abs(Self.drift(scroll, from: place)) <= ConversationList.rowSpacing)
    }

    @Test(.timeLimit(.minutes(15))) func theInspectorNeverReflowsTheConversationWhileItMoves() async throws {
        let probe = RenderProbe()
        let model = P.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), size: Self.wide, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        #expect(model.sessionInspector.placement == .column)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let composer = try #require(P.composer(in: window))
        let start = try await Self.still(window)
        let place = try #require(P.sample(window))

        Self.expectNoReflow(await Self.frames(window, probe: probe) { model.toggleInspector() }, from: start, pinsTrailing: false)
        let closed = try await Self.still(window)
        Self.expectNoReflow(await Self.frames(window, probe: probe) { model.toggleInspector() }, from: closed, pinsTrailing: false)

        #expect(P.conversation(in: window) === scroll && P.composer(in: window) === composer)
        #expect(model.activeTurnCursor == "r-39")
        #expect(SlowRunner.isSet || abs(Self.drift(scroll, from: place)) <= ConversationList.rowSpacing)
    }

    @Test(.timeLimit(.minutes(15))) func theSidebarSlotNeverReflowsTheConversationWhileItMoves() async throws {
        let probe = RenderProbe()
        let model = P.model()
        let layout = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: layout), size: P.size, probe: probe)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let start = try await Self.still(window)
        let place = try #require(P.sample(window))

        Self.expectNoReflow(await Self.frames(window, probe: probe) { layout.setPinned(false) }, from: start, pinsTrailing: true)
        let unpinned = try await Self.still(window)
        Self.expectNoReflow(await Self.frames(window, probe: probe) { layout.setPinned(true) }, from: unpinned, pinsTrailing: true)

        #expect(P.conversation(in: window) === scroll)
        #expect(SlowRunner.isSet || P.heldPlace(scroll, as: place))
    }

    // MARK: The window's edge dragged

    /// PERF2: while the window's edge is dragged (its live resize), the conversation keeps
    /// its frame on the session's leading edge, with its content and place; the composer
    /// follows the window on every step. When the drag ends it takes the session's width
    /// once.
    @Test(.timeLimit(.minutes(15))) func aLiveResizeNeverReflowsTheConversationUntilTheDragEnds() async throws {
        let model = P.model()
        let window = P.window(RootView(model: model, terminalHost: nil, sidebar: SidebarLayout(isPinned: true)), resizable: true)
        defer { window.close() }
        _ = try await P.ready(window)
        try await P.readHistory(model, in: window)
        let scroll = try #require(P.conversation(in: window))
        let start = try await Self.still(window)

        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
        for step in 1...3 {
            window.setContentSize(CGSize(width: P.size.width - CGFloat(step) * 60, height: P.size.height))
            _ = await P.frames(window)
            let frame = try #require(Self.frame(window))
            #expect(abs(frame.composer.maxX - (start.composer.maxX - CGFloat(step) * 60)) < 1, "the composer follows")
            #expect(abs(frame.scroll.width - start.scroll.width) < 0.5 && abs(frame.scroll.minX - start.scroll.minX) < 0.5)
            #expect(SlowRunner.isSet || (frame.contentHeight == start.contentHeight && frame.offset == start.offset))
        }
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        #expect(await eventually {
            guard let frame = Self.frame(window) else { return false }
            return abs(frame.scroll.width - (start.scroll.width - 180)) < 1 && frame.contentHeight > start.contentHeight
        })
        #expect(P.conversation(in: window) === scroll)
        #expect(model.activeTurnCursor == "r-39")
    }

    // MARK: Streaming, following, the keyboard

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

/// The hold's own bookkeeping (`GlideHold`) and its layout (`GlideFrame`).
@MainActor
@Suite(.testWindows)
struct GlideHoldTests {
    /// Nothing is held before the conversation was laid out or at rest; while a panel moves,
    /// the width the move began with, whatever the session's width does meanwhile.
    @Test func theHoldKeepsTheWidthTheMoveBeganWith() {
        let hold = GlideHold()
        #expect(hold.frozenWidth(isMoving: true) == nil)
        #expect(hold.frozenWidth(isMoving: false) == nil)
        hold.resized(800)
        #expect(hold.frozenWidth(isMoving: false) == nil)
        #expect(hold.frozenWidth(isMoving: true) == 800)
        hold.resized(950)
        #expect(hold.frozenWidth(isMoving: true) == 800)
        #expect(hold.frozenWidth(isMoving: false) == nil)
        #expect(hold.frozenWidth(isMoving: true) == 950)
    }

    /// The list keeps the session's trailing edge while the sidebar's slot or the sessions
    /// list moves, and its leading edge while the inspector moves or the window is dragged.
    @Test func theListIsPinnedToTheEdgeThatDoesNotMove() {
        #expect(ConversationGlide.pinsTrailing(panelMoves: true, trailingMoves: false))
        #expect(!ConversationGlide.pinsTrailing(panelMoves: true, trailingMoves: true))
        #expect(!ConversationGlide.pinsTrailing(panelMoves: false, trailingMoves: false))
    }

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

    /// The clip is the bounds while a panel moves, and cuts nothing at rest.
    @Test func theClipCutsOnlyWhileAPanelMoves() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 300)
        #expect(GlideClip(isClipping: true).path(in: rect).boundingRect == rect)
        #expect(GlideClip(isClipping: false).path(in: rect).boundingRect.contains(rect.insetBy(dx: -1_000, dy: -1_000)))
    }

    /// Where `GlideFrame` places its content in a 600 by 300 frame.
    static func placed(_ width: CGFloat?, pinsTrailing: Bool) -> CGRect {
        var frame = CGRect.zero
        let view = GlideFrame(width: width, pinsTrailing: pinsTrailing) {
            Color.clear.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("glide")) }) { frame = $0 }
        }
        .frame(width: 600, height: 300)
        .coordinateSpace(.named("glide"))
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        host.layoutSubtreeIfNeeded()
        return frame
    }

    /// The frame lays its content out at the held width, pinned to the edge asked for; with
    /// none held, at the size offered. With nothing inside it is empty.
    @Test func theFrameLaysItsContentOutAtTheHeldWidthOnTheGivenEdge() {
        #expect(Self.placed(nil, pinsTrailing: true) == CGRect(x: 0, y: 0, width: 600, height: 300))
        #expect(Self.placed(800, pinsTrailing: true) == CGRect(x: -200, y: 0, width: 800, height: 300))
        #expect(Self.placed(400, pinsTrailing: false) == CGRect(x: 0, y: 0, width: 400, height: 300))
        let empty = NSHostingController(rootView: GlideFrame(width: 100, pinsTrailing: true) {})
            .sizeThatFits(in: CGSize(width: 50, height: 50))
        #expect(empty == .zero)
    }
}
