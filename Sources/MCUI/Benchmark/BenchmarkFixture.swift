import Foundation
import MCProtocol

/// The Studio benchmark's own data (`--benchmark-fixture`, PERF2): three projects, eight idle
/// conversations of different lengths, a Supervisor thread and project threads, all made up
/// here and the same on every run. Nothing of it comes from a host or the owner's data.
enum BenchmarkFixture {
    /// The projects' folders. They need not exist: nothing reads them.
    static let projectPaths = ["/benchmark/octopod", "/benchmark/website", "/benchmark/tools"]
    /// Each conversation's length in timeline items, longest first.
    static let lengths = [600, 420, 300, 200, 140, 90, 50, 24]
    /// A fixed moment, so every run lays out the same times.
    static let epoch = Date(timeIntervalSince1970: 1_780_000_000)

    static var projects: [ProjectInfo] {
        projectPaths.map { ProjectInfo(name: CardTextName.of($0), path: $0, hasGit: false) }
    }

    static func sessionId(_ index: Int) -> String {
        "bench-\(index)"
    }

    static var sessions: [SessionInfo] {
        lengths.indices.map { index in
            SessionInfo(
                id: sessionId(index), name: "bench-\(index)", projectPath: projectPaths[index % projectPaths.count],
                status: .idle, lastActivity: epoch.addingTimeInterval(Double(-index * 600)),
                task: "Benchmark conversation \(index + 1)", agent: index % 3 == 2 ? .codex : .claude,
                model: index % 3 == 2 ? "gpt-5" : "opus", contextUsedPercent: Double(10 + index * 7),
                costUSD: Double(lengths[index]) / 100, title: "Benchmark conversation \(index + 1)", drive: .structured)
        }
    }

    /// The conversation of `id`, or nil for a session that is not the fixture's.
    static func timeline(of id: String) -> [TimelineItem]? {
        guard id.hasPrefix("bench-"), let index = Int(id.dropFirst("bench-".count)), lengths.indices.contains(index) else {
            return nil
        }
        return (0..<lengths[index]).map { item(index: $0, session: index) }
    }

    /// One item: a turn is a prompt, a reply, two tool calls, a longer reply with Markdown and
    /// code, and now and then a plan or a notice.
    static func item(index: Int, session: Int) -> TimelineItem {
        let id = "s\(session)-i\(index)"
        let at = epoch.addingTimeInterval(Double(index * 20 - 100_000))
        let turn = index / 6
        switch index % 6 {
        case 0:
            return TimelineItem(id: id, at: at, kind: .userMessage(text: prompts[turn % prompts.count]))
        case 1:
            return TimelineItem(id: id, at: at, kind: .assistantText(text: "Looking at `Sources/Module\(turn)/File.swift` first."))
        case 2:
            return TimelineItem(id: id, at: at, kind: .toolCall(ToolCall(
                toolUseId: id, name: "Read", summary: "Sources/Module\(turn)/File.swift", status: .succeeded, durationMs: 40,
                filePath: "Sources/Module\(turn)/File.swift")))
        case 3:
            return TimelineItem(id: id, at: at, kind: .toolCall(ToolCall(
                toolUseId: id, name: "Bash", summary: "swift test --filter Module\(turn)Tests",
                detail: "Test run with \(turn + 12) tests passed after 3.2 seconds.", status: .succeeded, durationMs: 3_200)))
        case 4 where turn % 5 == 4:
            return TimelineItem(id: id, at: at, kind: .plan([
                PlanStep(title: "Read the module", state: .done), PlanStep(title: "Change the layout", state: .active),
                PlanStep(title: "Run the tests", state: .pending),
            ]))
        case 4 where turn % 7 == 6:
            return TimelineItem(id: id, at: at, kind: .notice(text: "Conversation compacted"))
        case 4:
            return TimelineItem(id: id, at: at, kind: .toolCall(ToolCall(
                toolUseId: id, name: "Edit", summary: "Sources/Module\(turn)/File.swift", status: .succeeded, durationMs: 12,
                filePath: "Sources/Module\(turn)/File.swift", linesAdded: 4 + turn % 9, linesRemoved: turn % 4)))
        default:
            return TimelineItem(id: id, at: at, kind: .assistantText(text: reply(turn)))
        }
    }

