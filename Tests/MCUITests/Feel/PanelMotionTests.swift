import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// FEEL1: the side panels open and close smoothly beside the conversation. The
/// sessions list (the session header's button) and the sidebar's slot (Keep sidebar open)
/// move the open session's leading edge a little on every frame: no edge jumps, the
/// composer never moves vertically, the session view is never built again, and its
/// conversation wraps as it moves, keeping its scroll place and follow state.
@MainActor
@Suite(.testWindows, .serialized)
struct PanelMotionTests {
    typealias F = TimelineFixtures
    static let session = Fixtures.session("s-c333", project: "atelier", status: .working, age: 10, task: "Long read")
    static let other = Fixtures.session("s-d444", project: "atelier", status: .idle, age: 20, task: "Other errand")
    static let size = CGSize(width: 1_200, height: 640)
    /// Long enough to wrap differently at every width the session takes.
    static let paragraph = String(repeating: "The quick brown fox reads the long conversation again. ", count: 9)

    /// One open session with a conversation far longer than the window, and a second one
    /// in the list.
    static func model() -> AppModel {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: [session, other], pending: [])))
        model.openLiveView(sessionId: session.id)
        let items = (0..<80).map { F.assistant("r-\($0)", TimeInterval($0), "Row \($0). " + paragraph) }
        model.apply(.timeline(sessionId: session.id, items: items, reset: true))
        return model
    }

    // MARK: Window

    static func window(_ view: some View, reduceMotion: Bool = false, shown: Bool = false, resizable: Bool = false) -> NSWindow {
        let window = TestWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: !shown)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: view
                .environment(\.terminalLauncher, .inert)
                .environment(\.terminalSurface, .preview)
                .environment(\._accessibilityReduceMotion, reduceMotion)
                .frame(width: resizable ? nil : size.width, height: resizable ? nil : size.height))
        if shown {
            window.makeKeyAndOrderFront(nil)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    static func all<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The conversation's scroll view: the one with the tall content.
    static func conversation(in window: NSWindow) -> NSScrollView? {
        all(NSScrollView.self, in: window.contentView).first { ($0.documentView?.frame.height ?? 0) > 2_000 }
    }

    static func composer(in window: NSWindow) -> ComposerTextView? {
        all(ComposerTextView.self, in: window.contentView).first
    }

    /// The sessions list's scroll view, while it is in the window.
    static func list(in window: NSWindow) -> NSScrollView? {
        all(NSScrollView.self, in: window.contentView).first { abs($0.frame.width - Metrics.sessionListWidth) < 1 }
    }

    // MARK: Sampling

    /// One drawn frame: where the composer is, and the conversation's content and place.
    struct Sample: Equatable {
        let composer: CGRect
        let contentHeight: CGFloat
        let offset: CGFloat
        /// How far the rows reach past the scroll view's visible trailing edge.
        let overflow: CGFloat
    }

    static func sample(_ window: NSWindow) -> Sample? {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let composer = composer(in: window) else { return nil }
        let scroll = conversation(in: window)
        return Sample(
            composer: composer.convert(composer.bounds, to: nil),
            contentHeight: scroll?.documentView?.frame.height ?? 0,
            offset: scroll?.contentView.bounds.origin.y ?? 0,
            overflow: scroll.map { ($0.documentView?.frame.width ?? 0) - $0.contentView.bounds.width } ?? 0)
    }

    /// Every distinct frame from now until the window holds still (the same frame for a
    /// stretch of polls), driven by the condition, not by a fixed time.
    static func frames(_ window: NSWindow) async -> [Sample] {
        var frames: [Sample] = []
        var still = 0
        _ = await eventually {
            guard let next = sample(window) else { return false }
            if next == frames.last {
                still += 1
            } else {
                frames.append(next)
                still = 0
            }
            return still >= 40
        }
        return frames
    }

    /// The composer's leading edge moved from `start` to its end one way only, over at
    /// least `minimum` frames in between; its trailing edge and its top never moved; no row
    /// ever reached past the scroll view's visible trailing edge.
    static func expectSmooth(_ frames: [Sample], from start: Sample, minimum: Int = 2) {
        let xs = [start.composer.minX] + frames.map(\.composer.minX)
        let end = xs[xs.count - 1]
        let travel = end - xs[0]
        #expect(abs(travel) > 100, "the composer's edge travelled \(travel)")
        let steps = zip(xs, xs.dropFirst()).map { $1 - $0 }
        #expect(steps.allSatisfy { $0 * (travel < 0 ? -1 : 1) >= -1 }, "one way only: \(steps)")
        let between = Set(xs.filter { abs($0 - xs[0]) > 0.5 && abs($0 - end) > 0.5 })
        #expect(between.count >= minimum, "frames in between: \(xs)")
        #expect(frames.allSatisfy { abs($0.composer.maxX - start.composer.maxX) < 1 }, "the trailing edge stayed")
        #expect(frames.allSatisfy { abs($0.composer.minY - start.composer.minY) < 1 }, "the composer never moved up or down")
        #expect(frames.allSatisfy { $0.overflow <= 0.5 }, "rows cut: \(frames.map(\.overflow))")
    }

    /// Reading history the way the app names a row in the list's `ScrollPosition`: the turn
    /// cursor (`k`) moved far up, which also stops following. (A synthetic scroll of the clip
    /// view moves the offset without telling SwiftUI's position, see `StreamingViewTests`.)
    static func readHistory(_ model: AppModel, in window: NSWindow) async throws {
        model.moveTurnCursor(by: -1)
        model.moveTurnCursor(by: -40)
        #expect(model.activeTurnCursor == "r-39")
        let scroll = try #require(conversation(in: window))
        let bottom = { (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height }
        #expect(await eventually {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.origin.y < bottom() - 1_000
        })
        _ = await frames(window)
    }

    /// Back at the start's width, the reading row is where it was: the same distance from
    /// the content's bottom. (Every row below it was measured on the way up to it; a lazily
    /// estimated row above may come back a few points taller, and the offset moves with it.)
    static func heldPlace(_ scroll: NSScrollView, as start: Sample) -> Bool {
        let height = scroll.documentView?.frame.height ?? 0
        return abs((height - scroll.contentView.bounds.origin.y) - (start.contentHeight - start.offset)) <= 1
    }

    static func ready(_ window: NSWindow) async throws -> Sample {
        #expect(await eventually { sample(window) != nil && conversation(in: window) != nil })
        _ = await frames(window)
        return try #require(sample(window))
    }

    // MARK: The sessions list

    @Test(.timeLimit(.minutes(15))) func theListMovesTheSessionSmoothlyAndKeepsTheReadingPlace() async throws {
        let model = Self.model()
        let window = Self.window(SessionsBoard(model: model, host: nil))
        defer { window.close() }
        _ = try await Self.ready(window)
        try await Self.readHistory(model, in: window)
        let scroll = try #require(Self.conversation(in: window))
        let composer = try #require(Self.composer(in: window))
        let start = try #require(Self.sample(window))

        model.toggleSessionList()
        Self.expectSmooth(await Self.frames(window), from: start)
        // The conversation uses the wider width: fewer, longer lines.
        #expect(await eventually { (Self.sample(window)?.contentHeight ?? 0) < start.contentHeight })
        _ = await Self.frames(window)
        let hidden = try #require(Self.sample(window))
        model.toggleSessionList()
        Self.expectSmooth(await Self.frames(window), from: hidden)

        // Never built again: the same scroll view and composer, still reading the same row,
        // back at the same place once the width is back.
        #expect(Self.conversation(in: window) === scroll && Self.composer(in: window) === composer)
        #expect(model.timelines[Self.session.id]?.follower.isFollowing == false)
        #expect(model.activeTurnCursor == "r-39")
        #expect(SlowRunner.isSet || Self.heldPlace(scroll, as: start))
    }

    /// A conversation that follows its tail still follows, at the bottom, in the same scroll
    /// view (before FEEL1 the list's button built a new one).
    @Test(.timeLimit(.minutes(15))) func aFollowedConversationStaysFollowedAcrossTheList() async throws {
        let model = Self.model()
        let window = Self.window(SessionsBoard(model: model, host: nil))
        defer { window.close() }
        _ = try await Self.ready(window)
        let scroll = try #require(Self.conversation(in: window))
        model.toggleSessionList()
        _ = await Self.frames(window)
        model.toggleSessionList()
        _ = await Self.frames(window)
        #expect(Self.conversation(in: window) === scroll)
        #expect(model.timelines[Self.session.id]?.follower.isFollowing == true)
        let bottom = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        #expect(abs(scroll.contentView.bounds.origin.y - bottom) <= TailFollower.followDistance)
    }

    /// Where a click in the open list selects `other`: found by clicking down the list.
    static func otherRow(_ model: AppModel, in window: NSWindow) async throws -> CGPoint {
        let x = Metrics.contentInset + Metrics.sessionListWidth / 2
        for y in stride(from: size.height - 100, to: 300, by: -12) {
            let point = CGPoint(x: x, y: y)
            try Clicks.click(at: point, in: window)
            if model.selection.sessionId == other.id {
                model.select(session: session.id)
                _ = await frames(window)
                return point
            }
        }
        throw PanelMotionError.noRow
    }

    enum PanelMotionError: Error { case noRow }

    /// The list closing is out of reach from its first frame: a click where its row was
    /// lands on the session, and once closed the list is gone from the window.
    @Test(.timeLimit(.minutes(15))) func aClosingListCannotBeReached() async throws {
        let model = Self.model()
        let window = Self.window(SessionsBoard(model: model, host: nil), shown: true)
        defer { window.close() }
        _ = try await Self.ready(window)
        let row = try await Self.otherRow(model, in: window)
        #expect(Self.list(in: window) != nil)

        model.toggleSessionList()
        window.contentView?.layoutSubtreeIfNeeded()
        try Clicks.click(at: row, in: window)
        #expect(model.selection.sessionId == Self.session.id)
        _ = await Self.frames(window)
        #expect(Self.list(in: window) == nil)
        try Clicks.click(at: row, in: window)
        #expect(model.selection.sessionId == Self.session.id)
        // Shown again, the row takes its click.
        model.toggleSessionList()
        _ = await Self.frames(window)
        try Clicks.click(at: row, in: window)
        #expect(model.selection.sessionId == Self.other.id)
    }

    /// The composer keeps the keyboard through the list's motion and the sidebar's.
    @Test(.timeLimit(.minutes(15))) func theComposerKeepsTheKeyboardThroughBothPanels() async throws {
        let model = Self.model()
        let layout = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: layout))
        defer { window.close() }
        _ = try await Self.ready(window)
        let composer = try #require(Self.composer(in: window))
        #expect(await eventually { window.firstResponder === composer })

        model.toggleSessionList()
        _ = await Self.frames(window)
        #expect(window.firstResponder === composer)
        layout.setPinned(false)
        _ = await Self.frames(window)
        #expect(window.firstResponder === composer)
        layout.setPinned(true)
        model.toggleSessionList()
        _ = await Self.frames(window)
        #expect(window.firstResponder === composer && Self.composer(in: window) === composer)
    }

    /// The list hidden, then the last session ends: the board falls back to its empty state
    /// while the list's move toward open runs with no list on screen. The move still settles
    /// and the next session's conversation reflows with the window.
    @Test(.timeLimit(.minutes(15))) func afterEndingTheLastSessionWithTheListHiddenTheNextSessionStillWraps() async throws {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: [Self.session], pending: [])))
        // Selected with no conversation held: once it ends, nothing of it stays on screen.
        model.select(session: Self.session.id)
        let window = Self.window(SessionsBoard(model: model, host: nil), resizable: true)
        defer { window.close() }
        model.toggleSessionList()
        _ = await Self.frames(window)
        model.apply(.event(seq: 2, .sessionRemoved(id: Self.session.id)))
        #expect(model.shownSession == nil)
        // The empty state, once the ended session's view has faded out.
        #expect(await eventually {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.composer(in: window) == nil
        })

        let next = Fixtures.session("s-e555", project: "atelier", status: .working, age: 5, task: "Next")
        model.apply(.event(seq: 3, .snapshot(sessions: [next], pending: [])))
        model.openLiveView(sessionId: next.id)
        let items = (0..<80).map { F.assistant("n-\($0)", TimeInterval($0), "Row \($0). " + Self.paragraph) }
        model.apply(.timeline(sessionId: next.id, items: items, reset: true))
        let before = try await Self.ready(window)
        #expect(before.overflow <= 0.5)
        // Rows wrap into more lines in a narrower window.
        window.setContentSize(CGSize(width: Self.size.width - 300, height: Self.size.height))
        #expect(await eventually { (Self.sample(window)?.contentHeight ?? 0) > before.contentHeight })
    }

    // MARK: Keep sidebar open

    @Test(.timeLimit(.minutes(15))) func theSidebarSlotMovesTheSessionSmoothly() async throws {
        let model = Self.model()
        let layout = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: layout))
        defer { window.close() }
        _ = try await Self.ready(window)
        try await Self.readHistory(model, in: window)
        let scroll = try #require(Self.conversation(in: window))
        let start = try #require(Self.sample(window))

        layout.setPinned(false)
        Self.expectSmooth(await Self.frames(window), from: start)
        let unpinned = try #require(Self.sample(window))
        layout.setPinned(true)
        Self.expectSmooth(await Self.frames(window), from: unpinned)

        #expect(Self.conversation(in: window) === scroll)
        #expect(model.timelines[Self.session.id]?.follower.isFollowing == false)
        #expect(SlowRunner.isSet || Self.heldPlace(scroll, as: start))
    }

    // MARK: Reduce Motion

    /// Under Reduce Motion both panels switch at once: the first frame that differs is the
    /// last one.
    @Test(.timeLimit(.minutes(15))) func underReduceMotionThePanelsSwitchAtOnce() async throws {
        let model = Self.model()
        let layout = SidebarLayout(isPinned: true)
        let window = Self.window(RootView(model: model, terminalHost: nil, sidebar: layout), reduceMotion: true)
        defer { window.close() }
        let start = try await Self.ready(window)

        model.toggleSessionList()
        let hidden = await Self.frames(window)
        #expect(hidden.count == 1 && hidden.first?.composer.minX != start.composer.minX)
        layout.setPinned(false)
        let unpinned = await Self.frames(window)
        #expect(unpinned.count == 1 && unpinned.first?.composer.minX != hidden.first?.composer.minX)
    }
}

