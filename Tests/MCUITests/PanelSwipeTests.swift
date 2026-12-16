import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// The supervisor panel's two-finger swipe: left brings it out, right puts it away, with the
/// suggestion rows' thresholds and axis rule; where it works; what it leaves to content that
/// scrolls sideways, to suggestion rows and to sheets.
@MainActor
@Suite(.testWindows)
struct PanelSwipeTests {
    let sent = SentMessages()

    func makeModel(area: AppArea = .inbox) -> AppModel {
        let model = Models.typical()
        model.show(area)
        let sent = sent
        model.onSend = { sent.record($0) }
        return model
    }

    /// Fingers `total` points sideways in ten slow steps (no flick), then lifted, then the
    /// momentum that runs on: what each event's swipe took.
    @discardableResult
    func swipe(
        _ overlay: SupervisorPanelOverlay, by total: CGFloat, dy: CGFloat = 0, steps: Int = 10, interval: Double = 0.2
    ) -> [Bool] {
        var taken = [overlay.receive(SwipeEvent(phase: .began, dx: 0, dy: 0, time: 0))]
        for step in 1...steps {
            let event = SwipeEvent(
                phase: .changed, dx: total / CGFloat(steps), dy: dy / CGFloat(steps), time: Double(step) * interval)
            taken.append(overlay.receive(event))
        }
        let lift = Double(steps) * interval + 0.05
        taken.append(overlay.receive(SwipeEvent(phase: .ended, dx: 0, dy: 0, time: lift)))
        for step in 1...3 {
            taken.append(overlay.receive(SwipeEvent(phase: .momentum, dx: total / 10, dy: 0, time: lift + Double(step) * 0.02)))
        }
        return taken
    }

    // MARK: The gesture

    @Test func swipingLeftPastTheThresholdBringsThePanelOutOnce() {
        let model = makeModel()
        let tracker = SwipeTracker()
        var haptics = 0
        tracker.haptic = { haptics += 1 }
        let overlay = SupervisorPanelOverlay(model: model, swipe: tracker)
        #expect(!model.supervisorPanel.isOpen)
        let taken = swipe(overlay, by: -200)
        #expect(tracker.threshold == SupervisorPanelOverlay.swipeWidth * RowSwipe.Limits.commitFraction)
        #expect(model.supervisorPanel.isOpen && model.supervisorPanel.isFocused, "as the edge tab opens it")
        #expect(sent.all == [.openSupervisor])
        // The began passes on; the sideways movement, the lift and its momentum are the panel's.
        #expect(taken == [false] + Array(repeating: true, count: 10) + [false, true, true, true])
        #expect(haptics == 1 && tracker.offset == 0)
        // The momentum and a stray movement after the lift never toggle again.
        _ = overlay.receive(SwipeEvent(phase: .changed, dx: -300, dy: 0, time: 3))
        _ = overlay.receive(SwipeEvent(phase: .ended, dx: 0, dy: 0, time: 3.01))
        #expect(model.supervisorPanel.isOpen && sent.all == [.openSupervisor])
    }

    @Test func swipingRightPastTheThresholdPutsItAway() {
        let model = makeModel()
        model.toggleSupervisorPanel()
        #expect(model.supervisorPanel.isFocused)
        let blur = model.blurToken
        let overlay = SupervisorPanelOverlay(model: model, swipe: SwipeTracker())
        swipe(overlay, by: 200)
        #expect(!model.supervisorPanel.isOpen)
        #expect(!model.supervisorPanel.isFocused && model.blurToken == blur + 1, "the window takes the keyboard back")
        #expect(sent.all == [.openSupervisor, .closeSupervisor])
    }

    @Test func theWrongWayAShortSwipeAndCancelDoNothing() {
        let model = makeModel()
        let overlay = SupervisorPanelOverlay(model: model, swipe: SwipeTracker())
        // Closed: fingers right, however far.
        swipe(overlay, by: 400)
        #expect(!model.supervisorPanel.isOpen)
        // Under the threshold, slowly.
        swipe(overlay, by: -100)
        #expect(!model.supervisorPanel.isOpen)
        // Past it, then cancelled.
        _ = overlay.receive(SwipeEvent(phase: .began, dx: 0, dy: 0, time: 0))
        _ = overlay.receive(SwipeEvent(phase: .changed, dx: -300, dy: 0, time: 0.1))
        _ = overlay.receive(SwipeEvent(phase: .cancelled, dx: 0, dy: 0, time: 0.2))
        #expect(!model.supervisorPanel.isOpen)
        // Open: fingers left.
        model.openSupervisorPanel()
        swipe(overlay, by: -400)
        #expect(model.supervisorPanel.isOpen)
    }

