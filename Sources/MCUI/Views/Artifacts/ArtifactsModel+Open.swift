import AppKit
import Foundation
import MCClient
import MCProtocol

/// Opens files in this Mac's apps: `NSWorkspace` as is, a recorder in tests (which never
/// open anything).
@MainActor
public protocol ArtifactOpening: AnyObject {
    @discardableResult func open(_ url: URL) -> Bool
    func urlForApplication(toOpen url: URL) -> URL?
    func open(
        _ urls: [URL], withApplicationAt applicationURL: URL, configuration: NSWorkspace.OpenConfiguration,
        completionHandler: (@Sendable (NSRunningApplication?, (any Error)?) -> Void)?)
}

extension NSWorkspace: ArtifactOpening {}

/// **Open** (ART2): one click opens an artifact in this Mac's default app, an HTML page in
/// the default browser. On the Studio the file opens where it is; on the laptop it is first
/// fetched into a per-session cache folder, through the same checked download as
/// **Download**, then opened. Nothing opens without the click.
extension ArtifactsModel {
    public enum OpenState: Equatable, Sendable {
        case fetching
        case failed(String)
    }

    /// `~/Library/Caches/Octopod/Opened Artifacts`: copies fetched to open on the laptop.
    public nonisolated static var defaultOpenRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Octopod", isDirectory: true)
            .appendingPathComponent("Opened Artifacts", isDirectory: true)
    }

    /// Asks the system for the default browser with this address.
    static let browserProbe = URL(string: "https://example.com")!

    /// Only documents open: what Preview shows (HTML, PDF, images, Markdown, text). Never an
    /// app, an installer, a disk image, an archive or a file of unknown kind, which a click
    /// in Finder could run.
    static func canOpen(_ artifact: ArtifactInfo) -> Bool {
        ArtifactPreviewKind.of(artifact) != nil
    }

    /// The task that fetches `artifactId` to open it.
    static func openTask(_ artifactId: String) -> String {
        "open:" + artifactId
    }

    /// A row's key for `selectedKey`: the session and the artifact.
    nonisolated static func key(_ artifact: ArtifactInfo, sessionId: String) -> String {
        sessionId + "/" + artifact.id
    }

    /// A session's cache folder name: letters, digits and dashes only.
    static func folderName(_ sessionId: String) -> String {
        let name = String(sessionId.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        return name.isEmpty ? "_" : name
    }

    /// Opens `artifact` (a click on **Open**, or ⌘O on the selected row).
    public func open(_ artifact: ArtifactInfo, sessionId: String, isLocal: Bool) {
        guard Self.canOpen(artifact) else { return }
        guard !isLocal else {
            launch(Self.localURL(of: artifact), artifact: artifact)
            return
        }
        let key = Self.openTask(artifact.id)
        guard tasks[key] == nil else { return }
        opens[artifact.id] = .fetching
        let copy = Self.key(artifact, sessionId: sessionId)
        if let old = openedCopies.removeValue(forKey: copy) {
            try? FileManager.default.removeItem(at: old)
        }
        let downloader = openDownloader(sessionId)
        tasks[key] = Task {
            let result = await Self.run(downloader, artifact, sessionId) { _ in }
            self.fetched(artifact, copy: copy, result)
        }
    }

    func openDownloader(_ sessionId: String) -> ArtifactDownloader {
        if let downloader = openDownloaders[sessionId] { return downloader }
        let send = send
        let downloader = ArtifactDownloader(
            root: openRoot.appendingPathComponent(Self.folderName(sessionId), isDirectory: true), timing: timing,
            extractor: extractor
        ) { message in
            await MainActor.run { send(message) }
        }
        openDownloaders[sessionId] = downloader
        return downloader
    }

    private func fetched(_ artifact: ArtifactInfo, copy: String, _ result: Result<URL, any Error>) {
        tasks[Self.openTask(artifact.id)] = nil
        switch result {
        case .success(let url):
            opens[artifact.id] = nil
            openedCopies[copy] = url
            launch(url, artifact: artifact)
        case .failure(let error):
            opens[artifact.id] = .failed(Self.describe(error))
        }
    }

    /// HTML in the default browser, anything else in its default app.
    private func launch(_ url: URL, artifact: ArtifactInfo) {
        if artifact.kind == .html, let browser = opener.urlForApplication(toOpen: Self.browserProbe) {
            opener.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            opens[artifact.id] = nil
            return
        }
        opens[artifact.id] = opener.open(url) ? nil : .failed("No app on this Mac opens this file")
    }
}
