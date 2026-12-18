import AppKit
import MCProtocol
import SwiftUI

/// The conversation: a lazily built column of rows, anchored at the bottom, that follows
/// new rows while the user is at the bottom and offers "↓ N new" while they read history.
/// The rows are the store's tail window; "Show earlier" asks it to grow. The session's `!`
/// commands run on the Studio sit among the rows, each after the row that was newest when it
/// was run (CMD2, `ConversationEntry.merge`); everything below about rows holds for them too.
///
/// Built for text that streams (spec §8a.2, §8a.5):
/// - Rows keep their ids, and each row view is compared before it is drawn again
///   (`TimelineRowView.==`), so an update draws the one row it changed.
/// - No row reads its own geometry.
/// - SwiftUI estimates the height of the rows it has not built; with replies of very
///   different heights the estimate is thousands of points off (BUG2). The list goes to its
///   bottom by the newest row from afar and by the edge from near (`firstMove`), then keeps
///   going while it settles (`settlingMove`); while following, a list a viewport off its
///   bottom, or one whose content leaps by half a viewport, goes there again
///   (`TailFollowLogic.react`).
/// - SwiftUI can also hold a following list at the bottom of an estimate past every row it
///   built while reporting it at its bottom (BUG3). The list watches which rows are in view
///   (`onScrollTargetVisibilityChange`) and, when following finds its newest row out of
///   view, goes back to that row (`checkShown`).
/// - While the user reads history, the list's `ScrollPosition` names a row (SwiftUI records
///   the user's scroll by row id), and SwiftUI keeps that row where it is as rows below
///   grow and rows above are added. The position holds the row, not `sizeChangeAnchor`;
///   only a keyboard request can retry a missed turn while reading.
/// - On every resize the same stack takes the width offered by the scroll view.
///   Its anchors work throughout, with one retry for a displaced row before motion ends.
struct ConversationList: View {
    /// The reading column fills the window (the user wants the room a wide window gives);
    /// only the session view's side margins hold it in.
    static let maxContentWidth: CGFloat = .infinity
    static let rowSpacing: CGFloat = Metrics.lg
    /// Room beside the rows for the turn cursor's hairline. The session view pulls the
    /// list out by as much, so the rows' edges stay on the reading column.
    static let gutter: CGFloat = Metrics.sm

    let rows: [TimelineRow]
    let hasEarlier: Bool
    let follow: TailFollowInput
    var watchID: UUID?
    var agentName = "Claude"
    /// The turn cursor's row (`j`/`k`): marked with an accent hairline and scrolled to the
    /// centre; nil follows the tail again.
    var cursorId: String?
    /// Messages sent but not yet confirmed. A message whose echo is among the rows (at
    /// their tail) is drawn there, dimmed with its chip; one without an echo is drawn below
    /// the rows.
    var pending: [PendingChip] = []
    /// The rows that are echoes (`TimelineStore.isLocal`): drawn with their chip while they
    /// have one, and never offering rewind or fork.
    var localIds: Set<String> = []
    /// A pending message's "Take back" and "Send again"; nil hides them (read-only).
    var pendingActions: PendingInputActions?
    /// Attachments this client sent, by host path: shown as thumbnails in the user's bubbles.
    var attachments: [String: ComposerAttachment] = [:]
    /// Which tool strips are open; a strip's line asks `onToggleStrip` to open or fold it.
    var expansion = StripExpansion.collapsed
    var onToggleStrip: ((String) -> Void)?
    /// A user message's menu (rewind, fork); nil leaves it out (read-only).
    var userRowActions: UserRowActions?
    /// Messages someone else sent (`TimelineStore.authors`) carry an identity chip.
    var authors: [String: MessageAuthor] = [:]
    /// A rewind's question, drawn under the message it goes back to.
    var rewind: RewindBar?
    /// The session's `!` commands, oldest first, and what their cards' buttons do; nil
    /// actions leave the runs out.
    var shellRuns: [ShellRunView] = []
    var shellActions: ShellRunActions?
    let onShowEarlier: () -> Void

    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var phase: ScrollPhase = .idle
    /// What the list last drew and where it sat, read without redrawing it.
    @State private(set) var seen = Seen()
    @State private var measurement = 0

    /// The rows' ends as last drawn and the last distance from the bottom. A reference, so
    /// writing it on every geometry change never redraws the list.
    final class Seen {
        var ends: TailFollowLogic.Ends?
        var distanceFromBottom: CGFloat = 0
        /// The row the last move to the bottom went to.
        var bottomTarget: BottomTarget?
        /// Counts the moves to the bottom, for each one's own anchor (`bottomAnchor`).
        var bottomMoves = 0
        /// How many more times the list may go to its bottom on its own (`correctBottom`).
        /// A requested move refills this budget. Individual resize frames do not.
        var corrections = Seen.correctionBudget
        static let correctionBudget = 3
        /// The list's geometry as last reported, and the content's height at the last move to
        /// the bottom.
        var metrics: ListMetrics?
        var movedAtHeight: CGFloat?
        /// Moves to the bottom are following one another (`moveToBottom`).
        var settling = false
        var settleTask: Task<Void, Never>?
        var recoveryTask: Task<Void, Never>?
        /// When a check is queued, an explicit request owns its deadline.
        var recoveryAfterRequest = false
        /// A turn the list can centre once more if reflow leaves it blank.
        var retryableCursor: String?
        /// A new turn request still awaits its first nonempty visibility report.
        var checkingCursor = false
        /// A keyboard selection the lazy stack lost during this resize.
        private var resizingCursor: String?
        /// A following resize tracks new messages until the reader takes over.
        private var resizingTail: BottomTarget?
        private var retriedTail = false
        private var retriedLine = false
        var remeasured = false
        weak var tailView: NSView?
        var measuredTarget: BottomTarget?

