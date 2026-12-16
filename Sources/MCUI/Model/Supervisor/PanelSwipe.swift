import CoreGraphics

/// The supervisor panel's two-finger swipe: fingers moving left bring the panel out, fingers
/// moving right put it away. It is a suggestion row's swipe (`RowSwipe`, `SwipeTracker`,
/// `SwipeCatcherView`) with the panel's own rule for where a gesture is its own:
/// `RowSwipe`'s `.dismiss` (fingers left) opens the panel, its `.open` (fingers right) closes it.
enum PanelSwipe {
    /// How far the closed panel's edge tab follows the fingers.
    static let tabTravel: CGFloat = 24

    /// What a swipe may do now: bring the panel out while it is closed, put it away while it is open.
    static func offers(isOpen: Bool) -> SwipeOffers {
        SwipeOffers(open: isOpen, dismiss: !isOpen)
    }

    /// Whether a committed swipe opens the panel (fingers left) or closes it (fingers right).
    static func opens(_ action: SwipeAction) -> Bool {
        action == .dismiss
    }

    /// Where the open panel is drawn while the fingers move: with them, or still under Reduce Motion.
    static func panelOffset(_ offset: CGFloat, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : offset
    }

    /// Where the closed panel's edge tab is drawn: a little way left with the fingers, never
    /// off the window's edge, and still under Reduce Motion.
    static func tabOffset(_ offset: CGFloat, reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 0 : min(0, max(offset, -tabTravel))
    }
}
