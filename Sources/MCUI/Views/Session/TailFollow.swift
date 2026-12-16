import SwiftUI

/// What the conversation list needs from whoever decides follow-tail: the store's
/// `TailFollower`, and where to report the list's scrolling. Values and callbacks, so the
/// list has no model dependency.
struct TailFollowInput {
    var follower: TailFollower
    /// End and ⌘↓ work now (the conversation has the keyboard): the pill names them.
    var showsKeys = false
    /// The list's bottom moved across `TailFollower.followDistance`; `byUser` when the user
    /// scrolled it (`TailFollower.scrolled(distanceFromBottom:byUser:)`).
    var onScroll: (_ distanceFromBottom: CGFloat, _ byUser: Bool) -> Void
    /// The pill was clicked: the list jumped to the newest row.
    var onJumpToLatest: () -> Void

    var isFollowing: Bool { follower.isFollowing }
    var unseenCount: Int { follower.unseenCount }

    /// Follows the tail and ignores every report (previews, snapshots).
    static var following: TailFollowInput {
        TailFollowInput(follower: TailFollower(), onScroll: { _, _ in }, onJumpToLatest: {})
    }
}

/// The list's scroll geometry, as follow-tail reads it: whole points, so a frame that moves
/// nothing reports nothing.
struct ListMetrics: Equatable {
    var contentHeight: CGFloat
    var distanceFromBottom: CGFloat
    /// The viewport's height.
    var containerHeight: CGFloat

    init(contentHeight: CGFloat, distanceFromBottom: CGFloat, containerHeight: CGFloat = 0) {
        self.contentHeight = contentHeight.rounded()
        self.distanceFromBottom = distanceFromBottom.rounded()
        self.containerHeight = containerHeight.rounded()
    }

    init(_ geometry: ScrollGeometry) {
        self.init(
            contentHeight: geometry.contentSize.height,
            distanceFromBottom: TailFollowLogic.distanceFromBottom(
                offsetY: geometry.contentOffset.y, containerHeight: geometry.containerSize.height,
                contentHeight: geometry.contentSize.height),
            containerHeight: geometry.containerSize.height)
    }
}

/// What the list does after its geometry changed: report the bottom crossing, and scroll.
struct ListReaction: Equatable {
    /// The distance to report (`TailFollowInput.onScroll`), when it crossed the follow line.
    var report: CGFloat?
    var scroll: TailFollower.ScrollAdjustment
}

/// The list's scroll decisions as pure functions. The rules themselves are `TailFollower`'s.
enum TailFollowLogic {
    /// How far the list's bottom edge is above the content's bottom, in points.
    static func distanceFromBottom(offsetY: CGFloat, containerHeight: CGFloat, contentHeight: CGFloat) -> CGFloat {
        contentHeight - (offsetY + containerHeight)
    }