        /// Visibility callbacks can retain IDs from a previous width. At
        /// settlement, prefer the actual last row's intersection with its clip.
        @MainActor private func visible(_ target: BottomTarget?) -> Bool? {
            guard let target, measuredTarget == target else { return nil }
            guard let tailView, tailView.window != nil else { return false }
            // The hosting view can report the entire clip in local
            // coordinates, including regions outside the marker's bounds.
            let clip = tailView.visibleRect
            return !clip.isInfinite && !tailView.isHiddenOrHasHiddenAncestor && tailView.bounds.intersects(clip)
        }

        func cancelCursor() {
            retryableCursor = nil
            checkingCursor = false
            resizingCursor = nil
        }

        func cancelMoves() {
            cancelCursor()
            resizingTail = nil
            cancelSettling()
        }

        private func cancelSettling() {
            awayScrolls += 1
            settleTask?.cancel()
            settleTask = nil
            recoveryTask?.cancel()
            recoveryTask = nil
            settling = false
        }

        /// A reversal can start while a previous resize is still settling.
        /// Invalidate its queued moves without relinquishing a keyboard selection.
        func beginResize(following target: BottomTarget?) {
            cancelSettling()
            resizingTail = target
            retriedTail = false
            retriedLine = false
            remeasured = false
        }

        func takesTailRetry(_ target: BottomTarget?) -> Bool {
            guard !retriedTail, let target, target == resizingTail, target == bottomTarget,
                  case .row(let id) = target, let shownRows, !shownRows.isEmpty,
                  !shownRows.contains(id) else { return false }
            retriedTail = true
            return true
        }

        func finishesTailResize(on target: BottomTarget?) -> Bool {
            defer { resizingTail = nil }
            return target != nil && target == resizingTail
        }

        /// A line can wrap below the viewport even with its row still visible.
        /// Only a small gap beyond the bottom padding merits an edge adjustment.
        @MainActor func takesLineRetry(at distance: CGFloat) -> Bool {
            guard !retriedLine, !settling, let resizingTail, resizingTail == bottomTarget,
                  distance > Metrics.sm + 1,
                  case .row(let id) = resizingTail, shownRows?.contains(id) == true else { return false }
            guard TailFollower.isNearBottom(distanceFromBottom: distance)
                    || (distance < (metrics?.containerHeight ?? 0) && visible(resizingTail) == true) else { return false }
            retriedLine = true
            return true
        }

        /// An estimated zero gap can still leave the requested row far out of view.
        @MainActor var targetOutOfView: Bool {
            if let visible = visible(bottomTarget) { return !visible }
            return switch bottomTarget {
            case .row(let id): shownRows?.contains(id) == false
            case .pending(let id): shownPending?.contains(id) == false
            case nil: false
            }
        }

        /// A row anchor lands flush with the text, losing the bottom
        /// padding. Use it only to recover a missing target.
        @MainActor var tailMoveAfterResize: BottomMove? {
            if targetOutOfView { return .row }
            return abs(distanceFromBottom) <= 1 ? nil : .edge
        }

        /// A queued recovery belongs to the old target. A move already settling
        /// would also run its old view's visibility check on completion.
        func targetChanged(to target: BottomTarget?) {
            guard target != bottomTarget else { return }
            // Cancel work for the old ID. A new row or pending chip replaces
            // the target only if this resize still owns the previous one.
            if resizingTail == bottomTarget, resizingTail != nil {
                resizingTail = target
            }
            cancelCursor()
            cancelSettling()
            bottomTarget = target
            remeasured = false
            recoveries = Seen.recoveryBudget
        }

        /// Counts the scrolls away from the bottom (the turn cursor's, the user's): a second
        /// move goes only when none came after the move that asked for it.
        var awayScrolls = 0
        /// The rows and pending messages SwiftUI reports in view
        /// (`onScrollTargetVisibilityChange`); nil until it first reports them.
        var shownRows: [String]?
        var shownPending: [UUID]?
        /// How many more times the list may go back to its newest row on finding it out of
        /// view (`checkShown`); refilled once it is in view.
        var recoveries = Seen.recoveryBudget
        static let recoveryBudget = 3

        /// The list sits at its bottom (as far as its geometry says), yet `target`, its newest
        /// row or the message pending under it, is not in view: SwiftUI reported nothing in
        /// view yet, or reported other rows. An empty report alone does not count: SwiftUI
        /// sends one in passing while a panel moves, and may not send the next. A list with
        /// nothing in it has no bottom to miss.
        @MainActor func misses(_ target: BottomTarget?) -> Bool {
            guard let target else { return false }
            // A clip-view scroll can move into history without changing
            // SwiftUI's phase. The missing tail is then expected.
            if let metrics, !TailFollower.isNearBottom(distanceFromBottom: metrics.distanceFromBottom) { return false }
            if let visible = visible(target) { return !visible }
            guard shownRows != nil || shownPending != nil else { return true }
            let rows = shownRows ?? []
            let pending = shownPending ?? []
            switch target {
            case .row(let id): return !rows.contains(id) && !(rows.isEmpty && pending.isEmpty)
            case .pending(let id): return !pending.contains(id) && !(rows.isEmpty && pending.isEmpty)
            }
        }

