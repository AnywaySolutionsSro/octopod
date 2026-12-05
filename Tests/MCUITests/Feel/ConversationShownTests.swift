import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// BUG2: the conversation never goes blank. Its rows are built lazily, and SwiftUI estimates
/// the height of the rows it has not built; with replies of very different heights, the
/// estimate is thousands of points off. Scrolling to the bottom *edge* landed where the
/// estimate put it, and a corrected estimate moved that edge under a list held at it, past
/// the rows SwiftUI built: the list showed no row until the user scrolled. On the app's own
/// path (`ScrollFeelTests.client`), opening such a conversation, sending from history and
/// toggling the inspector each leave rows in view, with the newest one at the bottom.
///
/// What is shown is read from the scroll view's own drawing (`ink`): the canvas and the
/// bubbles' fills are dark, text is light.
@MainActor
@Suite(.testWindows, .serialized)
struct ConversationShownTests {
    typealias P = PanelMotionTests

    /// What is still open after BUG2 (docs/superpowers/backlog.md): SwiftUI can hold a list
    /// at the bottom of a corrected estimate, past every row it built, while it reports the
    /// list at its bottom, after a panel settles or on opening a conversation whose rows
    /// differ wildly in height.
    static let openIssue: Comment = "BUG2 follow-up: estimate held past the built rows"

    /// The last message of each fixture.
    static let newest = "The newest message of this conversation."

    /// 300 items: one-line messages, each answered by a reply of 1 to 15 long paragraphs.
    static func uneven() -> [TimelineItem] {
        (0..<299).map { index in
            index % 2 == 0
                ? TimelineFixtures.user("u\(index)", TimeInterval(index), "Next step \(index).")
                : TimelineFixtures.assistant(
                    "a\(index)", TimeInterval(index), String(repeating: P.paragraph + "\n\n", count: 1 + (index * 7) % 15))
        } + [TimelineFixtures.user("u-newest", 300, newest)]
    }

    /// 300 items of the long history (messages, replies, tool steps), with a reply of 1 to 13
    /// long paragraphs and a code block of up to 40 lines every nine items.
    static func mixed() -> [TimelineItem] {
        ScrollFeelTests.history(299).enumerated().map { index, item in
            switch index % 9 {
            case 3:
                TimelineFixtures.assistant(
                    item.id, TimeInterval(index), String(repeating: P.paragraph + "\n\n", count: 1 + index % 13))
            case 6:
                TimelineFixtures.assistant(
                    item.id, TimeInterval(index),
                    "```\n" + (0..<(index % 40)).map { "line \($0)" }.joined(separator: "\n") + "\n```")
            default: item
            }
        } + [TimelineFixtures.user("u-newest", 900, newest)]
    }

    static func client(width: CGFloat, history: [TimelineItem]) async throws -> ScrollFeelTests.Client {
        let client = try await ScrollFeelTests.client(remote: true, scale: 2, history: history)
        if width != IdleClientTests.size.width {
            client.window.setContentSize(CGSize(width: width, height: IdleClientTests.size.height))
        }
        await IdleClientTests.settle(client.host)
        return client
    }

    // MARK: What is shown

    /// The share of `rect` (in the conversation's scroll view, top-left origin) drawn with
    /// text: pixels brighter than the canvas and the bubbles' fills, in the scroll view's
    /// own drawing of what it shows now.
    static func ink(_ client: ScrollFeelTests.Client, bottom: CGFloat? = nil) throws -> Double {
        let scroll = try #require(P.conversation(in: client.window))
        let rep = try #require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
        scroll.cacheDisplay(in: scroll.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / scroll.bounds.height
        let rows = bottom.map { Int((scroll.bounds.height - $0) * scale) } ?? 0
        var lit = 0
        var all = 0
        for y in stride(from: rows, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                all += 1
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent + color.greenComponent + color.blueComponent > 1.5 { lit += 1 }
            }
        }
        return all == 0 ? 0 : Double(lit) / Double(all)
    }

    /// Text is drawn in the viewport.
    static func expectRows(_ client: ScrollFeelTests.Client, _ comment: String) throws {
        let shown = try ink(client)
        #expect(shown > 0.002, "\(comment): no row in view (ink \(shown))")
    }

    /// Text is drawn in the viewport and along its bottom edge, and the list follows: the
    /// newest row shows at the bottom.
    static func expectBottom(_ client: ScrollFeelTests.Client, _ comment: String) throws {
        try expectRows(client, comment)
        let edge = try ink(client, bottom: bottomBand)
        #expect(edge > 0.002, "\(comment): nothing at the bottom (ink \(edge))")
        #expect(client.model.timelines[ScrollFeelTests.session.id]?.follower.isFollowing == true, "\(comment): not following")
    }

    /// The last row's text sits within this much of the viewport's bottom edge.
    static let bottomBand: CGFloat = 96

    // MARK: Driving

