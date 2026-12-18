import Foundation
import MCProtocol
import Testing
@testable import MCUI

@MainActor
struct TimelinePageTests {
    @Test func fixturePageSizesCountEncodedLinesOnly() throws {
        let item = TimelineFixtures.assistant("a", 1, "A line with quotes \"…\"\nand a newline")
        let bytes = try LineCodec.encode(item).count
        #expect(BenchmarkFixture.encodedSize(of: item) == bytes)
        let oversized = TimelineFixtures.assistant("b", 2, String(repeating: "x", count: LineCodec.maxLineBytes))
        #expect(throws: LineCodecError.tooLarge) { try LineCodec.encode(oversized) }
        #expect(BenchmarkFixture.encodedSize(of: oversized) == 0)
    }

    @Test(arguments: BenchmarkFixture.replayLengths, [0, 50, 150])
    func pacedReplay(count: Int, roundTrip: Int) throws {
        for index in [0, 2] {
            let id = BenchmarkFixture.sessionId(index)
            let model = AppModel()
            model.apply(hostFeatures: [.timelinePages])
            model.apply(.connected)
            model.apply(.event(seq: 1, .snapshot(sessions: BenchmarkFixture.sessions, pending: [])))
            model.show(.sessions)
            model.select(session: id)
            let store = try #require(model.selectedTimeline)
            let watch = try #require(store.watchID)
            let expected = "s\(index)-i\(count - 1)"
            let legacy = BenchmarkFixture.replay(session: index, count: count, roundTrip: roundTrip, watch: nil)
            #expect(legacy.count > 1)
            #expect(legacy.last!.at > roundTrip)
            let deliveries = BenchmarkFixture.replay(session: index, count: count, roundTrip: roundTrip, watch: watch)
            #expect(deliveries.count == 1 && deliveries.first?.at == roundTrip)
            #expect(store.state == .loading && store.visibleRows.isEmpty)
            for delivery in deliveries {
                model.apply(delivery.message)
                #expect(store.visibleRows.last?.id == expected)
                #expect(store.state == .ready && store.hasEarlierPage)
            }
            print("Synthetic \(count) items, \(roundTrip) ms RTT. Legacy newest at \(legacy.last!.at) ms over \(legacy.count) messages. Tail at \(deliveries[0].at) ms.")
        }
    }

    @Test func lateWatchAndEarlierPagesCannotOverwriteDraftOrLiveReply() throws {
        let model = LongConversation.model(items: 10)
        let id = LongConversation.sessionId
        model.apply(hostFeatures: [.timelinePages])
        let store = try #require(model.selectedTimeline)
        let old = try #require(store.watchID)
        model.composerDraft = "still typing"
        model.select(session: LongConversation.otherSessionId)
        model.select(session: id)
        let watch = try #require(store.watchID)
        #expect(old != watch)
        let revision = UUID()
        let newest = TimelineFixtures.assistant("tail", 2, "reply")
        model.apply(.timelinePage(sessionId: id, watch: watch, page: .tail(revision: revision, items: [newest], hasEarlier: true)))
        store.showEarlier()
        model.apply(.timelinePage(sessionId: id, watch: old, page: .tail(revision: UUID(), items: [], hasEarlier: false)))
        model.apply(.timelinePage(sessionId: id, watch: watch, page: .append(itemId: "tail", offset: 5, text: "!")))
        let first = TimelineFixtures.user("first", 1, "question")
        model.apply(.timelinePage(sessionId: id, watch: watch, page: .earlier(before: "tail", items: [first, newest], hasEarlier: false)))
        #expect(store.visibleRows.map(\.id) == ["first", "tail"])
        #expect(LongConversation.text(of: "tail", in: model) == "reply!")
        #expect(store.pageCursor == TimelineCursor(revision: revision, first: "first", last: "tail"))
        #expect(store.hiddenCount == 0 && !store.isReloadingEarlier)
        #expect(model.composerDraft == "still typing")
    }
}