    /// Only the user's own scrolling changes follow-tail; our `scrollTo`, a row growing, or
    /// the bottom anchor re-applying never do.
    static func isUserDriven(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .tracking, .interacting, .decelerating: true
        case .idle, .animating: false
        }
    }

    /// What changes when the tail does: a new row or `!` run, or the last tool strip growing.
    struct TailKey: Hashable {
        let count: Int
        let lastId: String?
        let lastCalls: Int
    }

    static func tailKey(_ entries: [ConversationEntry]) -> TailKey {
        guard let last = entries.last else { return TailKey(count: 0, lastId: nil, lastCalls: 0) }
        return TailKey(count: entries.count, lastId: last.id, lastCalls: last.row.map(callCount) ?? 0)
    }

    static func callCount(_ row: TimelineRow) -> Int {
        switch row {
        // A nested call growing the last strip is new output too.
        case .tools(_, let calls): calls.reduce(calls.count) { $0 + $1.children.count }
        case .user, .assistant, .notice: 0
        }
    }

    /// The list's reaction to its geometry going from `old` to `new` (the list's real path,
    /// `ConversationList.geometryChanged`):
    /// - crossing the follow line is reported, with whether the user scrolled;
    /// - growth is `TailFollower.contentGrew`'s. Growth that left the distance to the bottom
    ///   as it was happened above what the user reads (rows loaded above, kept in place by
    ///   the list's `ScrollPosition`) or under a list held at its bottom; growth that moved
    ///   it happened below. Following, the list scrolls only when it is not at the bottom.
    ///
    /// - following, a list off its bottom goes back to its last child, and so does one at its
    ///   bottom whose content leaps (`leaps`): the leap is SwiftUI correcting its estimate of
    ///   the rows it has not built, and the bottom it holds may lie past every row it built
    ///   (BUG2). A following list is off its bottom only by such estimates: the user's own
    ///   scroll never counts here, and stops following once it crosses the follow line.
    ///
    /// While the user scrolls (`userScrolling`) the list never scrolls itself: a slow
    /// scroll up during streaming is never snapped back before it crosses the line.
    static func react(old: ListMetrics, new: ListMetrics, follower: TailFollower, userScrolling: Bool) -> ListReaction {
        let crossed = TailFollower.isNearBottom(distanceFromBottom: old.distanceFromBottom)
            != TailFollower.isNearBottom(distanceFromBottom: new.distanceFromBottom)
        let above = abs(new.distanceFromBottom - old.distanceFromBottom) < 1
        var (_, scroll) = follower.contentGrew(by: new.contentHeight - old.contentHeight, aboveViewport: above)
        if scroll == .followToBottom, new.distanceFromBottom < 1 || userScrolling {
            scroll = .none
        }
        let report = crossed ? new.distanceFromBottom : nil
        if scroll != .followToBottom, !userScrolling, follower.isFollowing, isFarOff(new) || leaps(from: old, to: new) {
            return ListReaction(report: report, scroll: .followToBottom)
        }
        return ListReaction(report: report, scroll: scroll)
    }

    /// The content's height changed by at least this share of the viewport in one step:
    /// more than a streamed line or a new row adds, so an estimate SwiftUI corrected.
    static let leapShare: CGFloat = 0.5

    /// The list is a whole viewport or more above its bottom.
    static func isFarOff(_ metrics: ListMetrics) -> Bool {
        metrics.containerHeight > 0 && metrics.distanceFromBottom >= metrics.containerHeight
    }

    /// The content's height changed by `leapShare` of the viewport or more.
    static func leaps(from old: ListMetrics, to new: ListMetrics) -> Bool {
        new.containerHeight > 0 && abs(new.contentHeight - old.contentHeight) >= new.containerHeight * leapShare
    }

    /// Following again by a key or a send (not the user's own scroll) scrolls to the newest
    /// row, unless the list already sits within the follow line: no snap there.
    static func scrollsOnRearm(isFollowing: Bool, phase: ScrollPhase, distanceFromBottom: CGFloat) -> Bool {
        isFollowing && !isUserDriven(phase) && !TailFollower.isNearBottom(distanceFromBottom: distanceFromBottom)
    }

    /// The pill's words: always "Jump to latest", with how many arrived unseen.
    static func pillTitle(unseen: Int) -> String {
        unseen > 0 ? "↓ Jump to latest · \(unseen) new" : "↓ Jump to latest"
    }

    /// The pill's key hint, from the catalog (End, ⌘↓).
    static var pillKeys: String {
        ShortcutCatalog.all.filter { $0.intent == .jumpToLatest }.map(\.hint).joined(separator: " ")
    }

    static func pillAccessibilityLabel(unseen: Int) -> String {
        switch unseen {
        case 0: "Jump to the latest message"
        case 1: "1 new item, jump to the latest"
        default: "\(unseen) new items, jump to the latest"
        }
    }

    // MARK: Row motion

    /// The rows' ends, to tell an arrival at the tail from a reset or rows loaded above.
    struct Ends: Equatable {
        let firstId: String?
        let lastId: String?
        let count: Int

        init(_ rows: [ConversationEntry]) {
            firstId = rows.first?.id
            lastId = rows.last?.id
            count = rows.count
        }
    }

    /// How far back from the tail a row that was last may now sit for the change to count
    /// as arrivals: a batch never adds more than a frame's rows.
    static let arrivalWindow = 64

    /// What happened to the rows, from `old` (nil: nothing drawn yet) to `rows`.
    static func rowChange(from old: Ends?, to rows: [ConversationEntry]) -> MotionPolicy.Change? {
        guard let old, let lastId = rows.last?.id, let oldLast = old.lastId else { return .rowsReplaced }
        if lastId == oldLast {
            if rows.first?.id == old.firstId { return nil }
            return rows.count > old.count ? .rowsLoadedAbove : .rowsReplaced
        }
        let window = rows.dropLast().suffix(arrivalWindow)
        return window.contains { $0.id == oldLast } ? .token(.bubbleArrive) : .rowsReplaced
    }

    /// The rows' animation for a change from `old`: the arrival token at the tail, nothing
    /// for a reset, rows loaded above, or a row that changed in place.
    static func rowAnimation(from old: Ends?, to rows: [ConversationEntry], reduceMotion: Bool) -> Animation? {
        guard let change = rowChange(from: old, to: rows) else { return nil }
        return MotionPolicy.animation(for: change, reduceMotion: reduceMotion)
    }
}