        /// The list still misses `target` with no scroll since `away` and no move under way,
        /// and may go back to it once more: takes one recovery.
        @MainActor func takesRecovery(missing target: BottomTarget?, away: Int, afterRequest: Bool = false) -> Bool {
            guard awayScrolls == away, !settling, recoveries > 0 else { return false }
            // An explicit seek or resize can strand a detached tail well
            // outside the follow distance. Only an empty viewport qualifies.
            let blank = afterRequest && target == bottomTarget && shownRows?.isEmpty == true
                && shownPending?.isEmpty != false && visible(target) == false
            guard blank || misses(target) else { return false }
            recoveries -= 1
            corrections = Seen.correctionBudget
            return true
        }

        /// The request belongs to this turn until the user scrolls or navigates away.
        private func ownsCursor(_ id: String, from position: ScrollPosition) -> Bool {
            retryableCursor == id && !position.isPositionedByUser && position.viewID(type: String.self) == id
        }

        /// Retry only the original cursor request, once, on an empty viewport.
        func takesCursorRetry(_ id: String, from position: ScrollPosition) -> Bool {
            guard shownRows?.isEmpty == true, ownsCursor(id, from: position) else { return false }
            cancelCursor()
            return true
        }

        @MainActor func retryBlankCursor(_ id: String, position: Binding<ScrollPosition>) {
            guard takesCursorRetry(id, from: position.wrappedValue) else { return }
            // Same vertical centre, distinct from the original .center request.
            position.wrappedValue.scrollTo(id: id, anchor: .leading)
        }

        /// A large change in line count can put other rows in the viewport while
        /// SwiftUI still names the selected turn. Retry once per resize, ignoring
        /// empty reports between layouts and leaving a new key's checks alone.
        func takesResizeRetry(_ id: String, from position: ScrollPosition) -> Bool {
            guard resizingCursor == nil, !checkingCursor, let shownRows, !shownRows.isEmpty,
                  !shownRows.contains(id), ownsCursor(id, from: position) else { return false }
            resizingCursor = id
            return true
        }

        /// If a retry was needed, restore the requested centre once at the final width.
        func finishesResize(on id: String?, from position: ScrollPosition) -> Bool {
            defer { resizingCursor = nil }
            guard let id, resizingCursor == id else { return false }
            return ownsCursor(id, from: position)
        }

        /// When stepping through history, the lazy stack can centre a different
        /// row. Leave transitions at the bottom to the existing tail logic.
        func requestCursor(_ id: String) {
            retryableCursor = id
            checkingCursor = !TailFollower.isNearBottom(distanceFromBottom: distanceFromBottom)
                && shownRows?.contains(id) != true
        }

        /// Only the first nonempty report may schedule a correction. The blank
        /// recovery stays available if a later reflow leaves the viewport empty.
        func takesCursorCheck(_ id: String) -> Bool {
            guard checkingCursor, retryableCursor == id, let shownRows, !shownRows.isEmpty else { return false }
            checkingCursor = false
            return !shownRows.contains(id)
        }

        /// Discard a queued check after a scroll, another key, or detaching the page.
        func stillMissesCursor(_ id: String, away: Int, from position: ScrollPosition) -> Bool {
            awayScrolls == away && ownsCursor(id, from: position) && shownRows?.contains(id) == false
        }

        /// Let the current layout finish measuring the newly built rows before
        /// requesting the same vertical centre with a distinct horizontal anchor.
        @MainActor @discardableResult
        func checkCursorAfterLayout(_ id: String, position: Binding<ScrollPosition>) -> Task<Void, Never>? {
            guard takesCursorCheck(id) else { return nil }
            let away = awayScrolls
            return Task { @MainActor in
                if self.stillMissesCursor(id, away: away, from: position.wrappedValue) {
                    position.wrappedValue.scrollTo(id: id, anchor: .trailing)
                }
            }
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.conversationResizing) private var isResizing
    @Environment(\.renderProbe) private var probe

    var body: some View {
        let _ = probe?.note(.conversationList)
        SizingProbe(probe: probe) { list }
    }

    /// The rows with the `!` runs among them: what the list draws, scrolls to and follows.
    var entries: [ConversationEntry] {
        ConversationEntry.merge(rows, shellActions == nil ? [] : shellRuns)
    }