extension TimelinePageTests {
    @Test func aFeatureChangeOnReconnectReplacesTheWatchWithoutClearingTheLastFrame() throws {
        let model = LongConversation.model(items: 10)
        let sent = SentMessages()
        model.onSend = { sent.record($0) }
        let id = LongConversation.sessionId
        let store = try #require(model.selectedTimeline)
        let row = TimelineFixtures.assistant("tail", 2, "reply")
        model.apply(hostFeatures: [.timelinePages])
        let watch = try #require(store.watchID)
        let tail = ServerMessage.timelinePage(sessionId: id, watch: watch,
                                              page: .tail(revision: UUID(), items: [row], hasEarlier: true))
        #expect(MessageTally.items(in: tail) == 1)
        model.apply(tail)
        model.composerDraft = "in progress"
        // A legacy delivery already on the wire cannot replace the paged tail.
        model.apply(.timeline(sessionId: id, items: [], reset: true))
        model.apply(.timelineAppend(sessionId: id, itemId: row.id, offset: 5, text: "?"))
        #expect(LongConversation.text(of: row.id, in: model) == "reply")
        model.apply(.reconnecting(attempt: 1))
        model.apply(.connected)
        let reconnect = try #require(store.watchID)
        store.showEarlier()
        try #require(store.isReloadingEarlier)
        sent.clear()
        // Connection state and features travel on different streams. A Studio
        // rollback may announce an older protocol after the link came back.
        model.apply(hostFeatures: [.structuredSessions])
        model.apply(hostFeatures: [.structuredSessions])
        #expect(sent.all.filter { $0 == .watchTimeline(sessionId: id, after: row.id) }.count == 1)
        #expect(store.watchID == nil && !store.isReloadingEarlier)
        model.apply(.timelinePage(sessionId: id, watch: reconnect, page: .unavailable("stale")))
        model.apply(.timelineAppend(sessionId: id, itemId: row.id, offset: 5, text: "!"))
        model.flushTimeline()
        #expect(LongConversation.text(of: row.id, in: model) == "reply!")
        #expect(store.visibleRows.map(\.id) == [row.id] && model.composerDraft == "in progress")
    }

    @Test func anAppendGapReplacesOnlyTheWatchUntilTheNewTailArrives() throws {
        let model = LongConversation.model(items: 10)
        let sent = SentMessages()
        model.onSend = { sent.record($0) }
        model.apply(hostFeatures: [.timelinePages])
        let id = LongConversation.sessionId
        let store = try #require(model.selectedTimeline)
        let old = try #require(store.watchID)
        let tail = TimelineFixtures.assistant("tail", 1, "short")
        model.applyPage(sessionId: id, watch: old, page: .tail(revision: UUID(), items: [tail], hasEarlier: true))
        sent.clear()
        model.applyPage(sessionId: id, watch: old, page: .append(itemId: tail.id, offset: 8, text: "late"))
        let fresh = try #require(store.watchID)
        #expect(fresh != old)
        #expect(sent.all == [.watchTimelinePage(sessionId: id, watch: fresh, cursor: nil, earlier: false)])
        model.applyPage(sessionId: id, watch: old, page: .unavailable("stale"))
        #expect(LongConversation.text(of: tail.id, in: model) == "short")
        let complete = TimelineFixtures.assistant("tail", 1, "short reply")
        model.applyPage(sessionId: id, watch: fresh, page: .tail(revision: UUID(), items: [complete], hasEarlier: true))
        #expect(LongConversation.text(of: tail.id, in: model) == "short reply")
    }

    @Test func doubleClickingEarlierRestoresIdleRowsOnceAndKeepsLiveChangesInPlace() throws {
        let store = TimelineStore(sessionId: "local")
        let rows = (0..<(TimelineStore.Limits.window + 3)).map {
            TimelineFixtures.assistant("m\($0)", 0, "body")
        }
        store.replaceAll(rows)
        store.startPage(revision: UUID(), hasEarlier: false)
        store.keepLastWindow()
        var requests = 0
        store.onReloadEarlier = { requests += 1; return true }
        store.showEarlier()
        store.showEarlier()
        #expect(requests == 1 && store.isReloadingEarlier)
        let earlier = TimelinePage.earlier(before: "m3", items: Array(rows.prefix(3)), hasEarlier: false)
        #expect(MessageTally.items(in: .timelinePage(sessionId: "local", watch: UUID(), page: earlier)) == 3)
        store.prepend(Array(rows.prefix(3)), hasEarlier: false)
        let delta = TimelinePage.delta([TimelineFixtures.assistant("m2", 0, "updated")])
        #expect(MessageTally.items(in: .timelinePage(sessionId: "local", watch: UUID(), page: delta)) == 1)
        if case .delta(let items) = delta { store.merge(items) }
        #expect(!store.isReloadingEarlier && store.hiddenCount == 0)
        #expect(store.visibleRows.map(\.id) == rows.map(\.id))
    }

