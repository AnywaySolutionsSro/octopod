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
///   the list never scrolls itself while not following.
/// - While a side panel moves (`conversationWidthChange`, `PanelMotion`), the rows hold one
///   width (`HeldWidth`): the narrower of the list's width when the move began and its end
///   width. The list's frame changes on each frame; its rows are measured once at most
///   during the move (on the first frame, when it narrows), so none is ever cut.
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
    /// The user messages someone else sent (`TimelineStore.authors`): their bubbles say who.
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
    @State private var seen = Seen()

    /// The rows' ends as last drawn and the last distance from the bottom. A reference, so
    /// writing it on every geometry change never redraws the list.
    final class Seen {
        var ends: TailFollowLogic.Ends?
        var distanceFromBottom: CGFloat = 0
        /// The list's width as last laid out.
        var width: CGFloat = 0
        /// The list's width when the panel's move began.
        var start: CGFloat?
        /// Whether the move that began the hold narrowed the list.
        var startsNarrowing = false
        /// The width the rows hold while the panel moves.
        var held: CGFloat?
        /// The row the last move to the bottom went to.
        var bottomTarget: BottomTarget?
        /// Counts the moves to the bottom, for each one's own anchor (`bottomAnchor`).
        var bottomMoves = 0
        /// How many more times the list may go to its bottom on its own (`correctBottom`).
        /// Refilled by a move something asked for and by a change of width, so the list never
        /// chases an estimate that keeps changing.
        var corrections = Seen.correctionBudget
        static let correctionBudget = 3
        /// The list's geometry as last reported, and the content's height at the last move to
        /// the bottom.
        var metrics: ListMetrics?
        var movedAtHeight: CGFloat?
        /// Moves to the bottom are following one another (`moveToBottom`).
        var settling = false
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
        func misses(_ target: BottomTarget?) -> Bool {
            guard let target, metrics.map({ TailFollower.isNearBottom(distanceFromBottom: $0.distanceFromBottom) }) ?? true
            else { return false }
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
        func takesRecovery(missing target: BottomTarget?, away: Int) -> Bool {
            guard misses(target), awayScrolls == away, !settling, recoveries > 0 else { return false }
            recoveries -= 1
            corrections = Seen.correctionBudget
            return true
        }

        /// The rows' width while a panel moves and the list's width changes by `change`: the
        /// narrower of the start width and the end width, and never wider than it was
        /// during this hold. A change against the first one's direction is a reversal back
        /// to where the hold began, so its end width is the start width. At rest, none: the
        /// rows fill the list. (`HeldWidth` also never lays them out wider than offered.)
        func heldWidth(change: CGFloat?) -> CGFloat? {
            guard let change else {
                start = nil
                held = nil
                return nil
            }
            if start == nil, width > 0 {
                start = width
                startsNarrowing = change < 0
            }
            guard let start else { return nil }
            let reversed = (change < 0) != startsNarrowing
            let target = reversed ? start : start + min(0, change)
            held = min(held ?? target, target)
            return held
        }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.conversationWidthChange) private var widthChange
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
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
                if hasEarlier {
                    showEarlier
                }
                ForEach(entries, content: entry)
                ForEach(Self.unechoed(pending, localIds: localIds)) { chip in
                    PendingInputBubble(chip: chip, agentName: agentName, actions: pendingActions)
                }
            }
            .scrollTargetLayout()
            // Only rows arriving at the tail move; a reset or rows loaded above do not.
            .animation(
                TailFollowLogic.rowAnimation(from: seen.ends, to: entries, reduceMotion: reduceMotion), value: entries.last?.id)
            // Room above for a hovered bubble's copy button, and beside for the cursor.
            .padding(.vertical, Metrics.sm)
            .padding(.horizontal, Self.gutter)
            .frame(maxWidth: Self.maxContentWidth + 2 * Self.gutter)
            .frame(maxWidth: .infinity)
            .modifier(HoldsWidth(width: seen.heldWidth(change: widthChange)))
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width, action: widthChanged)
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(Self.sizeChangeAnchor(isFollowing: follow.isFollowing), for: .sizeChanges)
        .onScrollPhaseChange(phaseChanged)
        .onScrollTargetVisibilityChange(idType: String.self, threshold: Self.shownThreshold, rowsShown)
        .onScrollTargetVisibilityChange(idType: UUID.self, threshold: Self.shownThreshold, pendingShown)
        .onScrollGeometryChange(for: ListMetrics.self, of: ListMetrics.init, action: geometryChanged)
        .onChange(of: TailFollowLogic.Ends(entries), initial: true, rowsChanged)
        .onChange(of: TailFollowLogic.tailKey(entries), followTail)
        .onChange(of: pending.map(\.id), followTail)
        .onChange(of: cursorId, cursorMoved)
        .onChange(of: follow.isFollowing, followingChanged)
        .onChange(of: widthChange == nil, panelSettled)
        .onAppear(perform: appeared)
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

    static func bottomTarget(entries: [ConversationEntry], pending: [PendingChip], localIds: Set<String>) -> BottomTarget? {
        if let chip = unechoed(pending, localIds: localIds).last {
            return .pending(chip.id)
        }
        return entries.last.map { .row($0.id) }
    }

    /// Down to the newest row, for something that asks for it (a row at the tail, a send,
    /// End, the pill, the cursor cleared, a panel settled): the list may then correct it
    /// `Seen.correctionBudget` times on its own.
    func scrollToBottom() {
        seen.corrections = Seen.correctionBudget
        moveToBottom()
    }

    /// The bottom again, while the list still may (`Seen.corrections`).
    func correctBottom() {
        guard seen.corrections > 0 else { return }
        seen.corrections -= 1
        moveToBottom()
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
    private func moveToBottom(first: BottomMove? = nil) {
        seen.bottomTarget = Self.bottomTarget(entries: entries, pending: pending, localIds: localIds)
        Self.move(first ?? Self.firstMove(from: seen.metrics), seen: seen, position: $position)
        guard !seen.settling else { return }
        seen.settling = true
        let away = seen.awayScrolls
        Task { @MainActor [seen, position = $position] in
            for _ in 0..<Self.settlePasses {
                try? await Task.sleep(for: Self.settleDelay)
                guard seen.awayScrolls == away,
                      let next = Self.settlingMove(at: seen.metrics, movedAtHeight: seen.movedAtHeight) else { break }
                Self.move(next, seen: seen, position: position)
            }
            seen.settling = false
            checkShown()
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
    /// panel moves or the turn cursor holds a row.
    func checkShown() {
        let target = Self.bottomTarget(entries: entries, pending: pending, localIds: localIds)
        guard seen.misses(target) else {
            seen.recoveries = Seen.recoveryBudget
            return
        }
        guard follow.isFollowing, cursorId == nil, widthChange == nil else { return }
        let away = seen.awayScrolls
        Task { @MainActor [seen] in
            try? await Task.sleep(for: Self.blankDelay)
            if seen.takesRecovery(missing: target, away: away) {
                moveToBottom(first: .row)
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
            seen.awayScrolls += 1
            position.scrollTo(id: cursorId, anchor: .center)
        } else {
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

    /// The list's width, for the next hold (`Seen.heldWidth`).
    func widthChanged(_ width: CGFloat) {
        seen.width = width
        seen.corrections = Seen.correctionBudget
    }

    func phaseChanged(_ old: ScrollPhase, _ new: ScrollPhase) {
        if TailFollowLogic.isUserDriven(new) {
            seen.awayScrolls += 1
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
        apply(TailFollowLogic.react(
            old: old, new: new, follower: follow.follower, userScrolling: TailFollowLogic.isUserDriven(phase)))
    }

    func apply(_ reaction: ListReaction) {
        if let distance = reaction.report {
            follow.onScroll(distance, TailFollowLogic.isUserDriven(phase))
        }
        switch reaction.scroll {
        case .followToBottom where widthChange == nil && cursorId == nil:
            correctBottom()
        case .followToBottom:
            // A panel is moving: the rows hold their width and the list its place, and the
            // list goes to its bottom once the move settles (`panelSettled`). Or the turn
            // cursor holds the list on its row.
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
        if TailFollowLogic.scrollsOnRearm(isFollowing: new, phase: phase, distanceFromBottom: seen.distanceFromBottom) {
            scrollToBottom()
        }
    }

    /// A side panel's move settled and the rows take the list's width again: a following
    /// list goes to its newest row, wherever SwiftUI's new estimate puts it.
    func panelSettled(_ old: Bool, _ settled: Bool) {
        if settled {
            followTail()
        }
    }

    /// A row arrived or the last strip grew: stay at the bottom while following.
    func followTail() {
        if follow.isFollowing {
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