    private var list: some View {
        let entries = entries
        let tail = Self.bottomTarget(entries: entries, pending: pending, localIds: localIds)
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
                if hasEarlier {
                    showEarlier
                }
                ForEach(entries) { item in
                    entry(item)
                        .background {
                            if tail == .row(item.id) {
                                TailMarker(seen: seen, target: .row(item.id))
                            }
                            if let sampler = probe?.conversation {
                                BenchmarkMarker(sampler: sampler, content: .row(item.id, seen))
                            }
                        }
                }
                ForEach(Self.unechoed(pending, localIds: localIds)) { chip in
                    PendingInputBubble(chip: chip, agentName: agentName, actions: pendingActions)
                        .background {
                            if tail == .pending(chip.id) {
                                TailMarker(seen: seen, target: .pending(chip.id))
                            }
                        }
                }
            }
            .scrollTargetLayout()
            .id(measurement)
            // Only rows arriving at the tail move; a reset or rows loaded above do not.
            .animation(
                TailFollowLogic.rowAnimation(from: seen.ends, to: entries, reduceMotion: reduceMotion), value: entries.last?.id)
            // Room above for a hovered bubble's copy button, and beside for the cursor.
            .padding(.vertical, Metrics.sm)
            .padding(.horizontal, Self.gutter)
            .frame(maxWidth: Self.maxContentWidth + 2 * Self.gutter)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(Self.sizeChangeAnchor(isFollowing: follow.isFollowing), for: .sizeChanges)
        .onScrollPhaseChange(phaseChanged)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: Self.shownThreshold, rowsShown)
        .onScrollTargetVisibilityChange(idType: UUID.self, threshold: Self.shownThreshold, pendingShown)
        .onScrollGeometryChange(for: ListMetrics.self, of: ListMetrics.init, action: geometryChanged)
        .onChange(of: watchID) {
            seen.cancelMoves()
            checkShown()
        }
        .onChange(of: TailFollowLogic.Ends(entries), initial: true, rowsChanged)
        .onChange(of: TailFollowLogic.tailKey(entries), followTail)
        .onChange(of: pending.map(\.id), followTail)
        .onChange(of: cursorId, cursorMoved)
        .onChange(of: follow.isFollowing, followingChanged)
        .onChange(of: isResizing, resizeChanged)
        .onAppear(perform: appeared)
        .onDisappear { seen.cancelMoves() }
        .overlay(alignment: .bottom) {
            if follow.follower.showsJumpToLatest {
                JumpToLatestDock(
                    pill: JumpToLatestPill(
                        unseenCount: follow.unseenCount, keys: follow.showsKeys ? TailFollowLogic.pillKeys : nil,
                        onJump: jumpToLatest))
                    .arrives(.jumpPill)
            }
        }
    }

    /// The newest row (or `!` run), or the message pending under it: where the bottom is.
    enum BottomTarget: Equatable {
        case row(String)
        case pending(UUID)

        /// Scrolls `position` to this row's `anchor`.
        func scroll(_ position: inout ScrollPosition, anchor: UnitPoint) {
            switch self {
            case .row(let id): position.scrollTo(id: id, anchor: anchor)
            case .pending(let id): position.scrollTo(id: id, anchor: anchor)
            }
        }
    }

    /// One passive marker, only on the current tail. Layout needs no model
    /// writes and recycling the row does not keep its view alive.
    private struct TailMarker: NSViewRepresentable {
        let seen: Seen
        let target: BottomTarget

        final class Marker: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> Marker { Marker() }

        func updateNSView(_ view: Marker, context: Context) {
            seen.tailView = view
            seen.measuredTarget = target
        }
    }

    static func bottomTarget(entries: [ConversationEntry], pending: [PendingChip], localIds: Set<String>) -> BottomTarget? {
        if let chip = unechoed(pending, localIds: localIds).last {
            return .pending(chip.id)
        }
        return entries.last.map { .row($0.id) }
    }

    /// Visibility reports arrive as the user scrolls. Without shell runs or
    /// pending chips, looking up the target needs only the last row.
    private var target: BottomTarget? {
        if shellRuns.isEmpty && pending.isEmpty { return rows.last.map { .row($0.id) } }
        return Self.bottomTarget(entries: entries, pending: pending, localIds: localIds)
    }

    private func resizeChanged() {
        let byUser = TailFollowLogic.isUserDriven(phase)
        if isResizing {
            seen.beginResize(following: !byUser && follow.isFollowing && cursorId == nil ? target : nil)
            return
        }
        finishResize(byUser: byUser)
    }

    func finishResize(byUser: Bool) {
        let recenter = seen.finishesResize(on: cursorId, from: position)
        let restoreTail = seen.finishesTailResize(on: target)
        guard !byUser else { return }
        if let cursorId {
            guard recenter || seen.stillMissesCursor(cursorId, away: seen.awayScrolls, from: position) else { return }
            withAnimation(nil) { position.scrollTo(id: cursorId, anchor: UnitPoint(x: 0.75, y: 0.5)) }
        } else if restoreTail, follow.isFollowing {
            seen.corrections = Seen.correctionBudget
            if let move = seen.tailMoveAfterResize {
                withAnimation(nil) { moveToBottom(first: move) }
            } else {
                checkShown(afterRequest: true)
            }
        }
    }

    /// Down to the newest row, for something that asks for it (a row at the tail, a send,
    /// End, the pill, the cursor cleared, a resize ended): the list may then correct it
    /// `Seen.correctionBudget` times on its own.
    func scrollToBottom() {
        seen.corrections = Seen.correctionBudget
        seen.remeasured = false
        moveToBottom()
    }

    /// The bottom again, while the list still may (`Seen.corrections`).
    func correctBottom() {
        guard seen.corrections > 0 else { return }
        seen.corrections -= 1
        moveToBottom(requested: false)
    }

    /// How the list goes to its bottom: to the newest row, found where it is, or to the
    /// bottom edge, where SwiftUI's estimate of the content's height puts it.
    enum BottomMove: Equatable {
        case row, edge
    }

    /// The first move to the bottom: to the newest row from a viewport or more away, where
    /// the edge is only an estimate; else to the edge, which ends under the row's padding.
    static func firstMove(from metrics: ListMetrics?) -> BottomMove {
        metrics.map(TailFollowLogic.isFarOff) == true ? .row : .edge
    }

    /// The next move while the list settles, or nil when it has: to the row while still a
    /// viewport away, to the edge while short of it or while the content's height changed
    /// since the last move (an estimate SwiftUI corrected under the list).
    static func settlingMove(at metrics: ListMetrics?, movedAtHeight: CGFloat?) -> BottomMove? {
        guard let metrics else { return nil }
        if TailFollowLogic.isFarOff(metrics) {
            return .row
        }
        if metrics.distanceFromBottom >= 1 || movedAtHeight != metrics.contentHeight {
            return .edge
        }
        return nil
    }

    /// Goes to the bottom, then keeps going while the list settles: up to `settlePasses`
    /// more moves, `settleDelay` apart (`settlingMove`). Scrolling to what SwiftUI has not
    /// built lands where its estimate puts it; building the rows there corrects the
    /// estimate, and the next move lands nearer.
    private func moveToBottom(first: BottomMove? = nil, requested: Bool = true) {
        seen.targetChanged(to: target)
        Self.move(first ?? Self.firstMove(from: seen.metrics), seen: seen, position: $position)
        guard !seen.settling else { return }
        seen.settling = true
        let away = seen.awayScrolls
        seen.settleTask = Task { @MainActor [seen, position = $position] in
            for pass in 1...Self.settlePasses {
                // A cancellation can land after the timer fires, before the
                // main actor resumes this task. Leave the new task untouched.
                guard (try? await Task.sleep(for: Self.settleDelay)) != nil,
                      !Task.isCancelled, seen.awayScrolls == away else { return }
                let next: BottomMove
                if pass == 1, seen.targetOutOfView, seen.shownRows?.isEmpty == true {
                    // A detached lazy row can keep resolving to the same
                    // stale estimate. Break that attachment before retrying.
                    next = .edge
                } else if pass == Self.settlePasses, !seen.remeasured, seen.targetOutOfView,
                          seen.shownRows?.isEmpty == true, seen.measuredTarget == seen.bottomTarget,
                          seen.bottomTarget != nil {
                    // Both a row seek and an edge seek failed. Discard only
                    // the lazy stack's stale estimates, once for this request.
                    seen.remeasured = true
                    withAnimation(nil) { measurement += 1 }
                    next = .row
                } else if pass == Self.settlePasses, abs(seen.distanceFromBottom - Metrics.sm) <= 1 {
                    // A row anchor stops just above the bottom padding, even
                    // when the visibility callback still reports no rows.
                    next = .edge
                } else if seen.targetOutOfView {
                    next = .row
                } else if let move = Self.settlingMove(at: seen.metrics, movedAtHeight: seen.movedAtHeight) {
                    next = move
                } else {
                    break
                }
                Self.move(next, seen: seen, position: position)
            }
            seen.settleTask = nil
            seen.settling = false
            checkShown(afterRequest: requested)
        }
    }

    /// A row counts as shown with this share of it in view: any part of a reply taller than
    /// the viewport.
    static let shownThreshold = 0.001
    /// How long the newest row may be out of view while following before the list goes back
    /// to it: a jump or an arriving row passes through that for a frame or two.
    static let blankDelay: Duration = .milliseconds(64)

    /// What SwiftUI reports in view changed (`onScrollTargetVisibilityChange`).
    func rowsShown(_ ids: [String]) {
        seen.shownRows = ids
        if isResizing, follow.isFollowing, cursorId == nil, !TailFollowLogic.isUserDriven(phase),
           seen.takesTailRetry(target) {
            withAnimation(nil) { Self.move(.row, seen: seen, position: $position) }
        }
        if let cursorId, isResizing, !TailFollowLogic.isUserDriven(phase),
           seen.takesResizeRetry(cursorId, from: position) {
            // Same vertical centre, distinct from the original and the keyboard retries.
            withAnimation(nil) { position.scrollTo(id: cursorId, anchor: UnitPoint(x: 0.25, y: 0.5)) }
        }
        if let cursorId, !TailFollowLogic.isUserDriven(phase) {
            seen.checkCursorAfterLayout(cursorId, position: $position)
        }
        checkShown()
    }

    func pendingShown(_ ids: [UUID]) {
        seen.shownPending = ids
        checkShown()
    }

    /// BUG3: SwiftUI can hold a following list at the bottom of an estimate past every row
    /// it built, while it reports the list at its bottom, so no geometry change says so. What
    /// it reports in view does: the newest row (or the message pending under it) is not
    /// among the rows in view, often none is. Still so after `blankDelay`, with no scroll by
    /// the user and no move since, a following list goes to its newest row by the row, which
    /// builds and measures it, then settles at the edge (`moveToBottom`). At most
    /// `recoveryBudget` times until the newest row shows again. Checked on opening, when
    /// what is in view changes, and after each move to the bottom settles; never while a
    /// resize is in progress or the turn cursor holds a row.
    func checkShown(afterRequest: Bool = false) {
        let target = target
        seen.targetChanged(to: target)
        // Row and chip callbacks update the inputs to the same delayed check.
        // Replacing it with a passive check would lose the blank-viewport retry.
        if !afterRequest, seen.recoveryTask != nil, seen.recoveryAfterRequest {
            if !seen.targetOutOfView { seen.recoveries = Seen.recoveryBudget }
            return
        }
        seen.recoveryTask?.cancel()
        seen.recoveryTask = nil
        guard afterRequest || seen.misses(target) else {
            seen.recoveries = Seen.recoveryBudget
            return
        }
        guard follow.isFollowing, cursorId == nil, !isResizing,
              !TailFollowLogic.isUserDriven(phase), !seen.settling else { return }
        let away = seen.awayScrolls
        seen.recoveryAfterRequest = afterRequest
        seen.recoveryTask = Task { @MainActor [seen] in
            guard (try? await Task.sleep(for: Self.blankDelay)) != nil, !Task.isCancelled else { return }
            seen.recoveryTask = nil
            if seen.takesRecovery(missing: target, away: away, afterRequest: afterRequest) {
                moveToBottom(first: .row, requested: afterRequest)
            }
        }
    }

    /// One move to the bottom. Each asks for a position of its own (`bottomAnchor`): SwiftUI
    /// ignores a position equal to the one it holds.
    static func move(_ move: BottomMove, seen: Seen, position: Binding<ScrollPosition>) {
        seen.bottomMoves += 1
        seen.movedAtHeight = seen.metrics?.contentHeight
        switch (move, seen.bottomTarget) {
        case (.row, let target?):
            target.scroll(&position.wrappedValue, anchor: bottomAnchor(seen.bottomMoves))
        case (.row, nil), (.edge, _):
            position.wrappedValue.scrollTo(y: edgeOffset(seen.bottomMoves))
        }
    }

    /// Past any content: SwiftUI stops at the bottom edge. One of its own for each move.
    static func edgeOffset(_ move: Int) -> CGFloat {
        edgeBeyond + CGFloat(move % anchorSteps)
    }

    static let edgeBeyond: CGFloat = 100_000_000

    /// Two frames, between the moves that follow a move to the bottom.
    static let settleDelay: Duration = .milliseconds(32)
    /// How many moves follow a move to the bottom: each lands nearer, as the rows it builds
    /// correct SwiftUI's estimate.
    static let settlePasses = 3

    /// The row's bottom edge, at a point along it of its own for each move. The list
    /// scrolls only vertically, so every one lands at the same place; but SwiftUI ignores a
    /// position equal to the one it holds, and the bottom must be reached again once it has
    /// corrected its estimates, even by two moves in one update.
    static func bottomAnchor(_ move: Int) -> UnitPoint {
        UnitPoint(x: CGFloat(move % anchorSteps) / CGFloat(anchorSteps), y: 1)
    }

    /// How many points along the edge `bottomAnchor` takes in turn.
    static let anchorSteps = 64

    /// Where the list holds on when its content changes size: the bottom while following,
    /// nothing otherwise. A reading user's row is held by the row-named `ScrollPosition`,
    /// which wins over this anchor.
    static func sizeChangeAnchor(isFollowing: Bool) -> UnitPoint? {
        isFollowing ? .bottom : nil
    }

    func row(_ row: TimelineRow) -> TimelineRowView {
        TimelineRowView(
            row: row, agentName: agentName, attachments: attachments, expansion: expansion, onToggleStrip: onToggleStrip,
            userRowActions: localIds.contains(row.id) ? nil : userRowActions, author: authors[row.id])
    }

    /// The row as drawn: an echo still pending is drawn as its pending bubble.
    @ViewBuilder func content(_ row: TimelineRow) -> some View {
        if let chip = Self.echoChip(of: row, in: pending, localIds: localIds) {
            PendingInputBubble(chip: chip, agentName: agentName, actions: pendingActions)
        } else {
            self.row(row).equatable()
        }
    }

    /// The pending chip whose echo `row` is; a row the host sent is never drawn as one.
    static func echoChip(of row: TimelineRow, in pending: [PendingChip], localIds: Set<String>) -> PendingChip? {
        guard case .user(let id, _, _) = row, localIds.contains(id) else { return nil }
        return pending.first { $0.input.itemId == id }
    }

    /// The chips with no echo (their conversation is not held, or the echo went).
    static func unechoed(_ pending: [PendingChip], localIds: Set<String>) -> [PendingChip] {
        pending.filter { !localIds.contains($0.input.itemId) }
    }

    /// One entry as drawn: a row, or a `!` run's card.
    @ViewBuilder func entry(_ entry: ConversationEntry) -> some View {
        switch entry {
        case .row(let row):
            markedRow(row)
        case .shell(let run):
            if let shellActions {
                ShellRunRow(run: run, actions: shellActions)
                    .equatable()
                    .transition(Interaction.rowTransition(reduceMotion: reduceMotion))
            }
        }
    }

    /// The row, with the turn cursor's accent hairline on its leading edge.
    func markedRow(_ row: TimelineRow) -> some View {
        VStack(alignment: .leading, spacing: Metrics.sm) {
            content(row)
            if let rewind, rewind.request.itemId == row.id {
                RewindConfirmBar(request: rewind.request, onConfirm: rewind.confirm, onCancel: rewind.cancel)
            }
        }
        .transition(Interaction.rowTransition(reduceMotion: reduceMotion))
        .overlay(alignment: .leading) {
            if row.id == cursorId {
                Capsule()
                    .fill(Palette.accent)
                    .frame(width: 2)
                    .offset(x: -Self.gutter + 1)
                    .accessibilityHidden(true)
            }
        }
    }

    /// The cursor moved: centre its row, or back to the newest row when it was cleared.
    func cursorMoved() {
        if let cursorId {
            seen.cancelMoves()
            seen.requestCursor(cursorId)
            position.scrollTo(id: cursorId, anchor: .center)
        } else {
            seen.cancelCursor()
            scrollToBottom()
        }
    }

    private var showEarlier: some View {
        Button(action: onShowEarlier) {
            PillLabel(title: "Show earlier", symbol: "arrow.up", key: nil)
        }
        .buttonStyle(PillStyle(kind: .quiet))
        .frame(maxWidth: .infinity)
    }

    func phaseChanged(_ old: ScrollPhase, _ new: ScrollPhase) {
        if TailFollowLogic.isUserDriven(new) {
            seen.cancelMoves()
        }
        phase = new
    }

    /// A fresh list starts at its newest row (`defaultScrollAnchor`), and the follower
    /// agrees: a session left while reading history opens at the bottom with no stale pill.
    /// With the turn cursor on a row, the list goes back to that row instead, and still
    /// reads history.
    func appeared() {
        if cursorId != nil {
            cursorMoved()
        } else if !follow.isFollowing {
            follow.onJumpToLatest()
        }
        checkShown()
    }

    func rowsChanged(_ old: TailFollowLogic.Ends, _ new: TailFollowLogic.Ends) {
        seen.ends = new
    }

    /// The list's real follow-tail path: report crossing the follow line, and scroll as
    /// `TailFollower` says (`TailFollowLogic.react`).
    func geometryChanged(_ old: ListMetrics, _ new: ListMetrics) {
        probe?.noteScroll()
        seen.distanceFromBottom = new.distanceFromBottom
        seen.metrics = new
        let byUser = TailFollowLogic.isUserDriven(phase)
        let reaction = TailFollowLogic.react(old: old, new: new, follower: follow.follower, userScrolling: byUser)
        apply(reaction, byUser: byUser)
        if isResizing, !byUser, follow.isFollowing, cursorId == nil,
           seen.takesLineRetry(at: new.distanceFromBottom) {
            withAnimation(nil) { Self.move(.edge, seen: seen, position: $position) }
        }
    }

    func apply(_ reaction: ListReaction, byUser: Bool) {
        // Reflow can briefly put the estimated bottom at the cursor's row.
        // While the cursor holds a turn, only the user's scroll can rearm following.
        if let distance = reaction.report {
            if byUser || cursorId == nil {
                follow.onScroll(distance, byUser)
            } else if !isResizing, let cursorId, TailFollower.isNearBottom(distanceFromBottom: distance) {
                seen.retryBlankCursor(cursorId, position: $position)
            }
        }
        switch reaction.scroll {
        case .followToBottom where !isResizing && cursorId == nil:
            correctBottom()
        case .followToBottom:
            // The bottom anchor follows during reflow. A reader keeps their turn.
            break
        case .offsetWithoutAnimation, .none:
            // Rows above moved the offset with them in the same layout pass: the list's
            // `ScrollPosition` names a row, which stays where it is. Nothing animates.
            break
        }
    }

    /// Following again by a key (End, ⌘↓) or a send, not by the user's own scroll: back to
    /// the newest row, unless the list already sits within the follow line.
    func followingChanged(_ old: Bool, _ new: Bool) {
        if !new, cursorId == nil {
            seen.cancelMoves()
            return
        }
        if TailFollowLogic.scrollsOnRearm(isFollowing: new, phase: phase, distanceFromBottom: seen.distanceFromBottom) {
            scrollToBottom()
        }
    }

    /// New output arrived. A reader keeps their place.
    func followTail() {
        if follow.isFollowing, !TailFollowLogic.isUserDriven(phase), cursorId == nil {
            scrollToBottom()
        }
    }

    func jumpToLatest() {
        scrollToBottom()
        follow.onJumpToLatest()
    }
}

