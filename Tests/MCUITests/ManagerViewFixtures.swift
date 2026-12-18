import AppKit
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

@MainActor
extension ManagerViewTests {
    var inspect: ClientMessage { .manageSupervisor(.inspect, revision: ManagerState().revision) }

    @Test func aProposedPlanResolvesTheCheckoutAndShowsDependenciesBeforeApproval() throws {
        let model = makeModel()
        model.apply(.managerState(populatedState()))
        let plan = "Plan\n/list\ngallery claude Test indexing\ngallery codex after=1 Review docs"
        model.apply(.supervisorThread([SupervisorPanelFixtures.global(2, .supervisor, plan)]))
        let offer = try #require(model.latestManagerOffer)
        #expect(offer.label == "Review plan…")
        model.reviewManagerOffer(offer)
        let preview = try #require(model.managerRequest)
        #expect(preview.revision == revision)
        #expect(preview.summary.contains("1. /fixture/gallery · claude"))
        #expect(preview.summary.contains("2. /fixture/gallery · codex · after 1"))
        #expect(preview.command == .assignList([
            ManagerTask(project: "/fixture/gallery", objective: "Test indexing", agent: .claude),
            ManagerTask(project: "/fixture/gallery", objective: "Review docs", agent: .codex, after: [1]),
        ]))
        #expect(sent.all.isEmpty)
    }

    func appears(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if ready() { return true }
            try? await Task.sleep(for: MainActorWait.pause)
        }
        return ready()
    }

    func makeModel() -> AppModel {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.apply(.connected)
        model.apply(hostFeatures: [.developmentManager])
        var state = ManagerState()
        state.mode = .active
        state.revision = revision
        model.apply(.managerState(state))
        model.onSend = { [sent] in sent.record($0) }
        return model
    }

    func elements(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { elements($0) }
    }

    func populatedState() -> ManagerState {
        var state = ManagerState()
        state.revision = revision
        state.mode = .active
        var checkout = StudioResource(path: "/fixture/gallery", identity: "gallery", evidence: ["Package.swift"],
                                      repository: true, lastSeen: Fixtures.now)
        checkout.status = .managed
        checkout.provider = true
        var local = StudioResource(path: "/fixture/local", identity: "local", evidence: ["Package.swift"],
                                   repository: true, lastSeen: Fixtures.now)
        local.status = .managed
        state.inventory = StudioInventory()
        state.inventory?.resources = [local, checkout]
        state.learned = ["Show test results"]
        state.recentEvents = ["Worker returned to owner"]
        var job = ManagerAssignment(project: checkout.path, objective: "Fix the gallery", agent: .codex, id: Fixtures.id(742))
        job.phase = .ownerHold
        job.worker = "worker"
        job.candidate = "abc123"
        job.reason = "Please review"
        state.jobs = [job]
        state.mcpReports = [
            .init(assignment: job.id, session: "worker", text: "Running tests", result: false),
            .init(assignment: job.id, session: "worker", text: "Tests passed", result: true),
        ]
        return state
    }

    func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.layoutSubtreeIfNeeded()
        return elements(root).compactMap { $0 as? T }
    }

    var destinations: [String] {
        ["Sessions", "Work", "Memory & updates", "Activity", "Advanced", "Authority", "Studio", "Services", "Deploy", "MCP"]
    }

    func sidebar(in root: NSView) async throws -> NSTableView {
        func navigation() -> NSTableView? {
            views(NSTableView.self, in: root).first { $0.style == .sourceList }
        }
        try #require(await appears { navigation() != nil }, "Manager sidebar")
        return try #require(navigation())
    }

    @discardableResult
    func selectSection(_ title: String, in root: NSView) async throws -> NSView {
        let list = try await sidebar(in: root)
        let index = try #require(destinations.firstIndex(of: title))
        if index >= list.numberOfRows {
            try await toggleAdvanced(in: list)
        }
        list.selectRowIndexes([index], byExtendingSelection: false)
        await Task.yield()
        try #require(await appears { list.selectedRow == index }, "Selecting \(title)")
        func detail() -> NSView? {
            views(NSScrollView.self, in: root).first { scroll in
                guard scroll !== list.enclosingScrollView else { return false }
                var view: NSView? = scroll
                while let node = view {
                    if node.isHidden || node.alphaValue == 0 { return false }
                    view = node.superview
                }
                return true
            }
        }
        try #require(await appears { detail() != nil })
        return try #require(detail())
    }

    func toggleAdvanced(in list: NSTableView) async throws {
        let expanded = list.numberOfRows == destinations.count
        let outline = try #require(list as? NSOutlineView)
        let item = try #require(outline.item(atRow: 4))
        if expanded { outline.collapseItem(item) } else { outline.expandItem(item) }
        try #require(await appears { list.numberOfRows == (expanded ? 5 : destinations.count) })
    }

    func selectWorkProject(_ name: String, in work: NSView) async throws {
        func picker() -> NSSegmentedControl? {
            views(NSSegmentedControl.self, in: work).first { $0.label(forSegment: 0) == "Choose a project" }
        }
        try #require(await appears { picker() != nil })
        let field = try #require(picker())
        let index = try #require((0..<field.segmentCount).first { field.label(forSegment: $0) == name })
        field.selectedSegment = index
        #expect(field.sendAction(field.action, to: field.target))
        await Task.yield()
    }
}
