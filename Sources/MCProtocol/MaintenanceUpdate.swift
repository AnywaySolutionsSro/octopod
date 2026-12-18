import Foundation

/// A recommendation for the current feed. Only the host can authorize and build a command.
public enum MaintenanceRisk: Sendable {
    case routine, major, review
}

public extension Suggestion {
    var maintenanceRisk: MaintenanceRisk {
        switch kind {
        case .agentUnsupported, .macOSUpdate: return .major
        case .brewCask where ["docker", "docker-desktop"].contains(subject): return .major
        case .npmGlobal, .pnpmGlobal, .pipUser, .brewFormula, .brewCask: break
        default: return .review
        }
        guard facts.utf8.count <= 130 else { return .review }
        // Homebrew app versions may include a comma and build identifier. The numeric
        // release is advisory only. It never authorizes a cask upgrade.
        let pair = facts.components(separatedBy: "->").map { version in
            kind == .brewCask ? String(version.prefix { $0 != "," }) : version
        }
        guard pair.count == 2, let from = Self.release(pair[0]), let to = Self.release(pair[1]), from < to
        else { return .review }
        if to.0 > from.0 { return .major }
        guard from.0 > 0, projectPath == nil, id == Self.id(kind: kind, subject: subject),
              case .runUpdate(let command) = action, let executable = command.first, executable.hasPrefix("/")
        else { return .review }

        // Deliberately opt in by tool and ecosystem. New names, runtimes, package managers,
        // agents, unpinned formulae and GUI applications stay with the owner.
        let expected: [String]
        switch kind {
        case .npmGlobal, .pnpmGlobal:
            guard ["prettier", "eslint", "stylelint", "markdownlint-cli", "typescript"].contains(subject)
            else { return .review }
            let npm = kind == .npmGlobal
            expected = [npm ? "npm" : "pnpm", npm ? "install" : "add", "-g", "\(subject)@\(pair[1])"]
        case .pipUser:
            guard ["black", "isort", "flake8", "mypy", "pylint", "yamllint", "autopep8"].contains(subject)
            else { return .review }
            expected = ["python3", "-E", "-m", "pip", "install", "--user", "--upgrade", "\(subject)==\(pair[1])"]
        default: return .review
        }
        let shown = [URL(fileURLWithPath: executable).lastPathComponent] + command.dropFirst()
        return shown == expected ? .routine : .review
    }

    /// Three canonical decimal components. No signs, leading zeroes, ranges or suffixes.
    private static func release(_ text: String) -> (Int, Int, Int)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }), numbers.map(String.init).joined(separator: ".") == text
        else { return nil }
        return (numbers[0], numbers[1], numbers[2])
    }
}
