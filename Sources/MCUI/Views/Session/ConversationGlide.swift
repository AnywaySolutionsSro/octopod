import SwiftUI

/// The conversation while a side panel moves (RSZ1): the main sidebar's slot, the sessions
/// list or the inspector's column. Its text is laid out once per move, after the move, and
/// never on a frame of it.
///
/// When a move starts (`conversationWidthChange` turns non-nil), the list keeps the frame it
/// had (`GlideHold.frozenWidth`), pinned to the session's edge that does not move: the
/// trailing edge while the sidebar's slot or the sessions list moves, the leading one while
/// the inspector's column does. The session's moving edge reveals canvas beside it or covers
/// it (`GlideClip`), so the text stays put on screen. The list's scroll view is never
/// resized on a frame of the move: no row is measured, laid out or built again, and its scroll
/// place does not move. When the move settles, the list takes the session's width once and
/// its text reflows there; its row-named scroll position keeps the reading row, and a list
/// that follows its tail stays at the bottom.
///
/// The list itself sees no move: it gets `conversationWidthChange` nil, so its own hold
/// (`HoldsWidth`) stays off and the tail-follow logic sees one change of width, at the end.
/// Streamed text lands in the list during the move as at rest. Under Reduce Motion, or for a
/// resize across the inspector's threshold, the panel switches in one update and the change
/// is never seen.
struct ConversationGlide: ViewModifier {
    /// The session's trailing edge moves (the inspector's column); otherwise its leading one.
    let trailingMoves: Bool
    @Environment(\.conversationWidthChange) private var change
    @Environment(\.windowLiveResize) private var liveResize
    @State private var hold = GlideHold()

    func body(content: Content) -> some View {
        let width = hold.frozenWidth(isMoving: change != nil || liveResize)
        GlideFrame(width: width, pinsTrailing: Self.pinsTrailing(panelMoves: change != nil, trailingMoves: trailingMoves)) {
            content
                .environment(\.conversationWidthChange, nil)
        }
        // Cut to the session's edges while it moves only: at rest the turn cursor's hairline
        // sits just outside the list's leading edge.
        .clipShape(GlideClip(isClipping: width != nil))
        .onGeometryChange(for: CGFloat.self, of: \.size.width, action: hold.resized)
    }

    /// The list stays on the session's trailing edge while the sidebar's slot or the sessions
    /// list moves; on its leading edge while the inspector's column moves or the window's
    /// edge is dragged (the session's trailing edge moves with the window's).
    static func pinsTrailing(panelMoves: Bool, trailingMoves: Bool) -> Bool {
        panelMoves && !trailingMoves
    }
}

/// The conversation's width, read without drawing it again: a reference, so writing the
/// width on every frame of a move never redraws the conversation.
@MainActor
final class GlideHold {
    /// The conversation's width as last laid out.
    private(set) var width: CGFloat = 0
    /// Its width when the current move began.
    private(set) var start: CGFloat?

    nonisolated init() {}

    func resized(_ width: CGFloat) {
        self.width = width
    }

    /// The list's width while a panel moves: the conversation's width when the move began,
    /// whatever the move does after (a reversal, a second panel). At rest, or before the
    /// conversation was first laid out, none: the list fills the session.
    func frozenWidth(isMoving: Bool) -> CGFloat? {
        guard isMoving else {
            start = nil
            return nil
        }
        if start == nil, width > 0 {
            start = width
        }
        return start
    }
}

/// Lays its one subview out at `width` when one is given, pinned to the trailing edge or the
/// leading one, as tall as offered; with none, at the size offered. It answers the size
/// offered either way, so the session around it lays out as before.
struct GlideFrame: Layout {
    let width: CGFloat?
    let pinsTrailing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let width else {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let x = pinsTrailing ? bounds.maxX - width : bounds.minX
        subviews.first?.place(
            at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
            proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

/// The conversation's bounds while a panel moves; at rest, room enough around them that
/// nothing is cut. One shape either way, so the clip never changes the conversation's identity.
struct GlideClip: Shape {
    static let slack: CGFloat = 10_000
    let isClipping: Bool

    func path(in rect: CGRect) -> Path {
        Path(isClipping ? rect : rect.insetBy(dx: -Self.slack, dy: -Self.slack))
    }
}
