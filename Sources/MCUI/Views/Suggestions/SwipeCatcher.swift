import AppKit
import SwiftUI

extension SwipeEvent {
    /// A trackpad's scroll as the fingers moved, or nil for anything else: a mouse wheel (no
    /// precise deltas) or another kind of event. With natural scrolling the content follows
    /// the fingers, so the deltas are the fingers' own; with the other setting
    /// (`isDirectionInvertedFromDevice` false) they are reversed back.
    init?(_ event: NSEvent) {
        guard event.type == .scrollWheel, event.hasPreciseScrollingDeltas else { return nil }
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        self.init(
            phase: Self.phase(event.phase, momentum: event.momentumPhase), dx: sign * event.scrollingDeltaX,
            dy: sign * event.scrollingDeltaY, time: event.timestamp)
    }

    static func phase(_ phase: NSEvent.Phase, momentum: NSEvent.Phase) -> Phase {
        guard momentum.isEmpty else { return .momentum }
        switch phase {
        case .began: return .began
        case .changed: return .changed
        case .ended: return .ended
        case .cancelled: return .cancelled
        default: return .other
        }
    }
}

/// An invisible view behind a suggestion row that reads the trackpad's scroll events for it.
/// A scroll goes to the view under the pointer and then to the feed's scroll view, never to
/// a view behind the row, so it watches the window's scroll events (AppKit's local monitor)
/// while it is in a window. A gesture is the row's only when it began over the row's visible
/// part with nothing laid over it (`showsRow(at:)`), and an event is swallowed only when
/// `receive` takes it (the row's sideways swipe); every other event passes on untouched, so
/// the feed scrolls as usual. Clicks pass through it.
///
/// The supervisor panel's swipe uses the same view with its own rule for where a gesture is
/// its own (`claim`, `PanelSwipeCatcher`). Rows in a window are listed (`rows`), so the
/// panel leaves every gesture that starts on a row to the row.
final class SwipeCatcherView: NSView {
    typealias AddMonitor = @MainActor (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any?

    /// The row's swipe: true when it took the event.
    var receive: @MainActor (SwipeEvent) -> Bool = { _ in false }
    /// The window an event belongs to (tests give their own).
    var windowOf: @MainActor (NSEvent) -> NSWindow? = { $0.window }
    /// AppKit's local monitor (tests give their own before the view joins a window).
    var addMonitor: AddMonitor = { NSEvent.addLocalMonitorForEvents(matching: $0, handler: $1) }
    var removeMonitor: @MainActor (Any) -> Void = { NSEvent.removeMonitor($0) }
    private var monitor: Any?
    /// The gesture under way began over this row.
    private var tracking = false

    var hasMonitor: Bool { monitor != nil }

    /// The suggestion rows in a window now (weakly held).
    static let rows = NSHashTable<SwipeCatcherView>.weakObjects()

    /// Where a gesture beginning at a point (in the window) is this catcher's; nil for a
    /// suggestion row's catcher, whose gestures begin on the row as drawn (`showsRow(at:)`).
    var claim: (@MainActor (SwipeCatcherView, NSPoint) -> Bool)?

    /// A suggestion row's catcher (listed in `rows`), not the panel's.
    var isRow: Bool { claim == nil }

    /// `point` (in `window`) is on a suggestion row as drawn: a gesture starting there is the row's.
    static func rowShows(at point: NSPoint, in window: NSWindow?) -> Bool {
        rows.allObjects.contains { $0.isRow && $0.window != nil && $0.window === window && $0.showsRow(at: point) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            removeMonitor(monitor)
            self.monitor = nil
        }
        tracking = false
        guard window != nil else {
            Self.rows.remove(self)
            return
        }
        if isRow { Self.rows.add(self) }
        // Local monitors run on the main thread.
        monitor = addMonitor(.scrollWheel) { [weak self] event in
            let taken = MainActor.assumeIsolated { self?.takes(event) == true }
            return taken ? nil : event
        }
    }

    /// AppKit's event is the row's: the monitor swallows it.
    func takes(_ event: NSEvent) -> Bool {
        guard window != nil, let swipe = SwipeEvent(event) else { return false }
        return route(swipe, window: windowOf(event), at: event.locationInWindow)
    }

    /// A gesture's start decides whether it is this row's: it began in this view's window,
    /// where `claims(at:)` takes it (for a row, over the part of the row that shows). Every
    /// later event of it goes to the row, wherever the pointer is.
    func route(_ swipe: SwipeEvent, window eventWindow: NSWindow?, at point: NSPoint) -> Bool {
        if swipe.phase == .began {
            tracking = eventWindow != nil && eventWindow === window && claims(at: point)
        }
        return tracking && receive(swipe)
    }

    /// A gesture that begins at `point` (in the window) is this catcher's: for a row, it
    /// begins on the row as drawn.
    func claims(at point: NSPoint) -> Bool {
        claim.map { $0(self, point) } ?? showsRow(at: point)
    }

    /// The view a click at `point` (in the window) would reach, or nil outside the window's content.
    func viewHit(at point: NSPoint) -> NSView? {
        guard let content = window?.contentView, let frameView = content.superview else { return nil }
        return content.hitTest(frameView.convert(point, from: nil))
    }

    /// `point` (in the window) is on the row as drawn: inside the row's visible part, not on a
    /// part the feed scrolled under something else, and nothing is laid over it there. A click
    /// at the point would reach a view that holds the row (`hitTest` lands on an ancestor), and
    /// one inside the feed's scroll view: a composer, a header, a toast or another overlay
    /// outside it, AppKit's or SwiftUI's own, takes the point instead.
    func showsRow(at point: NSPoint) -> Bool {
        guard visibleRect.intersection(bounds).contains(convert(point, from: nil)),
              let content = window?.contentView, let hit = viewHit(at: point) else { return false }
        return isDescendant(of: hit) && hit.isDescendant(of: enclosingScrollView ?? content)
    }
}

/// `SwipeCatcherView` for SwiftUI: put behind a row with `.background`.
struct SwipeCatcher: NSViewRepresentable {
    let receive: @MainActor (SwipeEvent) -> Bool

    func makeNSView(context: Context) -> SwipeCatcherView {
        let view = SwipeCatcherView()
        view.receive = receive
        return view
    }

    func updateNSView(_ view: SwipeCatcherView, context: Context) {
        view.receive = receive
    }
}