    static let prompts = [
        "Can you look at why the list jumps when a new row arrives?",
        "Please make the sidebar remember its width, and add a test for it.",
        "The build is slow again. Find what changed and fix it.",
        "Write the release notes for this week, in plain sentences.",
        "Short one: rename `ItemRow` to `EntryRow` everywhere.",
    ]

    /// A reply of several paragraphs, a list and a code block: what Markdown layout costs.
    static func reply(_ turn: Int) -> String {
        """
        ## Step \(turn + 1)

        I changed **three** things. The row now keeps its height while its text loads, so the \
        list no longer jumps; the measuring happens once per width, not once per frame; and the \
        cache is dropped when the font size changes.

        - `RowHeightCache` holds the last width and the heights measured at it.
        - The list asks it before laying a row out, and tells it when a row's text changes.
        - Tests cover a width change, a font change and a row that grows.

        ```swift
        func height(of row: Row, width: CGFloat) -> CGFloat {
            if width != lastWidth { heights.removeAll(); lastWidth = width }
            return heights[row.id] ?? measure(row, width: width)
        }
        ```

        All \(40 + turn) tests pass. The next step is the scroll position after a resize.
        """
    }

    /// The Supervisor's global thread: a few exchanges.
    static var supervisorThread: [ThreadMessage] {
        thread(projectPath: ThreadMessage.globalThread, count: 12)
    }

    static func projectState(_ path: String) -> ProjectSupervisorState {
        ProjectSupervisorState(projectPath: path, summary: nil, ideas: [], thread: thread(projectPath: path, count: 8), busy: false)
    }

    static func thread(projectPath: String, count: Int) -> [ThreadMessage] {
        (0..<count).map { index in
            ThreadMessage(
                id: uuid(index, salt: projectPath.utf8.count), projectPath: projectPath,
                role: index.isMultiple(of: 2) ? .user : .supervisor,
                body: index.isMultiple(of: 2) ? prompts[index / 2 % prompts.count] : reply(index),
                at: epoch.addingTimeInterval(Double(index * 60 - 50_000)), ideaId: nil)
        }
    }

    /// A fixed UUID per index, so the same thread has the same ids on every run.
    static func uuid(_ index: Int, salt: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%06X%06X", salt & 0xFFFFFF, index & 0xFFFFFF))!
    }
}

