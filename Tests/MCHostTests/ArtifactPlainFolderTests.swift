import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// ART3: a project that is not a Git repository (a Codex session in a plain folder) still
/// lists the files it changed lately, and a Codex session's citations become artifacts the
/// laptop can read. The same checks hold: no secret, no symlink escape, nothing outside.
@Suite struct ArtifactPlainFolderTests {
    /// A plain folder: no `.git`, git refuses it, and its files have known ages.
    struct Folder {
        let base: URL
        var project: String { base.appendingPathComponent("followme").path }
        var home: String { base.appendingPathComponent("home").path }
        var outside: String { base.appendingPathComponent("outside").path }
        let now = Date()

        init() throws {
            base = URL(fileURLWithPath: realTemporaryDirectory()).appendingPathComponent("mc-plain-\(UUID().uuidString.prefix(8))")
            for dir in ["followme", "home", "outside"] {
                try FileManager.default.createDirectory(at: base.appendingPathComponent(dir), withIntermediateDirectories: true)
            }
            try write("index.html", "<html>follow</html>")
            try write("css/style.css", "body {}")
            try write("notes/old.md", "# old", age: 30 * 86_400)
            try write("node_modules/pkg/index.js", "x")
            try write(".cache/x.txt", "x")
            try write(".DS_Store", "x")
            try write("keys/id_ed25519.txt", "key")
            try write("a/b/c/d/e/deep.txt", "deep")
            try write("build/report.pdf", "%PDF")
            try Data("secret".utf8).write(to: URL(fileURLWithPath: outside + "/secret.html"))
            try FileManager.default.createSymbolicLink(atPath: project + "/escape.html", withDestinationPath: outside + "/secret.html")
        }

        func write(_ relative: String, _ text: String, age: TimeInterval = 60) throws {
            let url = URL(fileURLWithPath: project).appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }

        /// git answers as it does outside a repository.
        static let notARepository = ArtifactRunner { _, _ in
            ProcessResult(status: 128, stdout: Data(), stderr: Data("fatal: not a git repository".utf8))
        }

        func service(_ runner: ArtifactRunner = notARepository) -> ArtifactService {
            ArtifactService(ArtifactService.Configuration(
                gitRunner: runner, git: .fake, packRunner: runner, tempRoot: base.appendingPathComponent("packs"), home: home,
                clock: { Date() }))
        }

        func lister(_ runner: ArtifactRunner = notARepository, recent: Int = ArtifactLister.maxRecent) -> ArtifactLister {
            ArtifactLister(runner: runner, tools: .fake, home: home, maxBytes: 1 << 30, maxRecent: recent, now: { now })
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    static func items(_ replies: [ServerMessage]) -> [ArtifactInfo] {
        guard case .artifacts(_, let items)? = replies.first else { return [] }
        return items
    }

    // MARK: Listing a plain folder

    @Test func aPlainFolderListsItsRecentFilesWithoutSecretsEscapesOrHeavyFolders() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let items = await folder.lister().list(project: folder.project, pins: [])
        let recent = items.filter { $0.origin == .recentlyModified }
        #expect(Set(recent.map(\.relativePath)) == ["index.html", "css/style.css", "build/report.pdf"])
        #expect(recent.allSatisfy { $0.root == nil && $0.projectPath == folder.project })
        // A build output already listed as recent is not listed twice.
        #expect(items.filter { $0.relativePath == "build/report.pdf" }.count == 1)
        #expect(!items.contains { $0.origin == .changedInGit })
    }

    @Test func theRecentWalkIsBoundedByDepthAgeCountAndVisits() throws {
        let folder = try Folder()
        defer { folder.remove() }
        let found = ArtifactLister.recentFiles(folder.project, now: folder.now, limit: 100)
        #expect(!found.contains("a/b/c/d/e/deep.txt") && !found.contains("notes/old.md"))
        #expect(!found.contains { $0.hasPrefix("node_modules/") || $0.hasPrefix(".cache/") })
        // Newest first, at most `limit`.
        try folder.write("newest.md", "n", age: 1)
        #expect(ArtifactLister.recentFiles(folder.project, now: folder.now, limit: 1) == ["newest.md"])
        #expect(ArtifactLister.recentFiles(folder.base.appendingPathComponent("missing").path, now: folder.now, limit: 10).isEmpty)
        let many = folder.base.appendingPathComponent("followme/many")
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<(ArtifactLister.maxVisited + 5) {
            FileManager.default.createFile(atPath: many.appendingPathComponent("f\(index).txt").path, contents: nil)
        }
        #expect(ArtifactLister.recentFiles(folder.project, now: Date(), limit: .max).count <= ArtifactLister.maxVisited)
    }

    @Test func aGitRepositoryListsItsChangesNotTheRecentWalk() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let items = await folder.lister(.standard(paths: ["index.html"])).list(project: folder.project, pins: [])
        #expect(items.filter { $0.origin == .changedInGit }.map(\.relativePath) == ["index.html"])
        #expect(!items.contains { $0.origin == .recentlyModified })
        // A walk that finds nothing lists nothing.
        let none = await folder.lister(recent: 0).list(project: folder.project, pins: [])
        #expect(!none.contains { $0.origin == .recentlyModified })
    }

    // MARK: A Codex session end to end

    static let codexReply = """
    Done. I created [index.html](FOLDER/index.html) and [style.css](FOLDER/css/style.css:12); \
    the page loads `css/style.css#L1`. I also wrote [a copy](/tmp/followme-copy.html), \
    left `escape.html` and `keys/id_ed25519.txt` alone.
    """

    @Test func aCodexSessionsCitationsAreListedAndReadByTheirId() async throws {
        let folder = try Folder()
        defer { folder.remove() }
        let reply = Self.codexReply.replacingOccurrences(of: "FOLDER", with: folder.project)
        let roots = ArtifactRoots(project: folder.project) { MentionedPaths.extract(from: reply) }
        let service = folder.service()
        let items = Self.items(await service.list(sessionId: "codex", roots: roots))
        let mentioned = items.filter { $0.origin == .mentioned }.map(\.relativePath)
        // Outside the project, a symlink escape and a secret are never listed.
        #expect(mentioned == ["index.html", "css/style.css"] || mentioned == ["css/style.css", "index.html"])
        #expect(!items.contains { ["escape.html", "keys/id_ed25519.txt"].contains($0.relativePath) })
        let page = try #require(items.first { $0.relativePath == "index.html" })
        let read = await service.readChunk(
            client: UUID(), sessionId: "codex", roots: roots, artifactId: page.id, offset: 0, length: 1_024)
        #expect(read == [.artifactChunk(id: page.id, offset: 0, data: Data("<html>follow</html>".utf8), eof: true)])
        // An id the listing never gave is refused, so is the escape by its own id.
        let escape = await service.readChunk(
            client: UUID(), sessionId: "codex", roots: roots, artifactId: ArtifactInfo.id(for: "escape.html"), offset: 0, length: 1)
        #expect(escape.first.map { if case .artifactError(_, .notFound, _) = $0 { true } else { false } } == true)
    }
}
