import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// ART2: the project page's Artifacts tab (⌘7), the newest artifacts across the project's
/// sessions, and ⌥⌘A, the open session's Artifacts panel.
@MainActor
@Suite(.snapshots(record: .missing))
struct ProjectArtifactsTabTests {
    typealias F = ProjectFixtures

    static func row(_ id: String, age: TimeInterval) -> SessionRowModel {
        SessionRowModel(Fixtures.session(id, project: "docs-site", status: .idle, age: age, task: "Task " + id))
    }

    static func item(_ path: String, age: TimeInterval, kind: ArtifactKind = .markdown, project: String = "/Users/me/code/docs-site") -> ArtifactInfo {
        ArtifactInfo(
            projectPath: project, relativePath: path, kind: kind, sizeBytes: 100, modifiedAt: Fixtures.now.addingTimeInterval(-age),
            isDirectory: false, origin: .changedInGit)
    }

    // MARK: The rows

    @Test func rowsAreTheNewestFilesOfTheSessionsEachOnce() {
        let recent = Self.row("s-1", age: 10)
        let older = Self.row("s-2", age: 500)
        let listings = [
            "s-1": [Self.item("a.md", age: 300), Self.item("b.md", age: 60)],
            // The same checkout: a.md is s-1's; c.md is only here; a second b.md in a worktree.
            "s-2": [Self.item("a.md", age: 300), Self.item("c.md", age: 60), Self.item("b.md", age: 5, project: "/wt/docs-site")],
        ]
        let rows = ProjectArtifacts.rows([older, recent], listings: listings)
        #expect(rows.map(\.artifact.relativePath) == ["b.md", "b.md", "c.md", "a.md"])
        #expect(rows.map(\.sessionId) == ["s-2", "s-1", "s-2", "s-1"])
        #expect(rows[0].sessionName == older.name)
        #expect(rows[0].id == "s-2/" + rows[0].artifact.id)
        #expect(ProjectArtifacts.rows([recent], listings: [:]).isEmpty)
    }

    @Test func onlyTheMostRecentSessionsAreListedAndRowsAreCapped() {
        let sessions = (0..<(ProjectArtifacts.maxSessions + 2)).map { Self.row("s-\($0)", age: TimeInterval($0)) }
        let listed = ProjectArtifacts.listed(sessions)
        #expect(listed.count == ProjectArtifacts.maxSessions && listed.first?.id == "s-0")
        let many = (0..<(ProjectArtifacts.maxShown + 5)).map { Self.item("f\($0).md", age: TimeInterval($0)) }
        #expect(ProjectArtifacts.rows(sessions, listings: ["s-0": many]).count == ProjectArtifacts.maxShown)
        let sent = SentMessages()
        let model = AppModel()
        model.onSend = { sent.record($0) }
        model.artifacts.refresh(sessions: sessions)
        #expect(sent.all.count == ProjectArtifacts.maxSessions)
        #expect(model.artifacts.isLoading(sessions))
        model.apply(.artifacts(sessionId: "s-0", items: []))
        #expect(model.artifacts.isLoading(sessions))
        for session in listed { model.apply(.artifacts(sessionId: session.id, items: [])) }
        #expect(!model.artifacts.isLoading(sessions))
    }

    // MARK: The tab

    static func page(listed: Bool = true) -> AppModel {
        let model = Models.projectPage()
        model.selectProjectTab(.artifacts)
        if listed {
            model.apply(.artifacts(sessionId: "s-c04e", items: [
                item("docs/report.html", age: 120), item("notes/plan.md", age: 30), item("build/app.zip", age: 4_000, kind: .archive),
            ]))
        }
        return model
    }

    @Test func theTabCountsListsAndOpens() throws {
        let sent = SentMessages()
        let model = Self.page(listed: false)
        model.onSend = { sent.record($0) }
        #expect(ProjectArtifactsTab.count(model: model) == nil)
        let tab = ProjectArtifactsTab(model: model, isLocal: false)
        tab.refresh()
        #expect(sent.all == [.listArtifacts(sessionId: "s-c04e")])
        tab.openSelected()
        model.apply(.artifacts(sessionId: "s-c04e", items: [Self.item("notes/plan.md", age: 30)]))
        #expect(ProjectArtifactsTab.count(model: model) == "1")
        #expect(ProjectTabBar.count(.artifacts, model: model, page: try #require(model.projectPage)) == "1")
        #expect(tab.selected(tab.rows)?.artifact.relativePath == "notes/plan.md")
        // A preview from a row opens in the tab's sheet; closing it clears it.
        #expect(!tab.isPreviewing.wrappedValue)
        model.artifacts.openPreview(Self.item("notes/plan.md", age: 30), sessionId: "s-c04e", isLocal: true, inline: true)
        #expect(tab.isPreviewing.wrappedValue)
        #expect(renderPNG(NSHostingController(rootView: tab.previewSheet()), size: ArtifactsPanel.size) != nil)
        tab.isPreviewing.wrappedValue = true
        tab.isPreviewing.wrappedValue = false
        #expect(model.artifacts.preview == nil)
        #expect(renderPNG(NSHostingController(rootView: tab.previewSheet()), size: ArtifactsPanel.size) != nil)
        tab.closePreview()
    }

