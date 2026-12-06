import Foundation
import MCProtocol
import Testing
@testable import MCHost

/// CDX2: Codex's trust of a folder, judged the way Codex looks it up: the folder itself, then
/// the root of its Git repository, and only from the user's own config layer.
@Suite struct CodexTrustScopeTests {
    typealias Scope = CodexTrust.Scope

    /// A `config/read` reply in the full shape app-server 0.172 answers with when asked with
    /// `includeLayers` (`ConfigReadResponse`: `config`, `origins`, `layers` of `ConfigLayer`
    /// with `name: ConfigLayerSource`), hand-written from the schema: the system file, the
    /// user's file, a project's `.codex` folder and the `-c` flags app-server is started with.
    static func reply(user: [String: String], project: [String: String] = [:], merged: [String: String]? = nil) -> JSONValue {
        func table(_ entries: [String: String]) -> JSONValue { .object(entries.mapValues { ["trust_level": .string($0)] }) }
        let inForce = merged ?? user.merging(project) { mine, _ in mine }
        return [
            "config": ["model": "gpt-6.2-astra", "check_for_update_on_startup": false, "projects": table(inForce)],
            "origins": ["model": ["name": ["type": "user", "file": "/home/u/.codex/config.toml"], "version": "sha256:1"]],
            "layers": [
                ["name": ["type": "system", "file": "/etc/codex/config.toml"], "version": "sha256:0", "config": [:]],
                ["name": ["type": "user", "file": "/home/u/.codex/config.toml"], "version": "sha256:1",
                 "config": ["model": "gpt-6.2-astra", "projects": table(user)]],
                ["name": ["type": "project", "dotCodexFolder": "/work/repo/.codex"], "version": "sha256:2",
                 "config": ["projects": table(project)], "disabledReason": "project is not trusted"],
                ["name": ["type": "sessionFlags"], "version": "sha256:3", "config": ["check_for_update_on_startup": false]],
            ],
        ]
    }

    @Test func theFolderItselfIsTrustedByItsOwnEntry() {
        #expect(CodexTrust.judge(Scope(folder: "/work/repo"), configRead: Self.reply(user: ["/work/repo": "trusted"])) == .folder)
        #expect(CodexTrust.judge(Scope(folder: "/work/repo", repository: "/work/repo"), configRead: Self.reply(user: ["/work/repo": "trusted"])) == .folder)
        #expect(CodexTrust.judge(Scope(folder: "/work/repo"), configRead: Self.reply(user: [:])) == .notRecorded)
    }

    /// A subfolder or a linked worktree of a trusted repository: Codex trusts it through the
    /// repository's root, writes nothing on a writable load, and Octopod says trusted.
    @Test func aSubfolderOrWorktreeIsTrustedThroughItsRepositoryRoot() {
        let trustedRoot = Self.reply(user: ["/work/repo": "trusted"])
        for folder in ["/work/repo/app", "/work/wt/feature"] {
            #expect(CodexTrust.judge(Scope(folder: folder, repository: "/work/repo"), configRead: trustedRoot) == .repository)
            #expect(CodexTrust.recordsTrust(cwd: folder, root: "/work/repo", configRead: trustedRoot))
            // Without the repository root only the folder's own entry counts.
            #expect(CodexTrust.judge(Scope(folder: folder), configRead: trustedRoot) == .notRecorded)
        }
        // A parent that is not the repository's root counts for nothing.
        #expect(CodexTrust.judge(Scope(folder: "/work/repo/app", repository: "/work/other"), configRead: trustedRoot) == .notRecorded)
        // A root that is not a plain absolute path is left out.
        #expect(CodexTrust.judge(Scope(folder: "/work/repo/app", repository: "/work/repo/"), configRead: trustedRoot) == .notRecorded)
    }

    @Test func anUntrustedEntryForTheFolderOrItsRootVetoes() {
        let scope = Scope(folder: "/work/repo/app", repository: "/work/repo")
        let vetoes: [JSONValue] = [
            Self.reply(user: ["/work/repo": "trusted", "/work/repo/app": "untrusted"]),
            Self.reply(user: ["/work/repo/app": "trusted", "/work/repo": "untrusted"]),
            Self.reply(user: ["/work/repo": "trusted", "/work/repo/": "untrusted"]),
            Self.reply(user: ["/work/repo": "trusted"], merged: ["/work/repo": "trusted", "//work/repo/app": "untrusted"]),
        ]
        for reply in vetoes { #expect(CodexTrust.judge(scope, configRead: reply) == .vetoed, "\(reply)") }
    }

    /// A repository's own `.codex/config.toml` (the project layer) can never make a folder
    /// trusted, not even its own root, and neither can a session flag.
    @Test func aProjectLayerCannotDeclareTheFolderTrusted() {
        let scope = Scope(folder: "/work/repo/app", repository: "/work/repo")
        for key in ["/work/repo", "/work/repo/app"] {
            let reply = Self.reply(user: [:], project: [key: "trusted"])
            #expect(CodexTrust.judge(scope, configRead: reply) == .notUserLayer, "\(key)")
        }
        // The user's file says so and the config in force does not: something overrides it.
        #expect(CodexTrust.judge(scope, configRead: Self.reply(user: ["/work/repo": "trusted"], merged: [:])) == .overridden)
    }

    @Test func aReplyWithoutLayersOrConfigConfirmsNothing() {
        let scope = Scope(folder: "/work/repo")
        let table: JSONValue = ["/work/repo": ["trust_level": "trusted"]]
        for reply: JSONValue in [["config": ["projects": table]], ["layers": []], .null, ["config": "x", "layers": []]] {
            #expect(CodexTrust.judge(scope, configRead: reply) == .unreadable, "\(reply)")
        }
        #expect(CodexTrust.judge(Scope(folder: "work/repo"), configRead: Self.reply(user: [:])) == .unaskable)
        #expect(!CodexTrust.Finding.unreadable.trusts && CodexTrust.Finding.repository.trusts)
    }

    // MARK: The repository root, from git

    @Test func theRootIsTheFolderHoldingTheCommonGitDirectory() {
        func root(_ top: String, _ gitDir: String, _ common: String) -> String? {
            CodexTrust.repositoryRoot(gitOutput: "\(top)\n\(gitDir)\n\(common)\n")
        }
        // A plain checkout, from its top level or a subfolder (git names the top level either way).
        #expect(root("/w/repo", "/w/repo/.git", "/w/repo/.git") == "/w/repo")
        // A linked worktree: the main checkout.
        #expect(root("/w/wt/feature", "/w/repo/.git/worktrees/feature", "/w/repo/.git") == "/w/repo")
        // A submodule, a separate git dir, a bare repository, odd output: none.
        #expect(root("/w/super/sub", "/w/super/.git/modules/sub", "/w/super/.git/modules/sub") == nil)
        #expect(root("/w/repo", "/elsewhere/.git", "/elsewhere/.git") == nil)
        #expect(root("/w/wt", "/w/repo/.git/worktrees/a/b", "/w/repo/.git") == nil)
        #expect(root("/w/wt", "/w/repo/.git/other/a", "/w/repo/.git") == nil)
        #expect(root("/w/repo", "/w/repo/../.git", "/w/repo/.git") == nil)
        #expect(root("/", "/.git", "/.git") == nil)
        #expect(CodexTrust.repositoryRoot(gitOutput: "/w/repo\n") == nil)
        #expect(CodexTrust.repositoryRoot(gitOutput: "") == nil)
    }
}
