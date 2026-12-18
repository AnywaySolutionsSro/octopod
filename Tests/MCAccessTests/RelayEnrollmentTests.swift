import CryptoKit
import Darwin
import Foundation
import MCProtocol
import Testing
@testable import MCAccess

struct RelayEnrollmentTests {
    let identity = Keys.key()
    let presence = PresenceKeyText.encode(P256.Signing.PrivateKey().publicKey.rawRepresentation)
    let relay = AuthorizedKeyLineTests.relay
    let socket = AuthorizedKeyLineTests.socket

    @Test func onlyTheExactActiveAppLineCanEnrollBothKeys() throws {
        let home = try TempDir()
        defer { home.cleanUp() }
        let store = AuthorizedKeysInstaller.standard(home: home.url)
        func admitted() -> Bool {
            store.enrolls(fingerprint: identity.fingerprint, presence: presence, relayPath: relay, socketPath: socket)
        }
        #expect(!admitted())
        #expect(!FileManager.default.fileExists(atPath: store.directory.path))
        for access in [ForwardingAccess.none, .ports([3000, 8080]), .anyLoopbackPort] {
            for terminal in [false, true] {
                let line = try AuthorizedKeyLine(key: identity, relayPath: relay, socketPath: socket,
                    sources: terminal ? [] : AuthorizedKeyLine.tailscaleSources, allowsTerminal: terminal,
                    forwarding: access, presenceKey: presence)
                try store.install(line)
                #expect(admitted())
            }
        }
        #expect(!store.enrolls(fingerprint: Keys.key(2).fingerprint, presence: presence, relayPath: relay, socketPath: socket))
        #expect(!store.enrolls(fingerprint: identity.fingerprint, presence: presence, relayPath: "/other", socketPath: socket))
        #expect(!store.enrolls(fingerprint: identity.fingerprint, presence: presence, relayPath: relay, socketPath: "/other"))
        let line = try AuthorizedKeyLine(key: identity, relayPath: relay, socketPath: socket, presenceKey: presence)
        for text in ["# " + line.text, "bad " + line.text, Keys.key(2).text + " " + line.text,
                     line.text.replacingOccurrences(of: identity.base64, with: Keys.key(2).base64),
                     line.text.replacingOccurrences(of: "restrict", with: "restrict,agent-forwarding"),
                     line.text.replacingOccurrences(of: " --socket", with: " other --socket"),
                     line.text.replacingOccurrences(of: presence, with: "wrong"),
                     line.text.replacingOccurrences(of: "pty,", with: "port-forwarding,permitopen=\"bad\","),
                     line.text.replacingOccurrences(of: "from=", with: "tag="),
                     line.text.replacingOccurrences(of: "100.64.0.0/10", with: "!bad"),
                     line.text + "\n" + line.text,
                     line.text + "\nssh-ed25519  " + identity.base64,
                     line.text + "\n# comment\r\n" + identity.text,
                     line.text + "\n\tcommand=\"echo \\\"demo\\\" here\"\tssh-ed25519\t" + identity.base64,
                     line.text + "\n" + identity.text + " " + Keys.key(2).text] {
            try SecureFiles.replace(Data(text.utf8), at: store.file.path, mode: 0o600)
            #expect(!admitted())
        }
        try SecureFiles.replace(Data(("# entry\n" + Keys.key(2).text + "\n" + line.text + "\n").utf8), at: store.file.path, mode: 0o644)
        #expect(admitted())
        try store.install(AuthorizedKeyLine(key: identity, relayPath: relay, socketPath: socket))
        #expect(!admitted())
    }

    @Test func refusesUntrustedStorageAndFollowsRevocation() throws {
        let home = try TempDir()
        defer { home.cleanUp() }
        let store = AuthorizedKeysInstaller.standard(home: home.url)
        let line = try AuthorizedKeyLine(key: identity, relayPath: relay, socketPath: socket, presenceKey: presence)
        func admitted() -> Bool {
            store.enrolls(fingerprint: identity.fingerprint, presence: presence, relayPath: relay, socketPath: socket)
        }
        try store.install(line)
        #expect(admitted())
        #expect(chmod(store.directory.path, 0o777) == 0)
        #expect(!admitted())
        #expect(chmod(store.directory.path, 0o700) == 0)
        #expect(chmod(store.file.path, 0o666) == 0)
        #expect(!admitted())
        try SecureFiles.replace(Data(repeating: 32, count: AuthorizedKeysInstaller.maxFileBytes + 1), at: store.file.path, mode: 0o600)
        #expect(!admitted())
        try SecureFiles.replace(Data([0xff]), at: store.file.path, mode: 0o600)
        #expect(!admitted())
        try FileManager.default.removeItem(at: store.file)
        #expect(!admitted())
        let alias = home.url.appendingPathComponent("alias")
        try Data(line.text.utf8).write(to: alias)
        try FileManager.default.createSymbolicLink(at: store.file, withDestinationURL: alias)
        #expect(!admitted())
        try FileManager.default.removeItem(at: store.file)
        #expect(mkfifo(store.file.path, 0o600) == 0)
        #expect(!admitted())
    }
}
