import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// A full history should cost only a viewport of interactive rows to open.
@MainActor
@Suite(.testWindows, .serialized)
struct FeedWorkTests {
    /// Selection should be revealed in the next few layout turns. Give a
    /// busy test runner the same number of turns as an idle one.
    private func revealed(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test(arguments: [CardSurface.panel, .project])
    func keyboardRevealsAnOlderProposal(surface: CardSurface) async throws {
        let path = surface == .panel ? ThreadMessage.globalThread : AssistantFixtures.path
        let first = AssistantFixtures.message(47, .savePlan(SupervisorCardTests.longPlan(steps: 2)), project: path)
        let messages = [first] + BenchmarkFixture.thread(projectPath: path, count: 60)
        let model = surface == .panel ? Models.supervisorPanel(thread: messages) :
            Models.projectPage(state: ProjectFixtures.state(thread: messages))
        model.apply(hostFeatures: [.supervisorAssistant])
        model.apply(.proposalUpdated(AssistantFixtures.record(first)))
        let view: AnyView
        if surface == .panel {
            view = AnyView(SupervisorPanelThread(model: model, panel: model.supervisorPanel))
        } else {
            model.chooseProjectThread(true)
            let page = try #require(model.projectPage)
            view = AnyView(ProjectThreadColumn(model: model, page: page))
        }
        let window = PanelReflowTests.window(view, size: CGSize(width: 520, height: 500), probe: RenderProbe())
        defer { window.close() }
        let scroll = try #require(PanelMotionTests.conversation(in: window))
        #expect(scroll.contentView.bounds.minY > 1_000)
        try #require(model.threadKey(BoardKeyTests.optionUp, on: surface))
        #expect(await revealed {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.minY < 500
        })
        model.apply(.threadMessage(ThreadMessage(
            id: Fixtures.id(601), projectPath: path, role: .supervisor, body: "A later reply",
            at: Fixtures.now, ideaId: nil)))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(scroll.contentView.bounds.minY < 500, "offset \(scroll.contentView.bounds.minY) of \(scroll.contentView.documentRect.height)")
        #expect(model.assistantCards.focused == AssistantFixtures.record(first).id)
    }

    @Test func focusFromBoardWaitsForProjectHistory() async throws {
        let path = AssistantFixtures.path
        let first = AssistantFixtures.message(47, .savePlan(SupervisorCardTests.longPlan(steps: 2)), project: path)
        let model = Models.projectPage(state: ProjectFixtures.state(thread: []))
        let page = try #require(model.projectPage)
        model.apply(hostFeatures: [.supervisorAssistant])
        model.apply(.proposalUpdated(AssistantFixtures.record(first)))
        model.focusCard(AssistantFixtures.record(first).id, on: .project)
        let window = PanelReflowTests.window(ProjectThreadColumn(model: model, page: page),
                                            size: CGSize(width: 520, height: 500), probe: RenderProbe())
        defer { window.close() }
        page.apply(ProjectFixtures.state(thread: [first] + BenchmarkFixture.thread(projectPath: path, count: 60)))
        #expect(await revealed {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let scroll = PanelMotionTests.conversation(in: window) else { return false }
            return scroll.contentView.bounds.minY < 500
        })
    }

    /// The horizontal scroller holds local state just like a proposal's picker.
    /// It must survive both a history page boundary and the 200-message cap.
    @Test(arguments: [15, 200], [1, 2, 8])
    func appendingDoesNotReplaceAnInteractiveRow(count: Int, fromEnd: Int) async throws {
        func message(_ index: Int) -> ThreadMessage {
            let code = "```swift\n" + String(repeating: "wide ", count: 60) + "\n```"
            return SupervisorPanelFixtures.global(index, .supervisor, index == count - fromEnd ? code : "A short note")
        }
        let model = Models.supervisorPanel(thread: (0..<count).map(message))
        let window = PanelReflowTests.window(SupervisorPanelThread(model: model, panel: model.supervisorPanel),
                                            size: CGSize(width: 520, height: 650), probe: RenderProbe())
        defer { window.close() }
        func codePane() -> NSScrollView? {
            window.contentView?.layoutSubtreeIfNeeded()
            return PanelMotionTests.all(NSScrollView.self, in: window.contentView).first {
                $0.contentView.documentRect.width > 900
            }
        }
        let original = try #require(codePane())
        // The second-newest row would move into the lazy stack on append.
        // Wait for the scroll view to report it as visible first.
        try #require(await revealed { !original.visibleRect.isEmpty })
        await Task.yield()
        original.contentView.scroll(to: CGPoint(x: 120, y: 0))
        model.apply(.threadMessage(message(count)))
        #expect(await revealed { model.supervisorPanel.thread.last?.id == message(count).id })
        try #require(await revealed { codePane()?.visibleRect.isEmpty == false })
        await Task.yield()
        #expect(codePane() === original)
        #expect(original.contentView.bounds.minX == 120)
    }

    @Test func aLargeToolDiffOnlyCreatesVisibleLines() throws {
        let lines = (0..<500).map { DiffLine(id: $0, kind: .added, text: "+ value \($0)") }
        try check(DiffView(lines: lines), site: .toolDiffLine, total: lines.count, atBottom: false)
    }

    @Test func aLongMarkdownPreviewBuildsTheFirstScreen() throws {
        let blocks = (0..<500).map { MarkdownBlock.paragraph(AttributedString("Details of step \($0)")) }
        try check(ScrollView { ReviewMarkdownView(blocks: blocks) },
                  site: .reviewBlock, total: blocks.count, atBottom: false)
    }

    @Test func serverManagementRevealsTheKeyboardRow() async throws {
        let model = Models.typical()
        let servers = (0..<100).map {
            McpServerEntry(name: "dev-\($0)", scope: .user, transport: .http, state: .connected)
        }
        model.mcp.open(McpSheet(agent: .claude, projectPath: nil))
        model.mcp.apply(.mcpServers(McpServerList(agent: .claude, projectPath: nil, servers: servers)))
        let probe = RenderProbe()
        let window = PanelReflowTests.window(McpServerListView(model: model),
                                            size: CGSize(width: 720, height: 480), probe: probe)
        defer { window.close() }
        let scroll = try #require(PanelMotionTests.conversation(in: window))
        #expect(probe.count(.serverRow) > 0)
        #expect(probe.count(.serverRow) < 50)
        model.mcp.move(by: 99)
        #expect(await revealed {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.minY > 1_000
        })
    }

    @Test func aLongServerListBuildsTheFirstScreen() throws {
        let servers = (0..<100).map { PanelServer(name: "dev-\($0)", state: .connected, toolCount: 2) }
        try check(McpPanel(servers: servers, signIn: nil, onSignIn: { _ in }),
                  site: .serverRow, total: servers.count, atBottom: false)
    }

    @Test func aLargeArtifactListingBuildsTheFirstScreen() throws {
        let artifacts = Models.typical().artifacts
        let items = (0..<100).map {
            ArtifactFixtures.item("build/file-\($0).md", kind: .markdown, size: 20, age: 30, origin: .changedInGit)
        }
        artifacts.apply(.artifacts(sessionId: "s", items: items))
        // A failed download can change the width of the first row.
        artifacts.transfers = [items[0].id: .failed("The host stopped answering")]
        let panel = ArtifactsPanel(model: artifacts, sessionId: "s", projectName: "docs-site",
                                   isLocal: false, now: ArtifactFixtures.now, onClose: {})
        try check(panel, site: .artifactRow, total: items.count, atBottom: false)
    }

    private func check(_ view: some View, site: RenderProbe.Site, total: Int, atBottom: Bool) throws {
        let probe = RenderProbe()
        let window = PanelReflowTests.window(view, size: CGSize(width: 520, height: 420), probe: probe)
        defer { window.close() }
        let scroll = try #require(PanelMotionTests.conversation(in: window))
        let clip = scroll.contentView
        #expect(probe.count(site) > 0)
        #expect(probe.count(site) < total / 2, "\(site) built \(probe.count(site)) rows for \(total) items")
        let gap = atBottom ? clip.documentRect.maxY - clip.bounds.maxY : clip.bounds.minY - clip.documentRect.minY
        #expect(abs(gap) <= 1, "\(site) opened \(gap) points away from its starting edge")
    }

    @Test func openingAlfredBuildsTheEndOfHisThread() throws {
        let model = Models.typical()
        let thread = BenchmarkFixture.thread(projectPath: ThreadMessage.globalThread, count: 200)
        model.apply(.supervisorThread(thread))
        #expect(model.supervisorPanel.thread.count == 200)
        try check(SupervisorPanelThread(model: model, panel: model.supervisorPanel),
                  site: .alfredMessage, total: thread.count, atBottom: true)
    }

    /// Only the last message contains a code pane. Check the actual pane
    /// against its clip, since a lazy stack can estimate the right end while
    /// leaving the last message outside the window.
    // Include a power-of-two boundary in the history.
    @Test(arguments: [CardSurface.panel, .project], [120, 126])
    func newestMessageIsVisibleAfterOpeningResizingAndAppending(surface: CardSurface, count: Int) async throws {
        let path = surface == .panel ? ThreadMessage.globalThread : ProjectFixtures.path
        let thread = (0..<count).map { index in
            ThreadMessage(id: Fixtures.id(1_000 + index), projectPath: path, role: .supervisor,
                          body: String(repeating: "A status update. ", count: index % 20 + 1),
                          at: Fixtures.now, ideaId: nil)
        }
        func code(_ number: Int) -> ThreadMessage {
            ThreadMessage(id: Fixtures.id(number), projectPath: path, role: .supervisor,
                          body: "```swift\nlet value = \(number)\n```", at: Fixtures.now, ideaId: nil)
        }
        let messages = thread + [code(1_200)]
        let model = surface == .panel ? Models.supervisorPanel(thread: messages) :
            Models.projectPage(state: ProjectFixtures.state(thread: messages))
        let view: AnyView
        if surface == .panel {
            view = AnyView(SupervisorPanelThread(model: model, panel: model.supervisorPanel))
        } else {
            let page = try #require(model.projectPage)
            model.chooseProjectThread(true)
            view = AnyView(ProjectThreadColumn(model: model, page: page))
        }
        let window = PanelMotionTests.window(view, resizable: true)
        defer { window.close() }
        let scroll = try #require(PanelMotionTests.conversation(in: window))
        func visiblePanes() -> Int {
            window.contentView?.layoutSubtreeIfNeeded()
            return PanelMotionTests.all(NSScrollView.self, in: scroll.documentView).filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.bounds.intersects($0.visibleRect)
            }.count
        }
        func report() -> String {
            let panes = PanelMotionTests.all(NSScrollView.self, in: scroll.documentView)
            return "clip \(scroll.contentView.bounds), document \(scroll.contentView.documentRect), code panes \(panes.map { $0.convert($0.bounds, to: scroll.documentView) })"
        }
        let opened = await revealed { visiblePanes() == 1 }
        #expect(opened, "\(report())")
        window.setContentSize(CGSize(width: 520, height: 440))
        #expect(await revealed { visiblePanes() == 1 }, "\(report())")
        model.apply(.threadMessage(code(1_201)))
        #expect(await revealed { visiblePanes() == 2 }, "\(report())")
    }

    @Test func openingAProjectBuildsTheEndOfTheDiscussion() throws {
        let thread = BenchmarkFixture.thread(projectPath: ProjectFixtures.path, count: 200)
        let model = Models.projectPage(state: ProjectFixtures.state(ideas: [], thread: thread))
        let page = try #require(model.projectPage)
        #expect(page.thread.count == 200)
        try check(ScrollView { ProjectThreadView(model: model, page: page) }.defaultScrollAnchor(.bottom),
                  site: .projectMessage, total: thread.count, atBottom: true)
    }

    @Test func openingSuggestionsBuildsTheFirstScreenOfRows() throws {
        let items = (0..<50).map {
            SuggestionFixtures.item(.brewFormula, "formula-\($0)", title: "Update tool \($0)", detail: "1.0 → 1.1")
        }
        let (model, feed) = SuggestionRowLayoutTests.feed(items)
        #expect(model.suggestions.rows.count == 50)
        try check(ScrollView { feed }, site: .suggestionRow, total: items.count, atBottom: false)
    }

    @Test func keyboardSelectionRevealsALateSuggestionOnHome() async throws {
        let items = (0..<50).map {
            SuggestionFixtures.item(.brewFormula, "formula-\($0)", title: "Update tool \($0)", detail: "1.0 → 1.1",
                                    action: .runUpdate(command: SuggestionFixtures.brew))
        }
        let (model, _) = SuggestionRowLayoutTests.feed(items)
        let window = PanelReflowTests.window(HomeMain(model: model, hostLabel: "Studio"),
                                            size: CGSize(width: 940, height: 600), probe: RenderProbe())
        defer { window.close() }
        let scroll = try #require(PanelMotionTests.conversation(in: window))
        let feed = model.suggestions
        let last = try #require(feed.rows.last)
        try #require(last.command != nil)
        feed.takeKeyboard()
        feed.select(last.id)
        #expect(await revealed {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.minY > 1_000
        })
        let before = scroll.contentView.bounds.maxY
        model.handleSuggestionKey(.act, in: feed)
        try #require(feed.armed == last.id)
        let confirmation = SuggestionConfirmation(model: model, store: feed, row: last)
        let height = SuggestionRowLayoutTests.height(of: confirmation, width: scroll.bounds.width)
        #expect(await revealed {
            window.contentView?.layoutSubtreeIfNeeded()
            return scroll.contentView.bounds.maxY >= before + height - 1
        })
    }
}
