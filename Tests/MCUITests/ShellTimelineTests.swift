import Foundation
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// CMD2: a `!` run is part of the conversation, after the row that was newest when it was
/// run, and scrolls with the rows; the rows that came later sit below it.
@MainActor
struct ShellTimelineTests {
    static let id = "s-7f3a"

    static func run(_ n: Int, after: String?) -> ShellRunView {
        ShellRunView(id: Fixtures.id(n), sessionId: id, command: "echo \(n)", after: after)
    }

    static func user(_ id: String) -> TimelineRow {
        .user(id: id, at: Fixtures.now, text: "Message \(id)")
    }

    // MARK: Placing

    @Test func withNoRunsTheEntriesAreTheRows() {
        let rows = [Self.user("a"), Self.user("b")]
        #expect(ConversationEntry.merge(rows, []) == rows.entries)
        #expect(rows.entries.map(\.id) == ["a", "b"])
        #expect(rows.entries.first?.row == Self.user("a"))
    }

    @Test func eachRunFollowsItsRowAndRunsOfOneRowKeepTheirOrder() {
        let rows = [Self.user("a"), Self.user("b"), Self.user("c")]
        let runs = [Self.run(1, after: "a"), Self.run(2, after: "c"), Self.run(3, after: "a")]
        let ids = ConversationEntry.merge(rows, runs).map(\.id)
        #expect(ids == [
            "a", ConversationEntry.shellId(Fixtures.id(1)), ConversationEntry.shellId(Fixtures.id(3)), "b", "c",
            ConversationEntry.shellId(Fixtures.id(2)),
        ])
        #expect(ConversationEntry.shell(runs[0]).row == nil)
    }

    /// A run before any row, or whose row is not drawn (above the window, set aside, gone),
    /// is older than every row drawn: it goes first.
    @Test func aRunWithoutItsRowGoesFirst() {
        let rows = [Self.user("b")]
        let runs = [Self.run(1, after: nil), Self.run(2, after: "older"), Self.run(3, after: "b")]
        #expect(ConversationEntry.merge(rows, runs).map(\.id) == [
            ConversationEntry.shellId(Fixtures.id(1)), ConversationEntry.shellId(Fixtures.id(2)), "b",
            ConversationEntry.shellId(Fixtures.id(3)),
        ])
        #expect(ConversationEntry.shellId(Fixtures.id(1)).hasPrefix("shell:"))
    }

    // MARK: The model

    func model() -> AppModel {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.onSend = { _ in }
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: Fixtures.sessions, pending: [])))
        model.apply(hostFeatures: HostFeature.current)
        model.show(.sessions)
        model.select(session: Self.id)
        return model
    }

    func type(_ text: String, into model: AppModel) {
        model.setComposerDraft(text, for: Self.id)
        model.sendComposer()
    }

    @Test func aRunIsPlacedAfterTheNewestRowAndLaterRowsFollowIt() throws {
        let model = model()
        type("!pwd", into: model)
        #expect(model.shellCards(for: Self.id).first?.after == nil)
        let watch = try #require(model.timelines[Self.id]?.watchID)
        model.apply(.timelinePage(sessionId: Self.id, watch: watch,
                                  page: .tail(revision: UUID(), items: TimelineFixtures.short, hasEarlier: false)))
        let store = try #require(model.timelines[Self.id])
        #expect(store.visibleRows.last?.id == "a-1")
        type("!git status", into: model)
        let run = try #require(model.shellCards(for: Self.id).last)
        #expect(run.after == "a-1")
        model.apply(.timelinePage(sessionId: Self.id, watch: watch,
                                  page: .delta([TimelineFixtures.user("u-2", 9, "Thanks")])))
        let entries = ConversationEntry.merge(store.visibleRows, model.shellCards(for: Self.id)).map(\.id)
        #expect(entries.suffix(2) == [ConversationEntry.shellId(run.id), "u-2"])
        #expect(entries.first == ConversationEntry.shellId(try #require(model.shellCards(for: Self.id).first).id))
    }

    // MARK: The list

    func list(rows: [TimelineRow], runs: [ShellRunView], actions: Bool) -> ConversationList {
        ConversationList(
            rows: rows, hasEarlier: false, follow: .following, shellRuns: runs,
            shellActions: actions ? ShellRunActions(model: model(), sessionId: Self.id) : nil, onShowEarlier: {})
    }

    /// The newest run is the bottom the list follows and goes back to (BUG2, BUG3), and a
    /// run in view counts as a shown row.
    @Test func theNewestRunIsTheBottomAndCountsAsShown() {
        let run = Self.run(1, after: "a")
        let list = list(rows: [Self.user("a")], runs: [run], actions: true)
        let shellId = ConversationEntry.shellId(run.id)
        #expect(list.entries.map(\.id) == ["a", shellId])
        #expect(ConversationList.bottomTarget(entries: list.entries, pending: [], localIds: []) == .row(shellId))
        #expect(TailFollowLogic.tailKey(list.entries) == TailFollowLogic.TailKey(count: 2, lastId: shellId, lastCalls: 0))
        let seen = ConversationList.Seen()
        seen.shownRows = [shellId]
        #expect(!seen.misses(.row(shellId)))
        seen.shownRows = ["a"]
        #expect(seen.misses(.row(shellId)))
    }

    /// A list given no actions draws no runs.
    @Test func withoutActionsTheListLeavesTheRunsOut() {
        let list = list(rows: [Self.user("a")], runs: [Self.run(1, after: "a")], actions: false)
        #expect(list.entries.map(\.id) == ["a"])
    }

    /// A run's card is drawn again only when the run changed.
    @Test func aRunsRowComparesItsRun() {
        let actions = ShellRunActions(model: model(), sessionId: Self.id)
        let run = Self.run(1, after: nil)
        #expect(ShellRunRow(run: run, actions: actions) == ShellRunRow(run: run, actions: actions))
        #expect(ShellRunRow(run: run, actions: actions) != ShellRunRow(run: run.failing("x"), actions: actions))
    }
}
