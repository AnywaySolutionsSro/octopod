import Foundation
import MCProtocol
import Testing
@testable import MCUI

@MainActor
struct HistoryOverlapTests {
    typealias F = TimelineFixtures

    @Test func anEarlierPageCannotRemoveTheLastBubbleWhileItsHostCopyIsStillInFlight() throws {
        let fixture = EchoModelTests()
        let id = EchoModelTests.working
        let model = fixture.makeModel()
        model.apply(hostFeatures: [.timelinePages])
        let store = try fixture.store(model)
        let watch = try #require(store.watchID)
        let tail = F.assistant("tail", 3, "Ready")
        model.applyPage(sessionId: id, watch: watch, page: .tail(revision: UUID(), items: [tail], hasEarlier: true))
        let sent = try fixture.send("please review", on: model)
        let echo = sent.uuidString.lowercased()
        model.apply(.inputState(sessionId: id, clientId: sent, state: .delivered))
        store.showEarlier()
        let session = try #require(Fixtures.sessions.first { $0.id == id })
        model.apply(.event(seq: 2, .sessionUpdated(session.with(status: .idle, lastActivity: Fixtures.now))))
        try #require(model.pendingChips(for: id).isEmpty && store.isLocal(echo))
        let older = F.user("past", 1, "older prompt")
        let overlap = F.user("tail", 2, "stale text from a row already on screen")
        model.applyPage(sessionId: id, watch: watch, page: .earlier(before: tail.id, items: [older, overlap], hasEarlier: false))
        #expect(store.visibleRows.map(\.id) == ["past", "tail", echo])
        #expect(store.isLocal(echo))
        #expect(!model.promptHistory(for: id).entries.contains("stale text from a row already on screen"))
        #expect(model.promptHistory(for: id).entries.contains("older prompt"))
        model.applyPage(sessionId: id, watch: watch, page: .delta([fixture.user(sent, "please review")]))
        model.flushTimeline()
        #expect(store.visibleRows.map(\.id) == ["past", "tail", echo])
        #expect(!store.isLocal(echo))
    }

    @Test func wrongOrUnsolicitedEarlierPageDoesNotInterruptRecallOrChangeRows() throws {
        let model = LongConversation.model(items: 10)
        let id = LongConversation.sessionId
        model.apply(hostFeatures: [.timelinePages])
        let store = try #require(model.selectedTimeline)
        let watch = try #require(store.watchID)
        let tail = F.user("tail", 3, "latest")
        model.applyPage(sessionId: id, watch: watch, page: .tail(revision: UUID(), items: [tail], hasEarlier: true))
        let wrong = TimelinePage.earlier(before: "unknown", items: [F.user("stale", 0, "stale")], hasEarlier: false)
        model.applyPage(sessionId: id, watch: watch, page: wrong)
        store.showEarlier()
        try #require(store.isReloadingEarlier)
        model.applyPage(sessionId: id, watch: watch, page: wrong)
        #expect(!store.isReloadingEarlier && store.hasEarlierPage)
        #expect(store.visibleRows.map(\.id) == ["tail"])
        store.showEarlier()
        let tool = F.tool("lint", 2, F.runningLint)
        model.applyPage(sessionId: id, watch: watch, page: .earlier(before: "tail", items: [tool], hasEarlier: true))
        #expect(store.pageCursor?.first == tool.id)
        store.showEarlier()
        let notice = TimelineItem(id: "notice", at: F.at(1), kind: .notice(text: "Ready"))
        model.applyPage(sessionId: id, watch: watch, page: .earlier(before: tool.id, items: [notice, F.plan("old", 0, [])], hasEarlier: false))
        #expect(store.pageCursor?.first == notice.id)
        #expect(store.visibleRows.map(\.id) == ["notice", "lint", "tail"])
    }

    @Test func olderPromptsPreserveActiveRecallAndItsDraftEvenAtTheLimit() throws {
        let count = PromptHistory.limit
        let rows = (0..<count).map { F.user("item-\($0)", 0, "Prompt \($0)") }
        let newest = PromptHistory().recording("latest")
        let first = try #require(newest.previous(draft: "unsent"))
        let extended = first.0.prepending(rows)
        #expect(extended.entries.count == count && extended.recalledText == "latest")
        #expect(extended.next()?.text == "unsent")
        let same = extended.prepending([F.user("stale", 0, "older")])
        #expect(same.entries == extended.entries && same.next()?.text == "unsent")
    }
}
