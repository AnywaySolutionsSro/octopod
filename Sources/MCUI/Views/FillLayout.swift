import SwiftUI

/// A parent stack can ask for alignment guides during sizing. SwiftUI's
/// default implementation places the entire subtree to look for one. These
/// layouts use the stack's standard guides unless they supply one explicitly.
protocol LayoutWithDefaultAlignment: Layout {}

extension LayoutWithDefaultAlignment {
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }
}

/// Takes whatever room it is offered and gives it all to its one subview, without asking
/// the subview how large it would like to be (LOOP1).
///
/// A stack asks a flexible child for its smallest and largest size (proposals of zero and
/// infinity) each time it lays out. Behind `.frame(maxWidth: .infinity, maxHeight:
/// .infinity)` that question reaches the whole subtree, and after any change inside it
/// (a row's hover, the follower) nothing is cached: the session view and its conversation
/// were sized three times per pass, the header's `ViewThatFits` built again for each width,
/// about 80 ms a pass on the MacBook. This answers a given size with itself (infinity
/// included, as a flexible shape does) and asks the subview only for an ideal (unspecified)
/// dimension.
struct FillLayout: LayoutWithDefaultAlignment {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let width = proposal.width, let height = proposal.height {
            return CGSize(width: width, height: height)
        }
        let ideal = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

extension View {
    /// Fills the room offered, answering a stack's size questions without measuring this
    /// view (`FillLayout`).
    func fillsProposal() -> some View {
        FillLayout { self }
    }
}