/// One row of the conversation.
///
/// Equal to another row view when everything it draws from is equal (`Face`). The two
/// callbacks are compared only by whether they are there: a list passes the same ones to
/// every row for as long as it shows a session.
struct TimelineRowView: View, Equatable {
    /// What the row draws from, as values. Only what this row uses: a strip's expansion
    /// for a tool row, the sent attachments for a user row.
    struct Face: Equatable, Sendable {
        let row: TimelineRow
        let agentName: String
        let attachments: [String: ComposerAttachment]
        let isExpanded: Bool
        let highlightsFailures: Bool
        let hasToggle: Bool
        let hasUserActions: Bool
        /// Who sent a user message the user did not type; nil for the user's own.
        var author: MessageAuthor?
    }

    let face: Face
    let onToggleStrip: ((String) -> Void)?
    let userRowActions: UserRowActions?

    var row: TimelineRow { face.row }
    var agentName: String { face.agentName }

    init(
        row: TimelineRow, agentName: String = "Claude", attachments: [String: ComposerAttachment] = [:],
        expansion: StripExpansion = .collapsed, onToggleStrip: ((String) -> Void)? = nil, userRowActions: UserRowActions? = nil,
        author: MessageAuthor? = nil
    ) {
        face = Self.face(
            row, agentName: agentName, attachments: attachments, expansion: expansion,
            hasToggle: onToggleStrip != nil, hasUserActions: userRowActions != nil, author: author)
        self.onToggleStrip = onToggleStrip
        self.userRowActions = userRowActions
    }

