import AppKit
import Testing
@testable import MCUI

@MainActor
@Suite(.testWindows, .serialized)
struct ConversationCodeLayoutTests {
    /// A viewport shorter than one mixed section should not keep building
    /// code panes from previous sections when only the width changes.
    @Test func resizingAMixedReplyDoesNotAccumulateCodePanes() throws {
        let reply = String(repeating: BenchmarkFixture.reply(4_000), count: 9) + BenchmarkFixture.reply(5_000)
        let rows: [TimelineRow] = [.assistant(id: "mixed", at: Fixtures.now, text: reply)]
        let stage = StreamingViewTests.Stage(
            ConversationList(rows: rows, hasEarlier: false, follow: .following, onShowEarlier: {}),
            size: CGSize(width: 520, height: 180))
        let scroll = try #require(stage.scrollView)
        for width: CGFloat in [520, 440, 620, 480, 720, 520] {
            stage.window.setContentSize(CGSize(width: width, height: 180))
            stage.settle()
            let panes = PanelMotionTests.all(NSScrollView.self, in: scroll.documentView)
            #expect(panes.contains { !$0.visibleRect.isEmpty })
            #expect(panes.count <= 2, "mounted \(panes.count) panes at \(width) pt")
        }
    }

    @Test(arguments: [1, 16])
    func aStreamThatBecomesTallKeepsOnlyNearbyCodePanes(initial: Int) throws {
        func list(_ count: Int) -> ConversationList {
            let code = (0..<count).map { index in
                "```swift\n" + String(repeating: "let value\(index) = 100\n", count: 10) + "```\n\n"
            }.joined()
            let rows: [TimelineRow] = [.assistant(id: "growing", at: Fixtures.now, text: code)]
            return ConversationList(rows: rows, hasEarlier: false, follow: .following, onShowEarlier: {})
        }
        let stage = StreamingViewTests.Stage(list(initial), size: CGSize(width: 520, height: 180))
        let scroll = try #require(stage.scrollView)
        stage.host.rootView = list(100)
        stage.settle()
        let panes = PanelMotionTests.all(NSScrollView.self, in: scroll.documentView)
        #expect(panes.contains { !$0.visibleRect.isEmpty })
        #expect(panes.count < 12, "mounted \(panes.count) of 100 code panes")
        let place = StreamingViewTests.Place(scroll)
        #expect(abs(place.fromBottom - scroll.contentView.bounds.height) <= 1)
    }

    /// Each code block owns a horizontal scroll view. A single block here
    /// fills the viewport, so mounting several adjacent blocks wastes layout
    /// work when opening the conversation.
    @Test func openingATallReplyBuildsOnlyTheLastCodePanes() throws {
        let text = (0..<32).map { index in
            "```swift\n" + String(repeating: "let value\(index) = 100\n", count: 10) + "```\n\n"
        }.joined()
        let rows: [TimelineRow] = [.assistant(id: "reply", at: Fixtures.now, text: text)]
        let stage = StreamingViewTests.Stage(
            ConversationList(rows: rows, hasEarlier: false, follow: .following, onShowEarlier: {}),
            size: CGSize(width: 520, height: 180))
        let scroll = try #require(stage.scrollView)
        let panes = PanelMotionTests.all(NSScrollView.self, in: scroll.documentView)
        #expect(panes.contains { !$0.visibleRect.isEmpty })
        #expect(panes.count <= 2)
        let place = StreamingViewTests.Place(scroll)
        #expect(abs(place.fromBottom - scroll.contentView.bounds.height) <= 1)
    }
}
