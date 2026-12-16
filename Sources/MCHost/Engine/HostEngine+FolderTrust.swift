import Foundation
import MCProtocol

/// What the engine keeps of the folder-trust probes: the last one queued, how many run or
/// wait, and the reads under way by folder (a second read of the same folder waits for it).
struct TrustProbeQueue {
    var last: Task<Void, Never>?
    var waiting = 0
    var reads: [String: Task<ServerMessage, Never>] = [:]
}

/// Codex folder trust for New session (CDX1, `HostFeature.folderTrust`):
///
/// - `readFolderTrust` reads Codex's own record of a listed project (`CodexTrustProbe.read`),
///   for the folder and its repository's root, as Codex looks it up (`gitFacts`, CDX2). Two
///   reads of one folder share one probe.
/// - `trustFolder` (**Trust this folder in Codex**, after the user's click; from a laptop with
///   a proof for exactly that folder, `PresenceStatement.trustFolder`) asks Codex itself to
///   record the trust (`CodexTrustProbe.record`) and reads it back. Octopod never writes
///   Codex's config, and never asks without that click. It is refused for the home folder,
///   the whole disk or a system folder (`ProjectSourceGuard.placeRefusal`), for a folder whose
///   path is not its real path (`realpath`), for one outside Git (Codex records no trust
///   there), and for one inside a Git repository that is not its top level. Any other
///   `projects` entry Codex wrote meanwhile is reported.
///
/// Both run on a short-lived `codex app-server` with the usage probe's line (hooks off), its
/// scrubbed environment, and an empty folder of its own under `HostPaths.usageProbeDir`
/// (`codex-trust`). One probe runs at a time and at most `maxTrustWaiting - 1` more wait; a
/// read never takes the last place, which is kept for `trustFolder`. Only a project the host
/// lists, matched exactly, is asked about. Both answer with `folderTrust`, in the background
/// (`ClientMessage.answersInBackground`), so a probe never holds up a connection's next request.
extension HostEngine {
    static let trustFolderName = "codex-trust"
    /// One running and three waiting.
    static let maxTrustWaiting = 4
    static let trustAgentOnly = "Only Codex keeps a record of the folders it trusts."
    static let trustBusy = "Codex is being asked about other folders. Try again in a moment."
    static let trustUnavailable = "Codex is not installed or not signed in on the Studio."
    static let trustNotSubscription = "Codex on the Studio is not signed in with a ChatGPT subscription."
    static let trustUnsupported = "This version of Codex is not supported."
    static let trustUnaskable = "Codex can't be asked about this folder's path."
    static let trustFailed = "Codex could not be asked. The Studio's log says why."
    static let trustNotRecorded = "Codex did not record that it trusts this folder."
    static let trustLinked = "This folder's path goes through a link. Add the folder it points to as a project, and trust that."
    static let trustPlace = "Codex isn't asked to trust your home folder, the whole disk or a system folder."
    static let trustGitUnknown = "Octopod can't check this folder's Git repository, so it doesn't ask Codex to trust it."
    static let trustOtherFoldersPrefix = "Codex also recorded trust for other folders: "
    static let trustNotRepository = "This folder isn't a Git repository, so Codex doesn't record trust for it. "
        + "A Codex session here asks before it changes files."
    static let trustVetoed = "Your Codex config marks this folder or its repository as untrusted. Change that in Codex first."
    static let trustNotUserLayer = "Codex's trust of this folder doesn't come from your own Codex config, so Octopod doesn't rely on it."
    static let trustOverridden = "Another Codex setting overrides the trust recorded in your Codex config."
    static let trustUnconfirmed = "This version of Codex doesn't say where its settings come from, so Octopod can't confirm the trust."

    func readFolderTrust(_ agent: AgentKind, _ path: String) async -> [ServerMessage] {
        await folderTrust(agent, path, record: false)
    }

    func trustFolder(_ agent: AgentKind, _ path: String) async -> [ServerMessage] {
        await folderTrust(agent, path, record: true)
    }