    static func face(
        _ row: TimelineRow, agentName: String, attachments: [String: ComposerAttachment], expansion: StripExpansion,
        hasToggle: Bool, hasUserActions: Bool, author: MessageAuthor? = nil
    ) -> Face {
        switch row {
        case .user:
            Face(
                row: row, agentName: agentName, attachments: attachments, isExpanded: false, highlightsFailures: false,
                hasToggle: false, hasUserActions: hasUserActions, author: author)
        case .tools(let id, _):
            Face(
                row: row, agentName: agentName, attachments: [:], isExpanded: expansion.isExpanded(id),
                highlightsFailures: !expansion.expandsByDefault, hasToggle: hasToggle, hasUserActions: false)
        case .assistant, .notice:
            Face(
                row: row, agentName: agentName, attachments: [:], isExpanded: false, highlightsFailures: false,
                hasToggle: false, hasUserActions: false)
        }
    }

    nonisolated static func == (lhs: TimelineRowView, rhs: TimelineRowView) -> Bool {
        lhs.face == rhs.face
    }

    @Environment(\.renderProbe) private var probe

    var body: some View {
        let _ = probe?.note(.timelineRow)
        switch row {
        case .user(let id, let at, let text):
            if let userRowActions {
                UserBubble(text: text, at: at, known: face.attachments, author: face.author)
                    .contextMenu { UserRowMenu(itemId: id, actions: userRowActions) }
            } else {
                UserBubble(text: text, at: at, known: face.attachments, author: face.author)
            }
        case .assistant(let id, let at, let text):
            VStack(alignment: .leading, spacing: Metrics.sm) {
                AssistantBubble(text: text, at: at, agentName: face.agentName, rowId: id)
                SettledMentions(text: text)
            }
        case .tools(_, let calls):
            if let call = calls.first, let question = call.question {
                QuestionExchangeView(call: call, question: question, agentName: face.agentName)
            } else {
                ToolStepsView(
                    calls: calls, isExpanded: face.isExpanded, highlightsFailures: face.highlightsFailures, onToggle: toggle)
            }
        case .notice(_, let at, let text):
            NoticeRow(text: text, at: at)
        }
    }

