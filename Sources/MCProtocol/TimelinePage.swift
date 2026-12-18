import Foundation

/// A contiguous suffix of one incarnation of the transcript. A reseed changes the revision
/// even if the driver reuses every item id.
public struct TimelineCursor: Codable, Hashable, Sendable {
    public let revision: UUID
    public let first: String
    public let last: String

    public init(revision: UUID, first: String, last: String) {
        self.revision = revision
        self.first = first
        self.last = last
    }
}

/// A watch UUID scopes every push, including repairs and failures, to one selection.
public enum TimelinePage: Codable, Hashable, Sendable {
    case tail(revision: UUID, items: [TimelineItem], hasEarlier: Bool)
    case earlier(before: String, items: [TimelineItem], hasEarlier: Bool)
    case delta([TimelineItem])
    case append(itemId: String, offset: Int, text: String)
    case unavailable(String)
}