    private func folderTrust(_ agent: AgentKind, _ path: String, record: Bool) async -> [ServerMessage] {
        guard agent == .codex else { return [.error(Self.trustAgentOnly)] }
        guard let lifecycle else { return [.error("agent management not available")] }
        // Only a listed project, matched exactly: never an arbitrary path.
        guard let project = scanProjects().first(where: { $0.path == path }) else { return [.error(HostErrorText.unknownProject)] }
        guard CodexTrustProbe.isAskable(project.path) else { return [trustAnswer(project.path, .unknown, Self.trustUnaskable)] }
        // A read joins one already running for the folder before anything awaits, so reads
        // that arrive together always share one probe (the probe itself asks git).
        if !record, let reading = trustQueue.reads[project.path] { return [await reading.value] }
        var known: GitFacts?
        if record {
            let git = await gitFacts(of: project.path)
            if let refusal = recordingRefusal(project.path, git) { return [.error(refusal)] }
            known = git
        }
        // A read never takes the last place: it is kept for the user's Trust.
        guard trustQueue.waiting < Self.maxTrustWaiting - (record ? 0 : 1) else { return [.error(Self.trustBusy)] }
        trustQueue.waiting += 1
        let previous = trustQueue.last
        let probe = Task { () -> ServerMessage in
            await previous?.value
            let git = if let known { known } else { await self.gitFacts(of: project.path) }
            let scope = CodexTrust.Scope(folder: Self.realFolder(project.path), repository: git.root)
            return await self.runTrustProbe(project.path, scope: scope, git: git.place, record: record, lifecycle)
        }
        trustQueue.last = Task { _ = await probe.value }
        if !record { trustQueue.reads[project.path] = probe }
        let answer = await probe.value
        trustQueue.waiting -= 1
        if !record { trustQueue.reads[project.path] = nil }
        return [answer]
    }

    /// Why Codex may not be asked to trust `path`, or nil. Codex keys trust by the folder's
    /// real path and, inside a repository, by the repository's top level, and records it only
    /// for a Git repository: only a folder that is its own real path and its repository's top
    /// level is asked.
    func recordingRefusal(_ path: String) async -> String? {
        recordingRefusal(path, await gitFacts(of: path))
    }

    func recordingRefusal(_ path: String, _ git: GitFacts) -> String? {
        if path == projectHome || sourceGuard.placeRefusal(path) != nil { return Self.trustPlace }
        guard Self.realPath(path) == path else { return Self.trustLinked }
        switch git.place {
        case .topLevel: return nil
        case .outside: return Self.trustNotRepository
        case .inside(let top):
            let shown = TextSanitizer.plain(FolderTrust.shown(top, home: projectHome), maxLength: FolderTrust.maxPathBytes)
            return "This folder is inside the Git repository at \(shown). Codex trusts a repository as a whole: trust it from that project."
        case .unknown: return Self.trustGitUnknown
        }
    }

    enum GitPlace: Equatable {
        case outside, topLevel, inside(top: String), unknown
    }

    /// Where a folder stands in Git, and the root Codex resolves its trust to
    /// (`CodexTrust.repositoryRoot`, its real path), nil outside a repository or when unknown.
    struct GitFacts: Equatable {
        let place: GitPlace
        let root: String?
    }

    static let trustGitCommand = ["rev-parse", "--path-format=absolute", "--show-toplevel", "--absolute-git-dir", "--git-common-dir"]

    func gitPlace(of folder: String) async -> GitPlace {
        await gitFacts(of: folder).place
    }

    /// From the hardened git (`trustGitCommand`). Git saying "not a git repository" is
    /// `outside`; any other failure is `unknown`.
    func gitFacts(of folder: String) async -> GitFacts {
        guard let result = try? await review.git.run(Self.trustGitCommand, in: folder) else { return GitFacts(place: .unknown, root: nil) }
        guard result.status == 0 else {
            let outside = String(decoding: result.stderr, as: UTF8.self).contains("not a git repository")
            return GitFacts(place: outside ? .outside : .unknown, root: nil)
        }
        let output = String(decoding: result.stdout, as: UTF8.self)
        let top = String(output.prefix { $0 != "\n" })
        let root = CodexTrust.repositoryRoot(gitOutput: output).flatMap(Self.realPath)
        return GitFacts(place: top == folder ? .topLevel : .inside(top: top), root: root)
    }

    /// The keys Codex looks `folder`'s trust up by: its real path and its repository's root
    /// (CDX2). A Codex session's handshake judges its folder with these.
    func codexTrustScope(of folder: String) async -> CodexTrust.Scope {
        CodexTrust.Scope(folder: Self.realFolder(folder), repository: await gitFacts(of: folder).root)
    }

    /// `path` as Codex looks it up: its real path, or `path` itself when it cannot be resolved.
    static func realFolder(_ path: String) -> String {
        realPath(path) ?? path
    }