    /// The strip's line was clicked.
    func toggle() {
        onToggleStrip?(row.id)
    }
}

/// The artifact chips under a reply, for its text once it has held still: while the reply
/// streams, the chips stay those of the last text that rested for `delay`, so the mentions
/// are not searched again on every update. The first text is shown at once.
struct SettledMentions: View {
    static let defaultDelay: Duration = .milliseconds(300)

    let text: String
    var delay = SettledMentions.defaultDelay
    @State private var settled: String

    init(text: String, delay: Duration = SettledMentions.defaultDelay) {
        self.text = text
        self.delay = delay
        _settled = State(initialValue: text)
    }

    var body: some View {
        MentionedArtifactChips(text: settled)
            .task(id: text, settle)
    }

    @Sendable func settle() async {
        if let text = await Self.rested(text, for: delay) {
            settled = text
        }
    }

    /// `text` after `delay`, or nil when the wait was cancelled (newer text came).
    nonisolated static func rested(_ text: String, for delay: Duration) async -> String? {
        (try? await Task.sleep(for: delay)) == nil ? nil : text
    }
}


/// What a user message's menu does, each with the message's item id.
struct UserRowActions {
    let rewindFiles: (String) -> Void
    let fork: (String) -> Void
    let rewindConversation: (String) -> Void
}

/// A user message's menu: Rewind files to here (a dry run first), Fork from here, and
/// Rewind conversation to here.
struct UserRowMenu: View {
    static let rewindFilesTitle = "Rewind files to here"
    static let forkTitle = "Fork from here"
    static let rewindConversationTitle = "Rewind conversation to here"

    let itemId: String
    let actions: UserRowActions

    var body: some View {
        Button(Self.rewindFilesTitle, systemImage: "clock.arrow.circlepath", action: rewindFiles)
        Button(Self.forkTitle, systemImage: "arrow.triangle.branch", action: fork)
        Button(Self.rewindConversationTitle, systemImage: "arrow.uturn.backward", action: rewindConversation)
    }

    func rewindFiles() {
        actions.rewindFiles(itemId)
    }

    func fork() {
        actions.fork(itemId)
    }

    func rewindConversation() {
        actions.rewindConversation(itemId)
    }
}

/// A rewind's question and its answers, for the list to draw under its message.
struct RewindBar {
    let request: RewindRequest
    let confirm: () -> Void
    let cancel: () -> Void
}
