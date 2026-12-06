import Foundation
import MCProtocol

/// Codex's trust of a folder as Codex itself looks it up (CDX2): an entry for the folder
/// itself, else an entry for the root of its Git repository. Codex resolves that root to the
/// main checkout, so a subfolder or a linked worktree of a trusted repository is trusted too,
/// and a writable load there writes nothing. Octopod accepts the same two keys, and only from
/// the user's own config layer.
extension CodexTrust {
    /// The keys Codex looks a folder's trust up by: the folder's real path, and the root of
    /// its Git repository as Codex resolves it (`repositoryRoot`), or nil outside one.
    public struct Scope: Sendable, Equatable {
        public let folder: String
        public let repository: String?

        public init(folder: String, repository: String? = nil) {
            self.folder = folder
            self.repository = repository
        }
    }

    /// What a `config/read` result says of a scope, read the way a writable load is gated.
    public enum Finding: String, Sendable, Equatable {
        /// The user's config trusts the folder itself.
        case folder
        /// The user's config trusts the folder's repository, so Codex trusts the folder.
        case repository
        /// Neither key has a `trusted` entry anywhere.
        case notRecorded
        /// An entry for the folder or its repository says something other than `trusted`.
        case vetoed
        /// Only a layer other than the user's own config says `trusted` (a project's
        /// `.codex/config.toml`, a session flag): never enough.
        case notUserLayer
        /// The user's config says `trusted`, and the merged config does not.
        case overridden
        /// The reply has no `config` object or no `layers` list: nothing can be confirmed.
        case unreadable
        /// The folder is not a plain absolute path.
        case unaskable

        /// Whether Codex trusts the folder: a writable load writes nothing there.
        public var trusts: Bool { self == .folder || self == .repository }
    }

    /// The judgement of `scope` in a `config/read` result read with its layers. In order:
    /// - the folder must be a plain absolute path (`normalized`); a repository root that is
    ///   not one is left out;
    /// - an entry for either key, in any spelling (`/a/`, `//a`), in the merged table or a
    ///   user layer, that says anything but `trusted` vetoes;
    /// - the folder, else the repository root, is trusted when a user layer that is not
    ///   disabled says `trusted` under that exact key and the merged table says the same.
    ///   A user layer is one whose `name` is `{"type": "user", …}` (`ConfigLayerSource`), or
    ///   the bare string `"user"`.
    static func judge(_ scope: Scope, configRead: JSONValue) -> Finding {
        guard normalized(scope.folder) == scope.folder else { return .unaskable }
        guard case .object = configRead["config"], let layers = WireField.array(configRead, "layers") else { return .unreadable }
        let merged = projects(configRead["config"])
        let users = layers.filter(isUserLayer).map { projects($0["config"]) }
        let root = scope.repository.flatMap { normalized($0) == $0 && $0 != scope.folder ? $0 : nil }
        let keys = [scope.folder] + (root.map { [$0] } ?? [])
        let vetoes: ([String: JSONValue]) -> Bool = { table in
            table.contains { entry in
                normalized(entry.key).map(keys.contains) == true && WireField.string(entry.value, trustKey) != trustedValue
            }
        }
        if ([merged] + users).contains(where: vetoes) { return .vetoed }
        let says: (String, [String: JSONValue]) -> Bool = { key, table in WireField.string(table[key], trustKey) == trustedValue }
        if says(scope.folder, merged), users.contains(where: { says(scope.folder, $0) }) { return .folder }
        if let root, says(root, merged), users.contains(where: { says(root, $0) }) { return .repository }
        if keys.contains(where: { key in users.contains { says(key, $0) } }) { return .overridden }
        return keys.contains { says($0, merged) } ? .notUserLayer : .notRecorded
    }

    /// The `projects` table of a config object; empty when it has none.
    private static func projects(_ config: JSONValue?) -> [String: JSONValue] {
        guard case .object(let table)? = config?["projects"] else { return [:] }
        return table
    }

    /// A layer from the user's own `config.toml` that is not disabled.
    private static func isUserLayer(_ layer: JSONValue) -> Bool {
        let name = layer["name"]
        let isUser = WireField.string(name, "type") == userLayer || name == .string(userLayer)
        return isUser && WireField.value(layer, "disabledReason") == nil
    }

    /// The root Codex resolves a folder's trust to, from `git rev-parse --path-format=absolute
    /// --show-toplevel --absolute-git-dir --git-common-dir` run in the folder: the folder that
    /// holds the repository's common `.git` directory. In a plain checkout that is its top
    /// level; in a linked worktree (`<root>/.git/worktrees/<name>`) the main checkout. Any
    /// other layout (a submodule, a separate git dir, a bare repository) has none: such a
    /// folder is judged by its own entry alone.
    static func repositoryRoot(gitOutput: String) -> String? {
        let lines = gitOutput.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 3 else { return nil }
        let (top, gitDir, common) = (lines[0], lines[1], lines[2])
        guard [top, gitDir, common].allSatisfy({ normalized($0) == $0 }), common.hasSuffix("/.git") else { return nil }
        let root = String(common.dropLast("/.git".count))
        guard !root.isEmpty else { return nil }
        if gitDir == common { return root == top ? root : nil }
        let worktrees = common + "/worktrees/"
        guard gitDir.hasPrefix(worktrees), !gitDir.dropFirst(worktrees.count).contains("/") else { return nil }
        return root
    }
}