    /// `path` with every link resolved, or nil when it cannot be resolved.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// One probe of Codex in its own empty folder, removed afterwards.
    private func runTrustProbe(
        _ path: String, scope: CodexTrust.Scope, git: GitPlace, record: Bool, _ lifecycle: AgentLifecycle
    ) async -> ServerMessage {
        guard let found = await lifecycle.inventory.probe(.codex), found.usable, found.loggedIn != false, let executable = found.path
        else { return trustAnswer(path, .unknown, Self.trustUnavailable) }
        let folder: URL
        do {
            folder = try Self.newProbeFolder(named: Self.trustFolderName, in: paths.usageProbeDir)
        } catch {
            log("host: the folder-trust probe's folder cannot be used: \(error)")
            return trustAnswer(path, .unknown, Self.trustFailed)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let spec = TransportSpec(
            executable: URL(fileURLWithPath: executable), arguments: Self.codexProbeArguments,
            environment: await codexProbeEnvironment(), workingDirectory: folder)
        let transport = runtime.makeTransport(spec)
        guard record else {
            return readAnswer(path, git: git, await CodexTrustProbe.read(transport: transport, cwd: path, scope: scope))
        }
        return recordAnswer(path, await CodexTrustProbe.record(transport: transport, cwd: path, scope: scope))
    }

    private func readAnswer(_ path: String, git: GitPlace, _ result: Result<CodexTrust.Finding, UsageProbeFailure>) -> ServerMessage {
        switch result {
        case .success(let finding):
            if finding.trusts { return trustAnswer(path, .trusted, nil) }
            // Outside Git, Codex records no trust: the note says so and offers no Trust.
            let outside = git == .outside && finding == .notRecorded
            return trustAnswer(path, .untrusted, outside ? Self.trustNotRepository : Self.findingText(finding), notRepository: outside ? true : nil)
        case .failure(let failure):
            log("host: reading Codex's folder trust failed: \(failure)")
            return trustAnswer(path, .unknown, Self.trustText(failure))
        }
    }

    private func recordAnswer(_ path: String, _ result: Result<TrustRecording, UsageProbeFailure>) -> ServerMessage {
        switch result {
        case .success(let recording):
            let outcome = recording.already
                ? "already trusted (\(recording.finding.rawValue))"
                : (recording.trusted ? "recorded" : "not recorded") + " (\(recording.finding.rawValue))"
            log("host: Codex was asked, on the user's click, to trust a project folder: \(outcome), "
                + "\(recording.otherFolders.count) other entries changed"
                + (recording.otherFolders.isEmpty ? "" : ": " + recording.otherFolders.joined(separator: ", ")))
            var failure = recording.trusted ? nil : Self.findingText(recording.finding) ?? Self.trustNotRecorded
            if !recording.otherFolders.isEmpty {
                let others = recording.otherFolders.map { FolderTrust.shown($0, home: projectHome) }.joined(separator: ", ")
                failure = Self.trustOtherFoldersPrefix + others + "."
            }
            return trustAnswer(path, recording.trusted ? .trusted : .untrusted, failure)
        case .failure(let failure):
            log("host: recording Codex's folder trust failed: \(failure)")
            return trustAnswer(path, .unknown, Self.trustText(failure))
        }
    }

    /// Why Codex's record does not count, in the user's words; nil when there is nothing to
    /// add to "Codex doesn't trust this folder".
    static func findingText(_ finding: CodexTrust.Finding) -> String? {
        switch finding {
        case .folder, .repository, .notRecorded: nil
        case .vetoed: trustVetoed
        case .notUserLayer: trustNotUserLayer
        case .overridden: trustOverridden
        case .unreadable: trustUnconfirmed
        case .unaskable: trustUnaskable
        }
    }

    private func trustAnswer(_ path: String, _ state: FolderTrust.State, _ failure: String?, notRepository: Bool? = nil) -> ServerMessage {
        .folderTrust(FolderTrust(
            agent: .codex, projectPath: path, shownPath: FolderTrust.shown(path, home: projectHome), state: state, failure: failure,
            notRepository: notRepository))
    }

    /// A probe failure in the user's words.
    static func trustText(_ failure: UsageProbeFailure) -> String {
        switch failure {
        case .unavailable: trustUnavailable
        case .notSubscription: trustNotSubscription
        case .unsupported: trustUnsupported
        case .spawn, .timedOut, .ended, .tooMuchOutput, .writeFailed, .refused, .unreadable: trustFailed
        }
    }
}