    @Test func aFlickCommitsAsARowsDoes() {
        let model = makeModel()
        let overlay = SupervisorPanelOverlay(model: model, swipe: SwipeTracker())
        // 60 pt in 0.05 s: under the threshold, but fast.
        swipe(overlay, by: -60, steps: 5, interval: 0.01)
        #expect(model.supervisorPanel.isOpen)
    }

    @Test func aVerticalScrollIsNeverThePanels() {
        let model = makeModel()
        let overlay = SupervisorPanelOverlay(model: model, swipe: SwipeTracker())
        let taken = swipe(overlay, by: -200, dy: 400)
        #expect(taken.allSatisfy { !$0 })
        #expect(!model.supervisorPanel.isOpen)
        // Momentum alone, with no gesture before it, does nothing either.
        #expect(!overlay.receive(SwipeEvent(phase: .momentum, dx: -500, dy: 0, time: 9)))
        #expect(!model.supervisorPanel.isOpen)
    }

    @Test func thePanelAndTheTabFollowTheFingersUnlessReduceMotion() {
        #expect(PanelSwipe.offers(isOpen: false) == SwipeOffers(open: false, dismiss: true))
        #expect(PanelSwipe.offers(isOpen: true) == SwipeOffers(open: true, dismiss: false))
        #expect(PanelSwipe.opens(.dismiss) && !PanelSwipe.opens(.open))
        #expect(PanelSwipe.panelOffset(120, reduceMotion: false) == 120)
        #expect(PanelSwipe.panelOffset(120, reduceMotion: true) == 0)
        #expect(PanelSwipe.tabOffset(-10, reduceMotion: false) == -10)
        #expect(PanelSwipe.tabOffset(-300, reduceMotion: false) == -PanelSwipe.tabTravel)
        #expect(PanelSwipe.tabOffset(20, reduceMotion: false) == 0, "never off the window's edge")
        #expect(PanelSwipe.tabOffset(-10, reduceMotion: true) == 0)

        let model = makeModel()
        let tracker = SwipeTracker()
        let overlay = SupervisorPanelOverlay(model: model, swipe: tracker)
        _ = overlay.receive(SwipeEvent(phase: .began, dx: 0, dy: 0, time: 0))
        _ = overlay.receive(SwipeEvent(phase: .changed, dx: -90, dy: 0, time: 0.1))
        #expect(tracker.offset == -90 && tracker.armed == nil)
        _ = overlay.receive(SwipeEvent(phase: .changed, dx: -60, dy: 0, time: 0.2))
        #expect(tracker.armed == .dismiss)
    }

    // MARK: Where it works

    @Test func itWorksWhereverThePanelIsAndNotWhereTheSupervisorIsThePage() {
        let model = makeModel()
        for area in [AppArea.inbox, .sessions, .decided, .dashboard] {
            model.show(area)
            #expect(model.canSwipeSupervisorPanel, "\(area)")
        }
        // Home: docked in a wide window, the ⌘J panel in a narrow one.
        model.show(.home)
        model.setHomeDockFits(true)
        #expect(!model.canSwipeSupervisorPanel)
        model.setHomeDockFits(false)
        #expect(model.canSwipeSupervisorPanel)
        // The Supervisor page is the supervisor: nothing to swipe.
        model.show(.supervisor)
        #expect(!model.canSwipeSupervisorPanel)
        // A project page over it docks its own Thread: nothing to swipe either.
        model.openProject(ProjectFixtures.path)
        #expect(model.isShowingProject && !model.canSwipeSupervisorPanel)

        // Where it does not work, a committed swipe does nothing.
        model.closeProjectPage()
        model.swipeSupervisorPanel(.dismiss)
        #expect(!model.supervisorPanel.isOpen)
    }