/// The projects' names, as a host would give them: the folder's last part.
enum CardTextName {
    static func of(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

/// Stands in for the host while the benchmark runs on its fixture: it answers what the views
/// ask for (a conversation, a project page, the Supervisor thread) from `BenchmarkFixture`,
/// on the next turn of the main actor, as a link would. Everything else is dropped.
@MainActor
final class BenchmarkFixtureHost {
    private let deliver: @MainActor (ServerMessage) -> Void
    /// How many messages the views sent (a count, so a long run holds nothing more).
    private(set) var received = 0

    init(deliver: @escaping @MainActor (ServerMessage) -> Void) {
        self.deliver = deliver
    }

    /// What the host knows at once: the projects and the sessions.
    var opening: [ServerMessage] {
        [.projects(BenchmarkFixture.projects), .event(seq: 1, .snapshot(sessions: BenchmarkFixture.sessions, pending: []))]
    }

    /// The answer to `message`, if the fixture has one.
    static func answer(to message: ClientMessage) -> ServerMessage? {
        switch message {
        case .watchTimeline(let id, let after):
            BenchmarkFixture.timeline(of: id).map { timeline(id, $0, after: after) }
        case .openProject(let path):
            .projectState(BenchmarkFixture.projectState(path))
        case .openSupervisor:
            .supervisorThread(BenchmarkFixture.supervisorThread)
        default:
            nil
        }
    }

    /// As the host answers `watchTimeline`: what follows `after`, or all of it, reset, when
    /// `after` is nil or not in the conversation.
    static func timeline(_ id: String, _ items: [TimelineItem], after: String?) -> ServerMessage {
        guard let after, let index = items.firstIndex(where: { $0.id == after }) else {
            return .timeline(sessionId: id, items: items, reset: true)
        }
        return .timeline(sessionId: id, items: Array(items[(index + 1)...]), reset: false)
    }

    private var pages: [String: TimelinePage] = [:]
    private var request = 0

    /// Preparation is outside measured transitions. Keep just the bounded replies,
    /// never full transcripts on the UI actor. Other sessions reuse the three sizes.
    func prepareReplay() async {
        pages = await Task.detached {
            var result: [String: TimelinePage] = [:]
            for index in BenchmarkFixture.lengths.indices {
                let lengths = BenchmarkFixture.replayLengths
                let replay = BenchmarkFixture.replay(
                    session: index, count: lengths[index % lengths.count], roundTrip: 0, watch: UUID())
                if case .timelinePage(let id, _, let page)? = replay.first?.message { result[id] = page }
            }
            return result
        }.value
    }

    func receive(_ message: ClientMessage) {
        received += 1
        if case .watchTimelinePage(let id, let watch, let cursor, let earlier) = message,
           let page = pages[id], case .tail(let revision, _, _) = page {
            // A warm watch of an unchanged fixture has no changes. Deliberately keep
            // in-flight cold answers on switch so the generation guard is exercised.
            let response: TimelinePage
            if earlier {
                guard let cursor, cursor.revision == revision,
                      let older = BenchmarkFixture.earlierPage(sessionID: id, before: cursor.first) else { return }
                response = older
            } else {
                guard cursor?.revision != revision else { return }
                response = page
            }
            let delay = [0, 50, 150][request % 3]
            request += 1
            let deliver = deliver
            Task { @MainActor in
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                deliver(.timelinePage(sessionId: id, watch: watch, page: response))
            }
            return
        }
        guard let answer = Self.answer(to: message) else { return }
        let deliver = deliver
        Task { @MainActor in deliver(answer) }
    }
}

extension BenchmarkFixture {
    /// Synthetic link time in milliseconds. Adjacent batches can arrive in a burst.
    struct Delivery {
        let at: Int
        let message: ServerMessage
    }

    static let replayLengths = [600, 2_000, 5_000]

    /// Both directions count bytes using the wire format, including its newline.
    static func encodedSize(of item: TimelineItem) -> Int {
        (try? LineCodec.encode(item).count) ?? 0
    }

    /// Generate just the preceding page, using the same stable IDs and byte budget.
    static func earlierPage(sessionID: String, before: String) -> TimelinePage? {
        guard let session = lengths.indices.first(where: { sessionId($0) == sessionID }),
              let end = Int(before.dropFirst("s\(session)-i".count)), before == "s\(session)-i\(end)",
              (0..<replayLengths[session % replayLengths.count]).contains(end) else { return nil }
        var batch: [TimelineItem] = []
        var bytes = 0
        for index in (0..<end).reversed() {
            let item = item(index: index, session: session)
            let size = encodedSize(of: item)
            if !batch.isEmpty && (batch.count == 256 || bytes + size > 32 * 1_024) { break }
            batch.append(item)
            bytes += size
        }
        return .earlier(before: before, items: Array(batch.reversed()), hasEarlier: batch.count < end)
    }

    /// Use exactly the same uneven transcript and delivery clock for both protocols.
    /// The last reply is taller than a window. No fixture reads a real session.
    static func replay(session: Int, count: Int, roundTrip: Int, watch: UUID?) -> [Delivery] {
        let id = sessionId(session)
        var items = (0..<(count - 1)).map { item(index: $0, session: session) }
        items.append(TimelineItem(id: "s\(session)-i\(count - 1)", at: epoch,
                                  kind: .assistantText(text: String(repeating: reply(count), count: 10))))
        let gaps = [100, 0, 150, 50]
        var elapsed = roundTrip
        var result: [Delivery] = []
        var batch: [TimelineItem] = []
        var bytes = 0
        for item in watch == nil ? items : Array(items.reversed()) {
            let size = encodedSize(of: item)
            if !batch.isEmpty && (batch.count == 256 || bytes + size > 32 * 1_024) {
                if watch != nil { break }
                result.append(Delivery(at: elapsed, message: .timeline(sessionId: id, items: batch, reset: result.isEmpty)))
                elapsed += gaps[(result.count - 1) % gaps.count]
                bytes = 0
                batch = []
            }
            batch.append(item)
            bytes += size
        }
        if let watch {
            let page = TimelinePage.tail(revision: uuid(session, salt: count), items: Array(batch.reversed()), hasEarlier: batch.count < count)
            return [Delivery(at: elapsed, message: .timelinePage(sessionId: id, watch: watch, page: page))]
        }
        result.append(Delivery(at: elapsed, message: .timeline(sessionId: id, items: batch, reset: result.isEmpty)))
        return result
    }
}