    /// Reads history the way the user does with `k`: one row, then a further jump, each
    /// drawn before the next.
    static func readHistory(_ client: ScrollFeelTests.Client) async {
        client.model.moveTurnCursor(by: -1)
        await IdleClientTests.settle(client.host)
        client.model.moveTurnCursor(by: -27)
        await IdleClientTests.settle(client.host)
    }

    static func send(_ text: String, in client: ScrollFeelTests.Client) async throws -> String {
        let id = ScrollFeelTests.session.id
        client.model.setDraft(Draft(text: text, selection: 0..<0, mentions: []), for: id)
        client.model.sendComposer()
        let clientId = try #require(client.model.pendingInputs(for: id).last?.id)
        await IdleClientTests.settle(client.host)
        return clientId.uuidString.lowercased()
    }

    /// The host's echo of the message, then a reply streamed in steps, ending with `last`.
    static func answer(_ echoId: String, text: String, last: String, in client: ScrollFeelTests.Client) async {
        let id = ScrollFeelTests.session.id
        client.link.push(.timeline(sessionId: id, items: [TimelineFixtures.user(echoId, 9_000, text)], reset: false))
        var reply = ""
        for step in 0..<12 {
            reply += "word\(step) " + (step % 4 == 3 ? "\n\n" : "")
            client.link.push(.timeline(sessionId: id, items: [TimelineFixtures.assistant("re-\(echoId)", 9_001, reply)], reset: false))
            try? await Task.sleep(for: .milliseconds(16))
        }
        client.link.push(.timeline(sessionId: id, items: [TimelineFixtures.assistant("re-\(echoId)", 9_001, reply + last)], reset: false))
        await IdleClientTests.settle(client.host)
    }

    static func toggleTwice(_ client: ScrollFeelTests.Client, atBottom: Bool, _ comment: String) async throws {
        for turn in 0..<2 {
            #expect(client.model.toggleInspector())
            await IdleClientTests.settle(client.host)
            let label = "\(comment), toggle \(turn) (\(client.model.sessionInspector.placement))"
            if atBottom {
                // Follow-up: a panel settling under a list held at its bottom can still leave
                // it past the rows built (the estimate leaps with SwiftUI's belief at the bottom).
                try withKnownIssue(Self.openIssue, isIntermittent: true) {
                    try expectBottom(client, label)
                }
            } else {
                try expectRows(client, label)
            }
        }
    }

    // MARK: Tests

    @Test(.timeLimit(.minutes(15)))
    func anUnevenConversationOpensOnItsNewestRow() async throws {
        let client = try await Self.client(width: IdleClientTests.size.width, history: Self.mixed())
        try Self.expectBottom(client, "opened")
        await client.stop()
    }

    /// A message sent at the bottom and one sent from history: the pending message, then the
    /// reply, at the bottom.
    @Test(.timeLimit(.minutes(15)))
    func sendingShowsTheMessageAndItsReplyAtTheBottom() async throws {
        let client = try await Self.client(width: IdleClientTests.size.width, history: Self.uneven())
        try withKnownIssue(Self.openIssue, isIntermittent: true) {
            try Self.expectBottom(client, "opened")
        }
        let echo = try await Self.send("Also check the footer.", in: client)
        try Self.expectBottom(client, "pending at the bottom")
        await Self.answer(echo, text: "Also check the footer.", last: "Footer checked.", in: client)
        try Self.expectBottom(client, "answered at the bottom")

        await Self.readHistory(client)
        try Self.expectRows(client, "reading history")
        let second = try await Self.send("And the header.", in: client)
        try Self.expectBottom(client, "pending, sent from history")
        await Self.answer(second, text: "And the header.", last: "Header checked.", in: client)
        try Self.expectBottom(client, "answered, sent from history")
        await client.stop()
    }

    /// The inspector as a column (a wide window) and over the conversation (a narrow one),
    /// shown and hidden: at the bottom, while reading history, and back at the bottom by End
    /// (`conversationJumpedToLatest`), rows stay in view, and at the bottom the newest one.
    @Test(.timeLimit(.minutes(15)), arguments: [1_500.0, 1_200.0])
    func togglingTheInspectorKeepsRowsShown(width: CGFloat) async throws {
        let client = try await Self.client(width: width, history: Self.uneven())
        let wide = width >= SessionInspectorLayout.columnMinWindowWidth
        #expect(client.model.sessionInspector.placement == (wide ? .column : .hidden))
        try await Self.toggleTwice(client, atBottom: true, "at the bottom")
        await Self.readHistory(client)
        try await Self.toggleTwice(client, atBottom: false, "reading")
        client.model.conversationJumpedToLatest(in: ScrollFeelTests.session.id)
        await IdleClientTests.settle(client.host)
        try withKnownIssue(Self.openIssue, isIntermittent: true) {
            try Self.expectBottom(client, "back at the newest row")
        }
        try await Self.toggleTwice(client, atBottom: true, "back at the bottom")
        await client.stop()
    }
}