    @Test func nothingModalMayBeOpen() {
        let model = makeModel()
        #expect(!model.isModalShown)
        let opens: [(String, (AppModel) -> Void, (AppModel) -> Void)] = [
            ("shortcuts", { $0.focusState.showsShortcuts = true }, { $0.focusState.showsShortcuts = false }),
            ("new session", { $0.isComposingSession = true }, { $0.isComposingSession = false }),
            ("bypass", { $0.pendingBypassConfirmation = "s-7f3a" }, { $0.pendingBypassConfirmation = nil }),
            ("table", { $0.isTableViewOpen = true }, { $0.isTableViewOpen = false }),
            ("agents", { $0.agentsView.open = .init(sessionId: "s-7f3a") }, { $0.agentsView.open = nil }),
        ]
        for (name, open, close) in opens {
            open(model)
            #expect(model.isModalShown && !model.canSwipeSupervisorPanel, "\(name)")
            model.swipeSupervisorPanel(.dismiss)
            #expect(!model.supervisorPanel.isOpen, "\(name)")
            close(model)
        }
        model.swipeSupervisorPanel(.dismiss)
        #expect(model.supervisorPanel.isOpen)
        // Already out: a second left swipe does not move the keyboard again.
        model.supervisorPanel.isFocused = false
        model.swipeSupervisorPanel(.dismiss)
        #expect(model.supervisorPanel.isOpen && !model.supervisorPanel.isFocused)
    }

    // MARK: What a gesture over the window is

