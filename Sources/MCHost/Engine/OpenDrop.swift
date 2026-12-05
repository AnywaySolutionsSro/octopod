import Darwin
import Foundation
import MCProtocol

/// OPEN1: where a session's agent leaves a web page it opens. Its `BROWSER` (and
/// `GH_BROWSER`) is `octopod-open` (`helperScript`), which writes the URL to a file in the
/// session's own folder, `<root>/<session id>/`, instead of opening a browser on the Studio.
/// The engine takes the files from there (`collect(keeping:)`) and offers each page to the
/// clients (`HostEngine+OpenRequests`).
///
/// The folders are 0700 and the engine's. A file is read only when it is a regular file of
/// this user, never through a link, and at most `OpenRequests.maxURLBytes` long; every file
/// read or refused is removed.
struct OpenDrop {
    /// The variable that tells the helper its session's folder.
    static let folderVariable = "OCTOPOD_OPEN_DROP"
    /// Pages taken from one session per sweep; the rest are removed unread.
    static let maxPerSweep = 4
    /// A file the helper finished writing. Anything else is still being written.
    static let fileSuffix = ".url"

    /// What `octopod-open <url>` runs: the first argument goes to a new file in the folder,
    /// renamed into place once written. It opens nothing and fails without a folder or a URL.
    static let helperScript = """
        #!/bin/sh
        # Octopod: the BROWSER of a session's agent. The page goes to Octopod, which offers it
        # on the Mac in use; nothing opens here. Octopod writes this file on every session start.
        [ -n "$OCTOPOD_OPEN_DROP" ] && [ -d "$OCTOPOD_OPEN_DROP" ] && [ $# -ge 1 ] || exit 1
        umask 077
        temp=$(/usr/bin/mktemp "$OCTOPOD_OPEN_DROP/open.XXXXXXXX") || exit 1
        if printf '%s\\n' "$1" > "$temp" && /bin/mv "$temp" "$temp.url"; then exit 0; fi
        /bin/rm -f "$temp"
        exit 1

        """

    struct Found: Equatable, Sendable {
        let sessionId: String
        let url: String
    }

    let root: URL

    /// The session's folder, made 0700 (with `root`) when it is not there.
    func folder(for sessionId: String) throws -> URL {
        guard WorktreeRegistry.isSafeSessionId(sessionId) else { throw HostPathsError.invalidSessionId }
        let folder = root.appendingPathComponent(sessionId, isDirectory: true)
        try HostPaths.secureDirectory(root.path)
        try HostPaths.secureDirectory(folder.path)
        return folder
    }

    /// The pages left for the sessions in `keeping`, oldest name first per session, each
    /// taken once. Whatever else is in `root` (a gone session's folder, a stray file) is
    /// removed.
    func collect(keeping sessions: Set<String>) -> [Found] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return [] }
        var found: [Found] = []
        for name in names.sorted() {
            let entry = root.appendingPathComponent(name)
            guard sessions.contains(name), isFolder(entry.path),
                  let files = try? FileManager.default.contentsOfDirectory(atPath: entry.path)
            else {
                try? FileManager.default.removeItem(at: entry)
                continue
            }
            found += take(files, from: entry, sessionId: name)
        }
        return found
    }

    private func take(_ files: [String], from folder: URL, sessionId: String) -> [Found] {
        let names = files.filter { $0.hasSuffix(Self.fileSuffix) }.sorted()
        var found: [Found] = []
        for name in names {
            let path = folder.appendingPathComponent(name).path
            if found.count < Self.maxPerSweep, let url = Self.read(path) {
                found.append(Found(sessionId: sessionId, url: url))
            }
            unlink(path)
        }
        return found
    }

    private func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// The trimmed text of a regular file of this user at `path`, never through a link; nil
    /// when it is anything else, empty, or longer than a URL may be.
    static func read(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              let data = try? handle.read(upToCount: OpenRequests.maxURLBytes + 2), data.count <= OpenRequests.maxURLBytes + 1
        else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
