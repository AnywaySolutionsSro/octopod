import CryptoKit
import Darwin
import Foundation
import MCProtocol

/// Metadata only. Check each parent before descending. Never follow links, cross
/// network boundaries or open a manifest. Unknown names do not leave the scanner.
struct InventoryScanner: Sendable {
    let home: String
    var openRoot: @Sendable () -> Int32 = { open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
    var descriptorFlags: @Sendable (Int32) -> UInt32? = ProjectFiles.mountFlags(ofDescriptor:)
    var read: @Sendable (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }
    private static let composeFiles = ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]
    private static let manifests = [
        "Package.swift", "Package.resolved", "package.json", "package-lock.json", "pnpm-lock.yaml",
        "pyproject.toml", "requirements.txt", "Cargo.toml", "go.mod", "Dockerfile",
    ] + composeFiles
    private static let skipped = Set([
        "Library", "Documents", "Music", "Pictures", "Movies", "Desktop", "Downloads",
        "node_modules", "vendor", "build", "dist", "DerivedData", "Pods", "target",
    ])

    /// The caller owns the returned descriptor. Its metadata comes from that same open directory.
    private func directory(_ path: String) -> (Int32, stat)? {
        guard path.utf8.count <= 768, path.hasPrefix("/"), !path.hasPrefix("/Volumes/"),
              !SupervisorText.hasHiddenScalars(path), !SupervisorNotesStore.looksSecret(path),
              ProjectSourceGuard(home: home).placeRefusal(path) == nil else { return nil }
        let parts = path.split(separator: "/")
        guard "/" + parts.joined(separator: "/") == path,
              !parts.contains(where: { $0.hasPrefix(".") || Self.skipped.contains(String($0)) })
        else { return nil }
        var parent = openRoot()
        guard parent >= 0 else { return nil }
        for part in parts {
            let name = String(part)
            var entry = stat()
            guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  entry.st_mode & S_IFMT == S_IFDIR, entry.st_flags & UInt32(SF_DATALESS) == 0,
                  entry.st_uid == getuid() || entry.st_uid == 0 else {
                close(parent)
                return nil
            }
            let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(parent)
            guard child >= 0 else { return nil }
            guard PathGuard.isLocal(flags: descriptorFlags(child)) else {
                close(child)
                return nil
            }
            parent = child
        }
        var info = stat()
        guard path != home, ReviewFileReader.descriptorPath(parent) == path,
              fstat(parent, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            close(parent)
            return nil
        }
        return (parent, info)
    }

    private func identity(_ info: stat) -> String {
        "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
    }

    private func inspect(_ path: String, previous: StudioResource?, at date: Date) -> StudioResource? {
        guard let (fd, folder) = directory(path) else { return nil }
        defer { close(fd) }
        func metadata(_ parent: Int32, _ name: String, type: mode_t) -> stat? {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == type, info.st_dev == folder.st_dev, info.st_uid == getuid(),
                  info.st_mode & 0o022 == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            return info
        }
        var key = identity(folder)
        var evidence = Self.manifests.filter { metadata(fd, $0, type: S_IFREG) != nil }
        var repository = false
        if let git = metadata(fd, ".git", type: S_IFDIR) {
            key += "/" + identity(git)
            evidence.insert(".git", at: 0)
            let gitFD = openat(fd, ".git", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY)
            if gitFD >= 0 {
                defer { close(gitFD) }
                var opened = stat()
                repository = fstat(gitFD, &opened) == 0 && identity(opened) == identity(git)
                    && metadata(gitFD, "HEAD", type: S_IFREG) != nil
                    && metadata(gitFD, "objects", type: S_IFDIR) != nil
            }
        } else if metadata(fd, ".git", type: S_IFREG) != nil {
            return nil // Linked worktree or external gitdir. Never admit it independently.
        }
        guard !evidence.isEmpty else { return nil }
        let same = previous?.identity == key ? previous : nil
        var item = StudioResource(path: path, identity: key, evidence: evidence,
                                  repository: repository, lastSeen: date, id: same?.id ?? UUID())
        if repository, let same, same.status == .managed {
            item.status = .managed
            item.provider = same.provider
        }
        return item
    }

