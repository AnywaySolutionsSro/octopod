import Darwin
import Foundation

extension AuthorizedKeysInstaller {
    /// A relay assertion alone is insufficient. Require one current, canonical
    /// Octopod line for both public keys and this exact host installation.
    public func enrolls(fingerprint: String, presence: String, relayPath: String, socketPath: String) -> Bool {
        guard let contents = enrollmentFile() else { return false }
        var matched = false
        for line in contents.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            guard let key = Self.enrollmentKey(line), key.fingerprint == fingerprint else { continue }
            guard !matched, Self.matches(line, key: key, presence: presence,
                                         relayPath: relayPath, socketPath: socketPath) else { return false }
            matched = true
        }
        return matched
    }

    /// Locate the key fields independently of the trailing comment. A second
    /// entry using different spacing or quoted options is still a duplicate.
    private static func enrollmentKey(_ line: Substring) -> SSHPublicKey? {
        var rest = line.drop(while: \.isWhitespace)
        guard !rest.isEmpty, rest.first != "#" else { return nil }
        func field() -> Substring {
            var quoted = false
            var escaped = false
            let token = rest.prefix { c in
                if escaped { escaped = false; return true }
                if c == "\\" && quoted { escaped = true }
                if c == "\"" { quoted.toggle() }
                return quoted || !c.isWhitespace
            }
            rest = rest[token.endIndex...].drop(while: \.isWhitespace)
            return token
        }
        let algorithm = SSHPublicKey.algorithm
        guard field() == algorithm || field() == algorithm else { return nil }
        return SSHPublicKey(line: algorithm + " " + field())
    }

    /// Parse only choices made by the access screen. Reconstruct the entire
    /// line to reject extra commands, ambiguous options and inert comments.
    private static func matches(_ line: Substring, key: SSHPublicKey, presence: String,
                                relayPath: String, socketPath: String) -> Bool {
        let options = line.prefix { $0 != " " }.split(separator: ",")
        var ports = [UInt16]()
        let portPrefix = "permitopen=\"127.0.0.1:"
        for option in options where option.hasPrefix(portPrefix) {
            if let port = UInt16(option.dropFirst(portPrefix.count).dropLast()) { ports.append(port) }
        }
        let forwarding: ForwardingAccess
        if !ports.isEmpty { forwarding = .ports(ports) }
        else if options.contains("port-forwarding") { forwarding = .anyLoopbackPort }
        else { forwarding = .none }
        let sourceText = line.range(of: "\",from=\"").map { line[$0.upperBound...].prefix { $0 != "\"" } } ?? ""
        guard let canonical = try? AuthorizedKeyLine(
            key: key, relayPath: relayPath, socketPath: socketPath, sources: AuthorizedKeyLine.sources(from: String(sourceText)),
            allowsTerminal: options.contains("pty"), forwarding: forwarding, presenceKey: presence
        ) else { return false }
        return canonical.text.utf8.elementsEqual(line.utf8)
    }

    /// Read-only, including on an unconfigured Studio. Pin the directory,
    /// refuse symlinks, writable-by-others files and non-regular objects,
    /// and bound the read even if the file grows between stat and read.
    private func enrollmentFile() -> String? {
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let folder = open(directory.path, flags | O_DIRECTORY)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        var info = stat()
        guard fstat(folder, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { return nil }
        let fd = openat(folder, "authorized_keys", flags)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, info.st_size > 0, info.st_size <= Self.maxFileBytes else { return nil }
        var data = Data(count: Int(info.st_size) + 1)
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        return Self.enrollmentText(data, read: count, expected: Int(info.st_size))
    }

    static func enrollmentText(_ data: Data, read count: Int, expected: Int) -> String? {
        guard count == expected, count > 0, count <= data.count else { return nil }
        return String(data: data.prefix(count), encoding: .utf8)
    }
}
