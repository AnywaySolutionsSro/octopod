import Darwin
import Foundation
import MCProtocol

/// Inspect the main checkout only. Never invoke Git, open an index or interpret
/// repository configuration. A marker indicates an operation, not a proven conflict.
enum ProjectHealthCheckout: Sendable {
    case unavailable, operation, noOperation

    @concurrent static func inspect(_ projects: [StudioResource], home: String) async -> [Self] {
        let scanner = InventoryScanner(home: home)
        var results = [Self]()
        for project in projects {
            guard !Task.isCancelled else { return [] }
            results.append(scanner.allows(project, provider: false) ? markers(in: project) : .unavailable)
        }
        return results
    }

    /// Reopen after admission with links forbidden in *every* component. Bind both
    /// descriptors to the approved InventoryScanner identity before reading markers.
    static func markers(in project: StudioResource) -> Self {
        let root = open(project.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { return .unavailable }
        defer { close(root) }
        let git = openat(root, ".git", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard git >= 0 else { return .unavailable }
        defer { close(git) }
        var folder = stat(), repository = stat()
        guard fstat(root, &folder) == 0, fstat(git, &repository) == 0,
              identity(folder) + "/" + identity(repository) == project.identity,
              ReviewFileReader.descriptorPath(git) == project.path + "/.git" else { return .unavailable }

        var result = Self.noOperation
        let files = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD"]
        for marker in files + ["rebase-merge", "rebase-apply", "sequencer"] {
            var entry = stat()
            if fstatat(git, marker, &entry, AT_SYMLINK_NOFOLLOW) == 0 {
                let expected = files.contains(marker) ? S_IFREG : S_IFDIR
                guard entry.st_mode & S_IFMT == expected, entry.st_dev == repository.st_dev,
                      entry.st_uid == getuid(), entry.st_mode & 0o022 == 0,
                      entry.st_flags & UInt32(SF_DATALESS) == 0 else { return .unavailable }
                result = .operation
            } else if errno != ENOENT {
                return .unavailable
            }
        }
        return result
    }

    private static func identity(_ info: stat) -> String {
        "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
    }
}
