import SwiftUI

/// Only installed by the fixture. A visibility callback can outlive its list,
/// or arrive after a display tick. Sample the attached views at the tick instead.
@MainActor
final class BenchmarkConversation {
    struct Page: Codable, Equatable, Sendable {
        let session: String
        let state: String
        let watch: UUID?
    }

    struct Snapshot {
        var pages: [Page] = []
        var visible: [String] = []
        /// A tick can land between changing the selection and finishing layout.
        /// Record the work in flight without forcing a layout or dropping a sample.
        var rootNeedsLayout: Bool?
        var mountedRows = 0
        /// Points clipped from the top of the first visible row.
        var anchorOffset: CGFloat?
        var moves = 0
    }

    fileprivate let markers = NSHashTable<BenchmarkMarker.View>.weakObjects()

    func snapshot() -> Snapshot {
        var result = Snapshot()
        var rows: [(String, CGFloat, CGFloat)] = []
        for marker in markers.allObjects {
            guard let window = marker.window else { continue }
            if result.rootNeedsLayout == nil { result.rootNeedsLayout = window.contentView?.needsLayout }
            let visible = !marker.isHiddenOrHasHiddenAncestor && !marker.visibleRect.isEmpty
            switch marker.content {
            case .page(let page):
                if visible { result.pages.append(page) }
            case .row(let id, let seen):
                result.mountedRows += 1
                result.moves = max(result.moves, seen.bottomMoves)
                guard visible else { continue }
                let top = marker.convert(marker.bounds, to: nil).maxY
                let visibleTop = marker.convert(marker.visibleRect, to: nil).maxY
                rows.append((id, top, top - visibleTop))
            }
        }
        rows.sort { $0.1 > $1.1 }
        result.visible = rows.map(\.0)
        result.anchorOffset = rows.first?.2
        return result
    }
}

/// A transparent, noninteractive background. Its visible rect is clipped by the
/// enclosing scroll view. Keep both pages if two really overlap during a switch.
struct BenchmarkMarker: NSViewRepresentable {
    enum Content {
        case page(BenchmarkConversation.Page)
        case row(String, ConversationList.Seen)
    }

    let sampler: BenchmarkConversation
    let content: Content

    final class View: NSView {
        var content: Content

        init(_ content: Content) {
            self.content = content
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> View {
        View(content)
    }

    func updateNSView(_ view: View, context: Context) {
        view.content = content
        sampler.markers.add(view)
    }
}

extension ConversationPhase {
    var benchmarkState: String {
        switch self {
        case .rows: "rows"
        case .loading: "loading"
        case .empty: "empty"
        case .unavailable: "unavailable"
        }
    }
}
