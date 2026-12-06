import AppKit
import MCClient
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// OPEN1: a page a session's agent opens shows as a chip in the conversation, on the Mac in
/// use, and opens there only on a click. Claude's artifact links in a tool's output open too.
@MainActor
@Suite(.snapshots(record: .missing))
struct OpenPagesTests {
    static let artifact = "https://claude.ai/artifact/5f0c2d4e-1b2a-4c3d-9e8f-0a1b2c3d4e5f"

    static func request(_ url: String = artifact, session: String = "s-7f3a") -> OpenPageRequest {
        OpenPageRequest(sessionId: session, url: url)!
    }

    @Test func aRequestShowsUntilItIsOpenedOrDismissed() {
        let opener = RecordingOpener()
        let model = OpenPagesModel(opener: opener)
        let first = Self.request()
        let second = Self.request("https://example.com/report")
        model.apply(.openRequest(first))
        model.apply(.openRequest(second))
        // The same page again replaces the older chip; another session's stays its own.
        let again = Self.request()
        model.apply(.openRequest(again))
        model.apply(.openRequest(Self.request(session: "s-other")))
        #expect(model.requests(for: "s-7f3a").map(\.id) == [second.id, again.id])
        // Nothing opened on its own.
        #expect(opener.opened.isEmpty)
        model.open(again)
        #expect(opener.opened == [URL(string: Self.artifact)!])
        model.dismiss(second)
        #expect(model.requests(for: "s-7f3a").isEmpty)
        model.apply(.event(seq: 1, .sessionRemoved(id: "s-other")))
        #expect(model.requests(for: "s-other").isEmpty)
        model.apply(.pong(nonce: 1))
    }

    @Test func onlyAFewNewestStayAndAForgedOneIsRefused() throws {
        let opener = RecordingOpener()
        let model = OpenPagesModel(opener: opener)
        for index in 0..<(OpenPagesModel.maxPerSession + 2) {
            model.apply(.openRequest(Self.request("https://example.com/\(index)")))
        }
        #expect(model.requests(for: "s-7f3a").map(\.url).first == "https://example.com/2")
        #expect(model.requests(for: "s-7f3a").count == OpenPagesModel.maxPerSession)
        let json = String(decoding: try JSONEncoder().encode(Self.request(session: "s-x")), as: UTF8.self)
            .replacingOccurrences(of: "https:", with: "file:")
        let forged = try JSONDecoder().decode(OpenPageRequest.self, from: Data(json.utf8))
        model.apply(.openRequest(forged))
        model.open(forged)
        #expect(model.requests(for: "s-x").isEmpty && opener.opened.isEmpty)
    }

    @Test func theChipSaysWhatTheAgentWantsToOpen() {
        let view = Canvas(alignment: .top) {
            VStack(spacing: Metrics.sm) {
                OpenPageChip(request: Self.request(), onOpen: {}, onDismiss: {})
                OpenPageChip(request: Self.request("https://example.com/" + String(repeating: "long-path/", count: 12)), onOpen: {}, onDismiss: {})
            }
        }
        assertAppearances(of: view, size: CGSize(width: 880, height: 140), named: "open-page-chips")
        #expect(OpenPageText.title(Self.request()) == "The agent wants to open claude.ai/artifact/5f0c2d4e-1b2a-4c3d-9e8f-0a1b2c3d4e5f")
    }

    @Test func theChipsButtonsReachTheModel() {
        let opener = RecordingOpener()
        let model = OpenPagesModel(opener: opener)
        model.apply(.openRequest(Self.request()))
        let chips = OpenPageChips(model: model, sessionId: "s-7f3a")
        #expect(renderPNG(NSHostingController(rootView: chips), size: CGSize(width: 880, height: 100)) != nil)
        chips.chip(for: Self.request()).onDismiss()
        let kept = Self.request("https://example.com/x")
        model.apply(.openRequest(kept))
        chips.chip(for: kept).onOpen()
        #expect(opener.opened == [URL(string: "https://example.com/x")!])
    }

    @Test func theSessionViewShowsTheChips() {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: Fixtures.sessions, pending: [])))
        model.show(.sessions)
        model.select(session: "s-7f3a")
        model.apply(.openRequest(Self.request()))
        #expect(model.openPages.requests(for: "s-7f3a").count == 1)
        let session = try? #require(model.selectedSession)
        guard let session else { return }
        let view = SessionView(model: model, session: session, host: nil)
        #expect(renderPNG(NSHostingController(rootView: view), size: CGSize(width: 900, height: 700)) != nil)
    }

    // MARK: Claude's artifact links

    @Test func artifactLinksInAToolsOutputAreFound() {
        let text = """
            Published: https://claude.ai/artifact/abc-123?x=1 and https://claude.ai/code/artifact/0f9e8d7c.
            Again https://claude.ai/artifact/abc-123?x=1, not https://claude.ai/chat/1 or https://evil.example/artifact/1
            nor https://claude.ai.evil.example/artifact/2
            """
        #expect(ArtifactLinks.find(in: text).map(\.absoluteString) == [
            "https://claude.ai/artifact/abc-123?x=1", "https://claude.ai/code/artifact/0f9e8d7c",
        ])
        #expect(ArtifactLinks.find(in: nil).isEmpty)
        let many = (0..<9).map { "https://claude.ai/artifact/a\($0)" }.joined(separator: " ")
        #expect(ArtifactLinks.find(in: many).count == ArtifactLinks.maxLinks)
        #expect(ArtifactLinks.label(URL(string: "https://claude.ai/code/artifact/0f9e8d7c")!) == "Open claude.ai/code/artifact/0f9e8d7c")
    }

    @Test func aToolsDetailOffersItsArtifactLinks() {
        let call = ToolCallRow(ToolCall(
            toolUseId: "toolu-art", name: "Artifact", summary: "publish report.html",
            detail: "Published https://claude.ai/artifact/5f0c2d4e", status: .succeeded, durationMs: 900))
        assertAppearances(
            of: Canvas { ToolDetailView(call: call).background(Palette.surface) },
            size: CGSize(width: 560, height: 240),
            named: "tool-detail-artifact-link")
    }

    @Test func artifactLinksInARepliesAreClickable() {
        let blocks = MD.render("Done: https://claude.ai/artifact/5f0c2d4e and https://claude.ai/code/artifact/0f9e.")
        #expect(MD.links(blocks) == ["https://claude.ai/artifact/5f0c2d4e", "https://claude.ai/code/artifact/0f9e"])
    }
}
