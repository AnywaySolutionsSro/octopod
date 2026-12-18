import Darwin
import Foundation
import Security
import Testing
@testable import MCSocket

struct ReleasePeerTests {
    @Test func missingOrInvalidPeerCredentialsCannotAuthenticate() {
        let peer = LineConnection(handle: SocketHandle(fd: -1))
        #expect(!peer.matchesPeer(nil))
        #expect(!peer.matchesPeer(Data([1])))
        #expect(!peer.peerMatchesExecutable(at: URL(fileURLWithPath: "/nonexistent/" + UUID().uuidString)))
        #expect(LineConnection.guestHash(audit_token_t()) == nil)
        let hash: Data? = LineConnection.signingResult { output in
            output = Data([1])
            return errSecParam
        }
        #expect(hash == nil)
    }
}
