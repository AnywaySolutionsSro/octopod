import CryptoKit
import Foundation

/// A selector for the current feed. It carries no executable, path or arguments.
public enum UpdateSelection: String, Codable, Hashable, Sendable, CaseIterable {
    case casks, formulae, npm, pnpm, pip

    public var kind: Suggestion.Kind {
        switch self {
        case .casks: .brewCask
        case .formulae: .brewFormula
        case .npm: .npmGlobal
        case .pnpm: .pnpmGlobal
        case .pip: .pipUser
        }
    }

    /// Recognise a direct request, never instructions embedded in a longer message.
    public static func request(_ text: String) -> Self? {
        var words = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?, \n"))
            .split(whereSeparator: \.isWhitespace)
        if words.first == "please" { words.removeFirst() }
        if words.first == "/updates" {
            guard words.count == 2, let value = words.last else { return nil }
            return Self(rawValue: String(value))
        }
        guard let verb = words.first, ["upgrade", "update"].contains(verb) else { return nil }
        let nouns = words.dropFirst().filter { !["just", "the", "all", "only", "my", "please", "outdated"].contains($0) }
        switch nouns.joined(separator: " ") {
        case "casks", "brew casks", "homebrew casks": return .casks
        case "formulas", "formulae", "brew formulas", "brew formulae", "homebrew formulas", "homebrew formulae": return .formulae
        case "npm packages", "global npm packages": return .npm
        case "pnpm packages", "global pnpm packages": return .pnpm
        case "pip user packages": return .pip
        default: return nil
        }
    }
}

/// Ephemeral data returned only to the client that asked for a review.
/// The UI reconstructs the digest. The host checks it again at execution.
public struct StudioUpdateReview: Codable, Hashable, Sendable {
    public let revision: UUID
    public let selection: UpdateSelection
    public let items: [Suggestion]

    public init(revision: UUID, selection: UpdateSelection, items: [Suggestion]) {
        self.revision = revision
        self.selection = selection
        self.items = items
    }
}

/// One unresolved package operation. A restarted host has no in-memory runner,
/// so this exact claim must be inspected and acknowledged before another batch.
public struct ManagerUpdateClaim: Codable, Hashable, Sendable {
    public let id: UUID
    public let batch: String
    public let authority: ManagerAuthority
    public let selection: UpdateSelection
    public let item: Suggestion

    public init(batch: String, authority: ManagerAuthority, selection: UpdateSelection, item: Suggestion) {
        self.id = UUID()
        self.batch = batch
        self.authority = authority
        self.selection = selection
        self.item = item
    }

    public var label: String { "\(selection.rawValue) · \(item.subject) · \(item.facts)" }
}

/// Both endpoints derive the same ordered set. The host compares it before consuming
/// a confirmation, then the update runner independently reconstructs each command.
public struct ManagerUpdates: Sendable, Hashable, Identifiable {
    public let selection: UpdateSelection
    public let items: [Suggestion]
    public let id: String
    public let summary: String
    public let allPages: Bool

    public init?(_ selection: UpdateSelection, from feed: [Suggestion], only itemID: String? = nil, allPages: Bool = false) {
        self.init(selection, from: feed, only: itemID, allPages: allPages, encode: JSONEncoder().encode)
    }

    init?(_ selection: UpdateSelection, from feed: [Suggestion], only itemID: String?, allPages: Bool,
          encode: ([[String]]) throws -> Data) {
        let items = feed.filter { item in
            item.kind == selection.kind && (itemID == nil || item.id == itemID)
        }.sorted { $0.id < $1.id }
        guard !items.isEmpty else { return nil }
        var rows = [[String]]()
        var lines = [allPages ? "Run all \(items.count) suggested \(selection.rawValue) update(s) on the Studio?"
                              : "Run \(items.count) visible \(selection.rawValue) update(s) on the Studio?"]
        for item in items {
            let argv: [String]
            switch item.action {
            case .runUpdate(let command) where selection != .casks: argv = command
            case .copyCommand(let command) where selection == .casks: argv = command
            default: return nil
            }
            rows.append([item.kind.rawValue, item.id, item.subject, item.facts] + argv)
            lines.append("\(item.subject)  \(item.facts)\n\(argv.joined(separator: " "))")
        }
        lines.append("Package installers may run scripts and change dependencies.")
        if selection == .casks {
            lines.append("Apps may restart. Save your work. Running or unrecognised apps are skipped. No password prompts are answered.")
        }
        guard let data = try? encode(rows) else { return nil }
        self.allPages = allPages
        self.id = (allPages ? "all:" : "") + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        self.selection = selection
        self.items = items
        self.summary = lines.joined(separator: "\n\n")
    }
}