/// A click delivered to a window, as AppKit would deliver it.
@MainActor
enum Clicks {
    static func click(at point: CGPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        window.contentView?.layoutSubtreeIfNeeded()
    }
}

/// The panel's own bookkeeping (`PanelMotion`).
@Suite(.testWindows)
struct PanelMotionStateTests {
    @Test func aMoveSettlesOnlyWhenItIsTheLatest() {
        var motion = PanelMotion(isOpen: true)
        let first = motion.begin()
        motion.place(open: false)
        #expect(motion.isMoving && !motion.isOpen)
        let second = motion.begin()
        motion.place(open: true)
        motion.settle(first)
        #expect(motion.isMoving)
        motion.settle(second)
        #expect(!motion.isMoving && motion.isOpen)
    }

    /// The list takes input only while open: closing, it is inert (disabled, so out of the
    /// focus loop, and hidden from VoiceOver) but still drawn; closed, it is gone.
    @MainActor @Test func onlyAnOpenListTakesInputAndAClosedOneIsGone() {
        var motion = PanelMotion(isOpen: true)
        #expect(SessionsBoard.listTakesInput(motion) && SessionsBoard.isListBuilt(motion))
        let move = motion.begin()
        motion.place(open: false)
        #expect(!SessionsBoard.listTakesInput(motion) && SessionsBoard.isListBuilt(motion))
        motion.settle(move)
        #expect(!SessionsBoard.listTakesInput(motion) && !SessionsBoard.isListBuilt(motion))
        _ = motion.begin()
        motion.place(open: true)
        #expect(SessionsBoard.listTakesInput(motion) && SessionsBoard.isListBuilt(motion))
    }

    /// The panels and the sidebar share one spring, so their edges move in step.
    @Test func reduceMotionHasNoAnimationAndThePanelsUseTheSidebarsSpring() {
        #expect(PanelMotion.animation(reduceMotion: true) == nil)
        #expect(PanelMotion.animation(reduceMotion: false) == Motion.sidebarSpring)
        #expect(Motion.sidebar(reduceMotion: false) == Motion.sidebarSpring)
    }

    @MainActor @Test func aMoveToWhereThePanelIsDoesNothing() {
        var motion = PanelMotion(isOpen: true)
        let binding = Binding(get: { motion }, set: { motion = $0 })
        PanelMotion.move(binding, to: true, animation: Motion.sidebarSpring)
        #expect(motion == PanelMotion(isOpen: true))
        PanelMotion.move(binding, to: false, animation: nil)
        #expect(!motion.isOpen && !motion.isMoving && motion.generation == 1)
    }
}
