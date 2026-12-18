import AppKit
import MCProtocol
import SnapshotTesting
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
/// BUG3: SwiftUI could also hold the list at the bottom of a corrected estimate past every
/// row it built while reporting it at its bottom: on opening the uneven conversation, after
/// the inspector's column hid, and after the overlay toggled over a blank open. The list now
/// finds its newest row out of view and goes back to it (`ConversationList.checkShown`).
///
/// What is shown is read from the scroll view's own drawing (`ink`): the canvas and the
/// bubbles' fills are dark, text is light.
@MainActor
@Suite(.testWindows, .serialized)
struct ConversationShownTests {
    typealias P = PanelMotionTests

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
                try expectBottom(client, label)
            } else {
                try expectRows(client, label)
            }
        }
    }

    // MARK: Tests

    @Test(.timeLimit(.minutes(15))) func repeatedWideInspectorHides() async throws {
        for index in 0..<3 {
            let client = try await Self.client(width: 1_500, history: Self.uneven())
            #expect(client.model.toggleInspector())
            await IdleClientTests.settle(client.host)
            try Self.expectBottom(client, "hide \(index)")
            await client.stop()
        }
    }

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
        try Self.expectBottom(client, "opened")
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
        try Self.expectBottom(client, "back at the newest row")
        try await Self.toggleTwice(client, atBottom: true, "back at the bottom")
        await client.stop()
    }
}

extension ConversationShownTests {
    @Test func aLoadingPageBuildsNoCopyControls() {
        let probe = RenderProbe()
        let window = PanelReflowTests.window(ConversationSkeleton(), size: P.size, probe: probe)
        defer { window.close() }
        #expect(probe.count(.hoverReader) == 0)
    }