    func scan(roots: [String], previous: StudioInventory, at date: Date = Date()) -> StudioInventory {
        var result = previous
        result.scannedAt = date
        result.truncated = false
        var items = Dictionary(uniqueKeysWithValues: previous.resources.map { ($0.path, $0) })
        let exclusions = previous.resources.filter { $0.status == .excluded }.map(\.path)
        var queue = (previous.resources.map(\.path) + roots).map { ($0, 0) }
        var seen = Set<String>()
        var count = 0
        var index = 0
        while index < queue.count, seen.count < 512, count < 4096, !Task.isCancelled {
            let (path, depth) = queue[index]
            index += 1
            guard seen.insert(path).inserted,
                  !exclusions.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            if let item = inspect(path, previous: items[path], at: date) {
                guard items[path] != nil || items.count < 96 else {
                    result.truncated = true
                    continue
                }
                items[path] = item
                continue
            }
            if items[path] != nil {
                items[path]?.status = .unavailable
                items[path]?.provider = false
            }
            guard depth < 3, let (fd, _) = directory(path) else { continue }
            // Never descend into linked worktrees, malformed repositories or paths
            // with an untrusted .git marker, even when they have no manifest.
            var marker = stat()
            guard fstatat(fd, ".git", &marker, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
                  let stream = fdopendir(fd) else { close(fd); continue }
            defer { closedir(stream) }
            while count < 4096, let entry = readdir(stream) {
                count += 1
                guard entry.pointee.d_type == DT_DIR else { continue }
                let name = withUnsafeBytes(of: entry.pointee.d_name) {
                    String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
                }
                guard let name, !name.hasPrefix("."), !Self.skipped.contains(name) else { continue }
                queue.append((path + "/" + name, depth + 1))
            }
        }
        result.truncated = result.truncated || index < queue.count || count >= 4096
        result.resources = items.values.sorted { $0.path < $1.path }
        return result
    }

    func allows(_ item: StudioResource, provider: Bool) -> Bool {
        guard item.status == .managed, !provider || item.provider,
              let verified = inspect(item.path, previous: item, at: Date()) else { return false }
        return verified.status == .managed
    }

    /// Only a separately requested Compose check may read this single file.
    /// Keep a fingerprint of its identity and contents, never its text.
    func composeDefinition(_ item: StudioResource) throws -> (file: String, fingerprint: String) {
        let files = item.evidence.filter(Self.composeFiles.contains)
        guard files.count == 1, let file = files.first else { throw DevelopmentService.Problem.unsupported }
        guard let current = inspect(item.path, previous: item, at: Date()), current.status == .managed,
              current.evidence.filter(Self.composeFiles.contains) == files, let (dir, folder) = directory(item.path)
        else { throw DevelopmentService.Problem.changed }
        defer { close(dir) }
        var git = stat(), info = stat()
        guard fstatat(dir, ".git", &git, AT_SYMLINK_NOFOLLOW) == 0,
              identity(folder) + "/" + identity(git) == item.identity,
              fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o022 == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              info.st_dev == folder.st_dev, (1...262144).contains(info.st_size) else {
            throw DevelopmentService.Problem.changed
        }
        let descriptor = openat(dir, file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw DevelopmentService.Problem.changed }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, identity(opened) == identity(info),
              ReviewFileReader.descriptorPath(descriptor) == item.path + "/" + file,
              let data = try read(FileHandle(fileDescriptor: descriptor, closeOnDealloc: false), 262145),
              data.count == info.st_size else { throw DevelopmentService.Problem.changed }
        let digest = SHA256.hash(data: Data(identity(info).utf8) + data)
        return (file, digest.map { String(format: "%02x", $0) }.joined())
    }

    func apply(_ action: InventoryCommand, to inventory: inout StudioInventory) throws {
        let id: UUID
        switch action {
        case .admit(let key, _), .include(let key), .forget(let key), .exclude(let key): id = key
        case .scan, .scanFolder: throw ManagerIssue.invalid
        }
        guard let index = inventory.resources.firstIndex(where: { $0.id == id }) else { throw ManagerIssue.stale }
        let old = inventory.resources[index]
        switch action {
        case .forget:
            inventory.resources.remove(at: index)
        case .exclude:
            for i in inventory.resources.indices where inventory.resources[i].path == old.path
                || inventory.resources[i].path.hasPrefix(old.path + "/") {
                inventory.resources[i].status = .excluded
                inventory.resources[i].provider = false
            }
        default:
            guard !inventory.resources.contains(where: { $0.status == .excluded && old.path.hasPrefix($0.path + "/") }),
                  var item = inspect(old.path, previous: old, at: Date()), item.id == old.id else { throw ManagerIssue.stale }
            if case .admit(_, let provider) = action {
                guard old.status != .excluded, item.status == .observed || item.status == .managed else { throw ManagerIssue.ineligible }
                item.status = .managed
                item.provider = provider
            } else {
                guard old.status == .excluded else { throw ManagerIssue.invalid }
            }
            inventory.resources[index] = item
        }
    }
}