    @Test func cachedPageSurvivesReconnectAndEvictionIsCold() throws {
        let model = AppModel()
        let sessions = BenchmarkFixture.sessions
        model.apply(hostFeatures: [.timelinePages])
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: sessions, pending: [])))
        model.show(.sessions)
        let id = BenchmarkFixture.sessionId(0)
        model.select(session: id)
        let store = try #require(model.selectedTimeline)
        let watch = try #require(store.watchID)
        let tail = BenchmarkFixture.item(index: 1, session: 0)
        model.apply(.timelinePage(sessionId: id, watch: watch, page: .tail(revision: UUID(), items: [tail], hasEarlier: true)))
        model.select(session: BenchmarkFixture.sessionId(1))
        model.select(session: id)
        #expect(model.selectedTimeline === store)
        #expect(store.state == .ready && store.visibleRows.last?.id == tail.id)
        #expect(store.watchID != watch)
        model.apply(ConnectionState.reconnecting(attempt: 1))
        #expect(store.watchID == nil && store.state == .ready)
        model.apply(.connected)
        #expect(store.watchID != nil && store.visibleRows.last?.id == tail.id)
        for index in 1...AppModel.timelineCacheSize {
            model.select(session: BenchmarkFixture.sessionId(index))
        }
        model.select(session: id)
        let replacement = try #require(model.selectedTimeline)
        #expect(replacement !== store && replacement.state == .loading)
        model.apply(.timelinePage(sessionId: id, watch: watch, page: .unavailable("old watch")))
        #expect(replacement.state == .loading)
        let current = try #require(replacement.watchID)
        model.apply(.timelinePage(sessionId: id, watch: current, page: .unavailable("unavailable")))
        #expect(replacement.state == .unavailable("unavailable"))
    }
}

extension TimelinePageTests {
    @Test func olderCallsCannotDisplaceNewerAgentStarts() {
        let store = TimelineStore(sessionId: "s")
        func agent(_ n: Int, at: Int? = nil) -> TimelineItem {
            TimelineFixtures.tool("agent-\(n)", TimeInterval(at ?? n), ToolCall(
                toolUseId: "call-\(n)", name: "Agent", summary: "work", status: .running))
        }
        store.replaceAll([agent(70), agent(71)])
        store.merge([agent(70, at: 90)])
        store.prepend((0..<70).map { agent($0) }, hasEarlier: false)
        #expect(store.agentCalls.map(\.itemId) == (8..<72).map { "agent-\($0)" })
        #expect(store.agentCalls.suffix(2).map(\.at) == [TimelineFixtures.at(70), TimelineFixtures.at(71)])
    }

    @Test func fixtureDeliversThePageImmediatelyBeforeTheCursor() async throws {
        var received: [ServerMessage] = []
        let host = BenchmarkFixtureHost { received.append($0) }
        await host.prepareReplay()
        let id = BenchmarkFixture.sessionId(2)
        let watch = UUID()
        let cursor = TimelineCursor(revision: BenchmarkFixture.uuid(2, salt: 5_000), first: "s2-i4900", last: "s2-i4999")
        // A warm watch is silent. Missing or stale cursors cannot cause a second tail.
        host.receive(.watchTimelinePage(sessionId: id, watch: watch, cursor: cursor, earlier: false))
        host.receive(.watchTimelinePage(sessionId: id, watch: watch, cursor: nil, earlier: true))
        let stale = TimelineCursor(revision: UUID(), first: cursor.first, last: cursor.last)
        host.receive(.watchTimelinePage(sessionId: id, watch: watch, cursor: stale, earlier: true))
        host.receive(.watchTimelinePage(sessionId: id, watch: watch, cursor: cursor, earlier: true))
        #expect(await eventually { received.count == 1 })
        guard case .timelinePage(id, watch, .earlier(cursor.first, let batch, true))? = received.first else {
            Issue.record("Expected an earlier page")
            return
        }
        #expect(batch.count <= 256 && batch.last?.id == "s2-i4899")
        #expect(batch == (4900 - batch.count..<4900).map { BenchmarkFixture.item(index: $0, session: 2) })
        #expect(BenchmarkFixture.earlierPage(sessionID: id, before: "s2-i0") == .earlier(before: "s2-i0", items: [], hasEarlier: false))
        #expect(BenchmarkFixture.earlierPage(sessionID: id, before: "s1-i1") == nil)
    }
}