    /// One layout after each selection and answer, with no settling delay.
    /// The ordinary window tests can miss a flash that clears on a later pass.
    @Test func aPagedSwitchShowsTheNewestRowOnFirstLayout() throws {
        let clock = FeelClock()
        let model = AppModel(now: clock.now, clock: { clock.now })
        model.apply(.connected)
        model.apply(hostFeatures: [.timelinePages])
        model.apply(.event(seq: 1, .snapshot(sessions: BenchmarkFixture.sessions, pending: [])))
        model.openLiveView(sessionId: BenchmarkFixture.sessionId(0))
        let probe = RenderProbe()
        let sampler = BenchmarkConversation()
        probe.conversation = sampler
        let window = PanelReflowTests.window(
            RootView(model: model, terminalHost: nil), size: CGSize(width: 960, height: 652), probe: probe)
        defer { window.close() }
        func frame() -> BenchmarkConversation.Snapshot {
            window.contentView?.layoutSubtreeIfNeeded()
            return sampler.snapshot()
        }
        for index in 1...6 {
            // Every switch is eligible for the list's selection animation.
            clock.advance(1)
            let id = BenchmarkFixture.sessionId(index)
            let lengths = BenchmarkFixture.replayLengths
            let count = lengths[index % lengths.count]
            probe.reset()
            model.openLiveView(sessionId: id)
            let watch = try #require(model.selectedTimeline?.watchID)
            let loading = frame()
            #expect(probe.count(.sessionsBoard) == 1)
            #expect(loading.pages == [.init(session: id, state: "loading", watch: watch)])
            #expect(loading.visible.isEmpty)
            #expect(loading.mountedRows == 0)
            let replay = BenchmarkFixture.replay(session: index, count: count, roundTrip: 0, watch: watch)
            model.apply(try #require(replay.first?.message))
            let rows = frame()
            #expect(rows.pages == [.init(session: id, state: "rows", watch: watch)])
            #expect(rows.visible.last == "s\(index)-i\(count - 1)")
            #expect(rows.mountedRows >= rows.visible.count)
            #expect(rows.rootNeedsLayout != nil)
        }
    }

    @Test func aRapidSwitchShowsOnePageAndNeverReusesAVisibilityReport() throws {
        let model = P.model()
        model.apply(hostFeatures: [.timelinePages])
        let first = try #require(model.selectedTimeline?.watchID)
        model.composerDraft = "in progress"
        let probe = RenderProbe()
        let sampler = BenchmarkConversation()
        probe.conversation = sampler
        let window = PanelReflowTests.window(SessionsBoard(model: model, host: nil), size: P.size, probe: probe)
        defer { window.close() }
        func frame() -> BenchmarkConversation.Snapshot {
            window.contentView?.layoutSubtreeIfNeeded()
            return sampler.snapshot()
        }
        let opening = frame()
        #expect(opening.pages == [.init(session: P.session.id, state: "rows", watch: first)])
        #expect(opening.visible.last == "r-79")
        #expect(opening.visible.count < 80)
        #expect(opening.anchorOffset != nil)
        model.select(session: P.other.id)
        let second = try #require(model.selectedTimeline?.watchID)
        let loading = frame()
        #expect(loading.pages == [.init(session: P.other.id, state: "loading", watch: second)])
        #expect(loading.visible.isEmpty && loading.moves == 0 && loading.anchorOffset == nil)
        model.select(session: P.session.id)
        let third = try #require(model.selectedTimeline?.watchID)
        #expect(first != third)
        model.apply(.timelinePage(sessionId: P.session.id, watch: first, page: .unavailable("late")))
        model.apply(.timelinePage(sessionId: P.other.id, watch: second, page: .unavailable("late")))
        let back = frame()
        #expect(back.pages == [.init(session: P.session.id, state: "rows", watch: third)])
        #expect(back.visible.last == "r-79")
        #expect(P.composer(in: window)?.string == "in progress")
        model.apply(ConnectionState.reconnecting(attempt: 1))
        #expect(frame().visible.last == "r-79")
        model.apply(.connected)
        let fresh = try #require(model.selectedTimeline?.watchID)
        #expect(fresh != third)
        let reconnected = frame()
        #expect(reconnected.pages == [.init(session: P.session.id, state: "rows", watch: fresh)])
        #expect(reconnected.visible == back.visible)
        let markers = P.all(BenchmarkMarker.View.self, in: window.contentView)
        let marker = try #require(markers.first)
        #expect(marker.hitTest(.zero) == nil)
        let tail = try #require(markers.compactMap { marker -> NSView? in
            guard case .row(_, let seen) = marker.content else { return nil }
            return seen.tailView
        }.first)
        #expect(tail.window === window)
        #expect(tail.hitTest(NSPoint(x: tail.frame.midX, y: tail.frame.midY)) == nil)
        window.contentView = nil
        #expect(sampler.snapshot().pages.isEmpty && sampler.snapshot().visible.isEmpty)
    }

    /// A single reply can be much taller than the viewport. Each code fence
    /// owns a horizontal scroll view. Count those mounted in the real list,
    /// including the views SwiftUI prefetches just above the viewport.
    @Test func aTallReplyOpensAtTheEndWithoutMountingEveryCodeFence() throws {
        let last = BenchmarkFixture.reply(5_000)
        func stage(_ text: String) -> StreamingViewTests.Stage<ConversationList> {
            let rows: [TimelineRow] = [.assistant(id: "reply-\(text.utf8.count)", at: Fixtures.now, text: text)]
            return StreamingViewTests.Stage(
                ConversationList(rows: rows, hasEarlier: false, follow: .following, onShowEarlier: {}),
                size: CGSize(width: 520, height: 180))
        }
        let long = stage(String(repeating: BenchmarkFixture.reply(4_000), count: 9) + last)
        let reference = stage(last)
        // Compare the heading and opening lines, or the end of the code
        // and the unique last paragraph. Leave out the jump pill, code
        // toolbar, rounded corners and transient scrollbar.
        let comparison = Diffing<NSImage>.image(perceptualPrecision: 0.98)
        func picture(_ host: NSView, top: Bool = false) throws -> NSImage {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
            let area = CGRect(x: 20 * scale, y: (top ? 16 : 68) * scale,
                              width: CGFloat(rep.pixelsWide) - 60 * scale, height: 100 * scale)
            let image = try #require(rep.cgImage?.cropping(to: area))
            return NSImage(cgImage: image, size: .zero)
        }
        for width: CGFloat in [520, 440, 620] {
            for test in [long, reference] {
                test.window.setContentSize(CGSize(width: width, height: 180))
                test.settle()
            }
            let scroll = try #require(long.scrollView)
            let mounted = P.all(NSScrollView.self, in: scroll.documentView)
            print("Tall reply at \(width) pt mounted \(mounted.count) of 10 code panes")
            #expect(mounted.count < 10)
            #expect(mounted.contains { !$0.visibleRect.isEmpty })
            let place = StreamingViewTests.Place(scroll)
            #expect(place.height > 3_000)
            #expect(abs(place.fromBottom - scroll.contentView.bounds.height) <= 1)
            let tail = try picture(reference.host)
            let shown = try picture(long.host)
            #expect(comparison.diffV2(tail, shown)?.0 == nil, "the last paragraph and code at \(width) pt")
        }
        // The beginning still mounts when a reader goes back to it.
        let beginning = stage(BenchmarkFixture.reply(4_000))
        for test in [long, beginning] {
            test.window.setContentSize(CGSize(width: 520, height: 180))
            var follow = TailFollowInput.following
            follow.follower = follow.follower.scrolled(distanceFromBottom: 600, byUser: true)
            test.host.rootView = ConversationList(
                rows: test.host.rootView.rows, hasEarlier: false, follow: follow, onShowEarlier: {})
            test.settle()
            let scroll = try #require(test.scrollView)
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            test.settle()
            #expect(abs(scroll.contentView.bounds.origin.y) <= 1)
        }
        let first = try picture(beginning.host, top: true)
        let shown = try picture(long.host, top: true)
        #expect(comparison.diffV2(first, shown)?.0 == nil)
    }

    @Test func manualScrollCancelsRecoveryAndSettlingTogether() {
        let seen = ConversationList.Seen()
        let settling = Task { @MainActor in }
        let recovery = Task { @MainActor in }
        seen.settling = true
        seen.settleTask = settling
        seen.recoveryTask = recovery
        let previous = seen.awayScrolls
        seen.cancelMoves()
        #expect(settling.isCancelled && recovery.isCancelled)
        #expect(!seen.settling && seen.awayScrolls != previous)
        #expect(seen.settleTask == nil && seen.recoveryTask == nil)
        #expect(!seen.takesRecovery(missing: .row("tail"), away: previous))
    }

    @Test func emptyVisibilityReportsKeepTheRequestedTailCheck() async throws {
        let rows: [TimelineRow] = [.assistant(id: "tail", at: Fixtures.now, text: "Last reply")]
        let list = ConversationList(rows: rows, hasEarlier: false, follow: .following, onShowEarlier: {})
        let seen = list.seen
        defer { seen.cancelMoves() }
        seen.measuredTarget = .row("tail")
        seen.metrics = ListMetrics(contentHeight: 8_000, distanceFromBottom: 2_196, containerHeight: 519)
        list.checkShown(afterRequest: true)
        let check = try #require(seen.recoveryTask)
        list.rowsShown([])
        list.pendingShown([])
        await check.value
        #expect(!check.isCancelled)
        #expect(seen.bottomMoves == 1)

        seen.cancelMoves()
        list.checkShown(afterRequest: true)
        let cancelled = try #require(seen.recoveryTask)
        list.rowsShown([])
        list.phaseChanged(.idle, .interacting)
        await cancelled.value
        #expect(cancelled.isCancelled)
        #expect(seen.bottomMoves == 1)
    }

    @Test func aDetachedTailDoesNotPullAReaderBackToTheBottom() {
        let seen = ConversationList.Seen()
        let tail = ConversationList.BottomTarget.row("newest")
        seen.targetChanged(to: tail)
        seen.measuredTarget = tail
        let away = seen.awayScrolls
        seen.metrics = ListMetrics(contentHeight: 8_000, distanceFromBottom: 2_196, containerHeight: 519)
        seen.shownRows = ["history"]
        #expect(!seen.misses(tail))
        #expect(!seen.takesRecovery(missing: tail, away: away, afterRequest: true))
        seen.shownRows = []
        #expect(!seen.takesRecovery(missing: tail, away: away))
        #expect(seen.takesRecovery(missing: tail, away: away, afterRequest: true))
        seen.cancelMoves()
        #expect(!seen.takesRecovery(missing: tail, away: away, afterRequest: true))
        seen.metrics?.distanceFromBottom = 0
        #expect(seen.misses(tail))
    }

    @Test func resizingFollowsTheActualTailOnceUntilTheReaderTakesOver() {
        let seen = ConversationList.Seen()
        let tail = ConversationList.BottomTarget.row("newest")
        seen.targetChanged(to: tail)
        seen.metrics = ListMetrics(contentHeight: 8_000, distanceFromBottom: 0)
        seen.beginResize(following: tail)
        seen.shownRows = []
        #expect(!seen.takesTailRetry(tail))
        seen.shownRows = ["earlier"]
        #expect(seen.targetOutOfView)
        #expect(seen.takesTailRetry(tail))
        #expect(!seen.takesTailRetry(tail))
        seen.cancelMoves()
        #expect(!seen.finishesTailResize(on: tail))

        seen.beginResize(following: tail)
        seen.shownRows = ["newest"]
        #expect(!seen.targetOutOfView)
        #expect(!seen.takesTailRetry(tail))
        #expect(seen.finishesTailResize(on: tail))
        #expect(!seen.finishesTailResize(on: tail))

        seen.beginResize(following: tail)
        let pending = UUID()
        seen.targetChanged(to: .pending(pending))
        #expect(!seen.finishesTailResize(on: tail))
        seen.shownPending = []
        #expect(seen.targetOutOfView)
        seen.shownPending = [pending]
        #expect(!seen.targetOutOfView)
    }

    @Test func changingTheTailCancelsOnlyObsoleteWork() {
        let seen = ConversationList.Seen()
        seen.targetChanged(to: .row("reply"))
        let task = Task { @MainActor in }
        seen.settleTask = task
        seen.targetChanged(to: .row("reply"))
        #expect(!task.isCancelled)
        let pending = UUID()
        seen.targetChanged(to: .pending(pending))
        #expect(task.isCancelled && seen.settleTask == nil)
        #expect(seen.bottomTarget == .pending(pending))
    }

    @Test func resizeFollowsAReplacementUntilTheReaderScrollsOrLeaves() {
        let seen = ConversationList.Seen()
        let original = ConversationList.BottomTarget.row("original")
        let pending = ConversationList.BottomTarget.pending(UUID())
        let reply = ConversationList.BottomTarget.row("reply")
        seen.targetChanged(to: original)
        seen.beginResize(following: original)
        seen.targetChanged(to: pending)
        #expect(seen.finishesTailResize(on: pending))
        seen.beginResize(following: pending)
        seen.targetChanged(to: reply)
        #expect(!seen.takesLineRetry(at: 27))
        seen.shownRows = ["reply"]
        #expect(!seen.takesLineRetry(at: 8))
        #expect(!seen.takesLineRetry(at: 141))
        #expect(seen.takesLineRetry(at: 27))
        #expect(!seen.takesLineRetry(at: 27))
        #expect(seen.finishesTailResize(on: reply))
        seen.beginResize(following: reply)
        seen.targetChanged(to: pending)
        seen.cancelMoves()
        seen.targetChanged(to: reply)
        #expect(!seen.takesLineRetry(at: 27))
        #expect(!seen.finishesTailResize(on: reply))
    }
}
