import Darwin
import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// OPEN1: a session's agent opens a web page through `BROWSER` (`octopod-open`), which leaves
/// it in the session's drop folder. The host takes it from there and offers it to the clients
/// that read open requests; no browser opens on the Studio.
@Suite(.timeLimit(.minutes(1))) struct OpenDropTests {
    static let page = "https://claude.ai/artifact/5f0c2d4e-1b2a-4c3d-9e8f-0a1b2c3d4e5f"

    private func scratch() throws -> HostPaths {
        let root = URL(fileURLWithPath: realTemporaryDirectory()).appendingPathComponent("mc-open-" + UUID().uuidString.prefix(8))
        let paths = HostPaths(root: root)
        try paths.prepare()
        return paths
    }

    private func mode(_ path: String) -> mode_t {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & 0o7777 : 0
    }

    /// Runs the installed helper as an agent would: `$BROWSER <url>`.
    private func runHelper(_ paths: HostPaths, drop: String?, arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = paths.openHelper
        process.arguments = arguments
        process.environment = drop.map { ["OCTOPOD_OPEN_DROP": $0, "PATH": "/usr/bin:/bin"] } ?? ["PATH": "/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func theHelperIsInstalledAndPutBackWhenChanged() throws {
        let paths = try scratch()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        #expect(try paths.installOpenHelper())
        #expect(try String(contentsOf: paths.openHelper, encoding: .utf8) == OpenDrop.helperScript)
        #expect(mode(paths.openHelper.path) == 0o755)
        #expect(try paths.installOpenHelper() == false)
        try (OpenDrop.helperScript + "open \"$1\"\n").write(to: paths.openHelper, atomically: true, encoding: .utf8)
        #expect(try paths.installOpenHelper())
        #expect(try String(contentsOf: paths.openHelper, encoding: .utf8) == OpenDrop.helperScript)
    }

    @Test func whatTheHelperLeavesIsCollectedOnceAndRemoved() throws {
        let paths = try scratch()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try paths.installOpenHelper()
        let drop = OpenDrop(root: paths.openDropDir)
        let folder = try drop.folder(for: "s-1")
        #expect(mode(paths.openDropDir.path) == 0o700 && mode(folder.path) == 0o700)
        #expect(try runHelper(paths, drop: folder.path, arguments: [Self.page, "ignored"]) == 0)
        let found = drop.collect(keeping: ["s-1"])
        #expect(found == [OpenDrop.Found(sessionId: "s-1", url: Self.page)])
        #expect(drop.collect(keeping: ["s-1"]).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        // Without its folder or a URL the helper opens nothing and says so.
        #expect(try runHelper(paths, drop: nil, arguments: [Self.page]) != 0)
        #expect(try runHelper(paths, drop: folder.path, arguments: []) != 0)
        #expect(drop.collect(keeping: ["s-1"]).isEmpty)
    }

    @Test func aFolderIsMadeOnlyForASafeSessionId() throws {
        let paths = try scratch()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let drop = OpenDrop(root: paths.openDropDir)
        #expect(throws: HostPathsError.invalidSessionId) { try drop.folder(for: "../x") }
        #expect(throws: HostPathsError.invalidSessionId) { try drop.folder(for: "") }
        #expect(try drop.folder(for: "s-1") == drop.folder(for: "s-1"))
    }

    @Test func onlyRegularFilesOfTheRightShapeAreRead() throws {
        let paths = try scratch()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let drop = OpenDrop(root: paths.openDropDir)
        #expect(drop.collect(keeping: ["s-1"]).isEmpty)
        let folder = try drop.folder(for: "s-1")
        func put(_ name: String, _ text: String, in dir: URL = folder) throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        try put("a.url", Self.page + "\n")
        try put("b.tmp", "https://example.com/half-written")
        try put("c.url", String(repeating: "x", count: OpenRequests.maxURLBytes + 2))
        try put("d.url", "")
        try put("i.url", " \n")
        symlink("/etc/hosts", folder.appendingPathComponent("e.url").path)
        mkdir(folder.appendingPathComponent("f.url").path, 0o700)
        // Folders of sessions that are gone or that name none, and files beside the folders,
        // are never read: they are removed.
        let gone = try drop.folder(for: "s-gone")
        try put("a.url", "https://example.com/gone", in: gone)
        let odd = paths.openDropDir.appendingPathComponent("Not A Session")
        mkdir(odd.path, 0o700)
        try put("g.url", "https://example.com/odd", in: odd)
        try put("h.url", "https://example.com/beside", in: paths.openDropDir)
        let found = drop.collect(keeping: ["s-1"])
        // Too long or empty is dropped; whether the rest is a web page is the engine's check.
        #expect(found.map(\.url) == [Self.page])
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        // What was read or refused is gone (the link itself, never what it names); a file still being written stays.
        #expect(left == ["b.tmp", "f.url"])
        #expect(FileManager.default.fileExists(atPath: "/etc/hosts"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.openDropDir.path) == ["s-1"])
    }

    @Test func aSweepTakesAFewPerSessionAndDropsTheRest() throws {
        let paths = try scratch()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let drop = OpenDrop(root: paths.openDropDir)
        let folder = try drop.folder(for: "s-1")
        for index in 0..<(OpenDrop.maxPerSweep + 3) {
            try Data("https://example.com/\(index)".utf8).write(to: folder.appendingPathComponent("p\(index).url"))
        }
        #expect(drop.collect(keeping: ["s-1"]).count == OpenDrop.maxPerSweep)
        #expect(drop.collect(keeping: ["s-1"]).isEmpty)
    }

    @Test func sessionsGetTheHelperAsTheirBrowser() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let session = try h.addSession(status: .idle)
        let spec = try await h.engine.launchSpec(for: session, conversation: .new(id: session.id))
        let folder = h.paths.openDropDir.appendingPathComponent(session.id).path
        #expect(spec.environment["BROWSER"] == h.paths.openHelper.path)
        #expect(spec.environment["GH_BROWSER"] == h.paths.openHelper.path)
        #expect(spec.environment[OpenDrop.folderVariable] == folder)
        #expect(FileManager.default.fileExists(atPath: h.paths.openHelper.path))
        // A folder that cannot be made leaves the environment as it was.
        try FileManager.default.removeItem(at: h.paths.openDropDir)
        try Data().write(to: h.paths.openDropDir)
        let plain = try await h.engine.launchSpec(for: session, conversation: .new(id: session.id))
        #expect(plain.environment["BROWSER"] == nil && plain.environment[OpenDrop.folderVariable] == nil)
    }

    @Test func aStoreThatCannotListTheSessionsTakesNothing() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        _ = try h.addSession(id: "s-1", status: .idle)
        let file = try OpenDrop(root: h.paths.openDropDir).folder(for: "s-1").appendingPathComponent("a.url")
        try Data(Self.page.utf8).write(to: file)
        try h.store.rawDatabase.execute("ALTER TABLE sessions RENAME TO gone")
        await h.engine.offerOpenedPages()
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    static func requests(_ recorder: StreamRecorder) -> [OpenPageRequest] {
        recorder.messages.compactMap { if case .openRequest(let request) = $0 { request } else { nil } }
    }

    @Test func onlyClientsThatReadThemHearARequestOfAKnownSession() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        _ = try h.addSession(id: "s-1", status: .idle)
        let reader = StreamRecorder(await h.engine.subscribe(from: nil, features: [.openRequests]))
        let older = await h.subscribe()
        let drop = OpenDrop(root: h.paths.openDropDir)
        try Data(Self.page.utf8).write(to: try drop.folder(for: "s-1").appendingPathComponent("a.url"))
        try Data("file:///etc/passwd".utf8).write(to: try drop.folder(for: "s-1").appendingPathComponent("b.url"))
        try Data("https://example.com/gone".utf8).write(to: try drop.folder(for: "s-gone").appendingPathComponent("a.url"))
        let relay = Task { await h.engine.relayOpenRequests(every: .milliseconds(10)) }
        #expect(await eventually { Self.requests(reader).count == 1 })
        #expect(Self.requests(reader).first?.url == Self.page && Self.requests(reader).first?.sessionId == "s-1")
        #expect(Self.requests(older).isEmpty)
        #expect(await eventually { !FileManager.default.fileExists(atPath: h.paths.openDropDir.appendingPathComponent("s-gone").path) })
        reader.cancel()
        #expect(await eventually { await h.engine.openReaders.isEmpty })
        relay.cancel()
        await relay.value
        older.cancel()
    }
}
