import AppKit
import SwiftUI

/// What scrolls sideways, so a gesture over it is that content's, not the panel's.
@MainActor
extension PanelSwipe {
    /// `view` or a view that holds it scrolls sideways: its content is wider than what shows.
    /// A gesture over it scrolls (or bounces) that content, also at its scroll edge.
    static func scrollsSideways(from view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            if let scroll = candidate as? NSScrollView, canScrollSideways(scroll) { return true }
            current = candidate.superview
        }
        return false
    }

    /// The scroll view's content is wider than its visible part (by more than half a point).
    static func canScrollSideways(_ scroll: NSScrollView) -> Bool {
        guard let document = scroll.documentView else { return false }
        return document.frame.width > scroll.contentView.bounds.width + 0.5
    }
}

/// Where a gesture is the panel's.
@MainActor
extension PanelSwipe {
    /// A gesture that begins at `point` (in `catcher`'s window) is the panel's wherever it
    /// begins, unless: the panel cannot be swiped now (`isAvailable`: docked, or something
    /// modal is open), the window has a sheet or the app a modal window (`isBlocked`), the
    /// gesture begins on a suggestion row (the row's), or over something that scrolls sideways.
    static func claims(
        _ catcher: SwipeCatcherView, at point: NSPoint, isAvailable: Bool, isBlocked: @MainActor (NSWindow) -> Bool = isBlocked
    ) -> Bool {
        guard let window = catcher.window, isAvailable, !isBlocked(window) else { return false }
        guard !SwipeCatcherView.rowShows(at: point, in: window) else { return false }
        return !scrollsSideways(from: catcher.viewHit(at: point))
    }

    /// The window shows a sheet, or the app a modal window.
    static func isBlocked(_ window: NSWindow) -> Bool {
        window.attachedSheet != nil || NSApplication.shared.modalWindow != nil
    }
}

/// The supervisor panel's catcher for SwiftUI, put behind the panel's overlay with
/// `.background`: a `SwipeCatcherView` whose gestures are the panel's (`PanelSwipe.claims`).
struct PanelSwipeCatcher: NSViewRepresentable {
    let isAvailable: @MainActor () -> Bool
    let receive: @MainActor (SwipeEvent) -> Bool

    func makeNSView(context: Context) -> SwipeCatcherView {
        let view = SwipeCatcherView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SwipeCatcherView, context: Context) {
        let isAvailable = isAvailable
        view.claim = { catcher, point in PanelSwipe.claims(catcher, at: point, isAvailable: isAvailable()) }
        view.receive = receive
    }
}