    @Test func commandOOnTheTabOpensTheSelectedRow() {
        let model = Self.page()
        let studio = ProjectArtifactsTab(model: model, isLocal: true)
        // The newest first.
        #expect(studio.selected(studio.rows)?.artifact.relativePath == "notes/plan.md")
        // ⌘O on an archive opens nothing (only documents open; the app model's opener is the
        // real workspace, which a test never reaches).
        model.artifacts.selectedKey = studio.rows.last?.id
        #expect(studio.selected(studio.rows)?.artifact.relativePath == "build/app.zip")
        studio.openSelected()
        #expect(model.artifacts.opens.isEmpty && model.artifacts.tasks.isEmpty)
    }

    @Test func theTab() {
        let model = Self.page()
        model.artifacts.selectedKey = ProjectArtifacts.rows(model.projectPageSessions, listings: model.artifacts.listings).first?.id
        assertAppearances(of: ProjectPageSnapshotTests.window(model), size: SnapshotSize.window, named: "project-artifacts")
    }

    @Test func theTabEmptyLoadingAndWithANotice() {
        let model = Self.page(listed: false)
        assertAppearances(of: ProjectArtifactsTab(model: model, isLocal: true), size: CGSize(width: 600, height: 300), named: "project-artifacts-empty")
        model.artifacts.refresh(sessions: model.projectPageSessions)
        model.artifacts.apply(.artifactError(id: "x", code: .refused, message: "outside the project"))
        assertAppearances(of: ProjectArtifactsTab(model: model, isLocal: true), size: CGSize(width: 600, height: 300), named: "project-artifacts-loading")
    }

    // MARK: ⌥⌘A

    @Test func optionCommandATogglesTheSessionsPanel() {
        let model = Models.typical()
        #expect(!model.perform(.openArtifacts, isCommandChord: true))
        model.openLiveView(sessionId: "s-c04e")
        #expect(model.perform(.openArtifacts, isCommandChord: true))
        #expect(model.artifacts.panelSessionId == "s-c04e")
        #expect(model.perform(.openArtifacts, isCommandChord: true))
        #expect(model.artifacts.panelSessionId == nil)
        #expect(model.handle(KeyInput(key: "a", modifiers: [.option, .command])))
        #expect(model.artifacts.panelSessionId == "s-c04e")
        #expect(model.toggleArtifactsPanel())
        #expect(ShortcutCatalog.hint(for: .openArtifacts) == "⌥⌘A")
        #expect(KeyIntent.userActions.contains(.openArtifacts))
        // Under another sheet it waits.
        model.open(.usage, sessionId: "s-c04e")
        #expect(model.hasOpenSheet)
        #expect(!model.toggleArtifactsPanel())
    }

    @Test func theMenuCommandOpensThePanel() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let model = SwitchFixtures.model()
        let shell = AppShell(environment: rig.environment(), model: model)
        model.openLiveView(sessionId: "s-a111")
        CommandActions(shell: shell).openArtifacts()
        #expect(model.artifacts.panelSessionId == "s-a111")
        await shell.shutdown()
    }

    @Test func theMoreMenusSheetFollowsTheModel() throws {
        let model = Models.typical()
        let session = try #require(model.sessions.first { $0.id == "s-c04e" }.map(SessionRowModel.init))
        let button = SessionMoreButton(model: model, session: session, isLocal: true)
        #expect(!button.isShowingArtifacts.wrappedValue)
        model.artifacts.panelSessionId = "s-c04e"
        #expect(button.isShowingArtifacts.wrappedValue)
        button.isShowingArtifacts.wrappedValue = true
        button.isShowingArtifacts.wrappedValue = false
        #expect(model.artifacts.panelSessionId == nil)
    }
}