    static func window(_ size: CGSize = CGSize(width: 400, height: 300)) -> TestWindow {
        let window = TestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: CGRect(origin: .zero, size: size))
        return window
    }

    static func panelCatcher(in window: NSWindow, isAvailable: Bool = true, blocked: Bool = false) -> SwipeCatcherView {
        let catcher = SwipeCatcherView()
        catcher.addMonitor = { _, _ in "token" }
        catcher.removeMonitor = { _ in }
        catcher.claim = { view, point in PanelSwipe.claims(view, at: point, isAvailable: isAvailable, isBlocked: { _ in blocked }) }
        catcher.receive = { $0.phase != .began }
        catcher.frame = CGRect(x: 360, y: 0, width: 40, height: 300)
        window.contentView?.addSubview(catcher)
        return catcher
    }

    @Test func contentThatScrollsSidewaysKeepsTheGesture() {
        let narrow = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(!PanelSwipe.canScrollSideways(narrow), "no document")
        narrow.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 400))
        #expect(!PanelSwipe.canScrollSideways(narrow), "only taller")
        let wide = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 100))
        wide.documentView = document
        #expect(PanelSwipe.canScrollSideways(wide))
        // From a view inside it, through a scroll view that only scrolls up and down.
        let cell = NSView(frame: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addSubview(cell)
        narrow.documentView?.addSubview(wide)
        #expect(PanelSwipe.scrollsSideways(from: cell))
        #expect(PanelSwipe.scrollsSideways(from: wide), "at either scroll edge: it is the content's")
        #expect(!PanelSwipe.scrollsSideways(from: narrow.documentView))
        #expect(!PanelSwipe.scrollsSideways(from: nil))

        let window = Self.window()
        defer { window.close() }
        let table = NSScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        table.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 100))
        window.contentView?.addSubview(table)
        let catcher = Self.panelCatcher(in: window)
        let began = SwipeEvent(phase: .began, dx: 0, dy: 0, time: 0)
        let changed = SwipeEvent(phase: .changed, dx: -30, dy: 0, time: 0.1)
        // Over the wide table: the table's, at any scroll position.
        #expect(!catcher.route(began, window: window, at: CGPoint(x: 50, y: 50)))
        #expect(!catcher.route(changed, window: window, at: CGPoint(x: 50, y: 50)))
        table.contentView.scroll(to: CGPoint(x: 400, y: 0))
        #expect(!catcher.route(began, window: window, at: CGPoint(x: 50, y: 50)))
        #expect(!catcher.route(changed, window: window, at: CGPoint(x: 50, y: 50)))
        // Anywhere else in the window, even far from the panel: the panel's.
        #expect(!catcher.route(began, window: window, at: CGPoint(x: 50, y: 250)))
        #expect(catcher.route(changed, window: window, at: CGPoint(x: 50, y: 50)))
    }

    @Test func aGestureOnASuggestionRowIsTheRows() {
        let window = Self.window()
        defer { window.close() }
        let row = SwipeCatcherView()
        row.addMonitor = { _, _ in "row" }
        row.removeMonitor = { _ in }
        row.frame = CGRect(x: 0, y: 100, width: 300, height: 60)
        window.contentView?.addSubview(row)
        let catcher = Self.panelCatcher(in: window)
        #expect(row.isRow && !catcher.isRow)
        #expect(SwipeCatcherView.rows.allObjects.contains { $0 === row })
        #expect(!SwipeCatcherView.rows.allObjects.contains { $0 === catcher })
        #expect(SwipeCatcherView.rowShows(at: CGPoint(x: 10, y: 120), in: window))
        #expect(!SwipeCatcherView.rowShows(at: CGPoint(x: 10, y: 20), in: window))
        #expect(!SwipeCatcherView.rowShows(at: CGPoint(x: 10, y: 120), in: nil))
        #expect(!catcher.claims(at: CGPoint(x: 10, y: 120)))
        #expect(catcher.claims(at: CGPoint(x: 10, y: 20)))
        // A row taken out of the window is no longer listed.
        row.removeFromSuperview()
        #expect(!SwipeCatcherView.rows.allObjects.contains { $0 === row })
        #expect(catcher.claims(at: CGPoint(x: 10, y: 120)))
    }

    @Test func aSheetOrAnUnavailablePanelLeavesEveryGesture() {
        let window = Self.window()
        defer { window.close() }
        #expect(!Self.panelCatcher(in: window, blocked: true).claims(at: CGPoint(x: 10, y: 20)))
        #expect(!Self.panelCatcher(in: window, isAvailable: false).claims(at: CGPoint(x: 10, y: 20)))
        #expect(!PanelSwipe.isBlocked(window), "no sheet, no modal window")
        // Out of a window: nothing to claim, nothing to hit.
        let loose = SwipeCatcherView()
        loose.claim = { view, point in PanelSwipe.claims(view, at: point, isAvailable: true) }
        #expect(!loose.claims(at: .zero))
        #expect(loose.viewHit(at: .zero) == nil)
    }

    // MARK: In a real SwiftUI tree

    static func catchers(in view: NSView) -> [SwipeCatcherView] {
        view.subviews.flatMap { ($0 as? SwipeCatcherView).map { [$0] } ?? catchers(in: $0) }
    }

    struct Screen: View {
        let model: AppModel

        var body: some View {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    Color.blue.frame(width: 1_200, height: 100)
                }
                .frame(height: 100)
                Color.gray.frame(maxHeight: .infinity)
            }
            .overlay(alignment: .trailing) { SupervisorPanelOverlay(model: model) }
        }
    }

    @Test func overTheWindowTheOverlaysCatcherLeavesAHorizontalScrollViewItsGesture() async throws {
        let model = makeModel()
        let size = CGSize(width: 600, height: 400)
        let window = TestWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: Screen(model: model))
        window.contentView = host
        let laidOut = await eventually {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            return Self.catchers(in: host).count == 1
        }
        #expect(laidOut)
        let catcher = try #require(Self.catchers(in: host).first)
        #expect(!catcher.isRow && catcher.hasMonitor)
        // The horizontal scroll view is the top 100 pt (window y 300…400).
        #expect(!catcher.claims(at: CGPoint(x: 100, y: 350)))
        #expect(catcher.claims(at: CGPoint(x: 100, y: 150)))
        model.isComposingSession = true
        #expect(!catcher.claims(at: CGPoint(x: 100, y: 150)))
        model.isComposingSession = false
        // Its events reach the overlay's swipe.
        #expect(!catcher.receive(SwipeEvent(phase: .began, dx: 0, dy: 0, time: 0)))
        #expect(catcher.receive(SwipeEvent(phase: .changed, dx: -30, dy: 0, time: 0.1)))
    }
}
