import Foundation
import Testing
@testable import MCProtocol

/// OPEN1: a web page a session's agent asked to open, shown on the Mac in use.
struct OpenRequestProtocolTests {
    static let id = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    static let artifact = "https://claude.ai/artifact/5f0c2d4e-1b2a-4c3d-9e8f-0a1b2c3d4e5f"

    @Test func aWebPageIsAnOpenRequest() throws {
        let request = try #require(OpenPageRequest(id: Self.id, sessionId: "s-1", url: Self.artifact))
        #expect(request.id == Self.id && request.sessionId == "s-1" && request.url == Self.artifact)
        #expect(request.isValid)
        #expect(OpenPageRequest(sessionId: "s-1", url: "http://localhost:3000/") != nil)
        #expect(OpenPageRequest(sessionId: "s-1", url: "HTTPS://Example.com") != nil)
    }

    @Test func anythingButAPlainWebPageIsDropped() {
        let refused = [
            "", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/x", "mailto:a@b.c",
            "https://user:secret@example.com/", "https://user@example.com/", "https:///no-host", "https://",
            "https://example.com/a b", "https://example.com/\nx", "https://example.com/\u{202E}gpj",
            "https://exämple.com/", "https://example.com/" + String(repeating: "a", count: OpenRequests.maxURLBytes),
            "claude.ai/artifact/abc",
        ]
        for url in refused {
            #expect(OpenPageRequest(sessionId: "s-1", url: url) == nil, "\(url.prefix(40))")
        }
        #expect(OpenPageRequest(sessionId: "", url: Self.artifact) == nil)
    }

    @Test func aTamperedRequestIsNotValid() throws {
        let request = try #require(OpenPageRequest(id: Self.id, sessionId: "s-1", url: Self.artifact))
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            .replacingOccurrences(of: "https:", with: "file:")
        let forged = try JSONDecoder().decode(OpenPageRequest.self, from: Data(json.utf8))
        #expect(!forged.isValid)
    }

    @Test func theChipShowsTheHostAndPathShortened() throws {
        #expect(OpenRequests.shortened(Self.artifact) == "claude.ai/artifact/5f0c2d4e-1b2a-4c3d-9e8f-0a1b2c3d4e5f")
        #expect(OpenRequests.shortened("https://example.com/") == "example.com")
        #expect(OpenRequests.shortened("https://example.com") == "example.com")
        #expect(OpenRequests.shortened("http://localhost:3000/a?token=x#y") == "localhost:3000/a")
        let long = "https://example.com/" + String(repeating: "abcdefghij", count: 10)
        let short = OpenRequests.shortened(long)
        #expect(short.count == OpenRequests.maxShownLength && short.hasPrefix("example.com/abc") && short.hasSuffix("…"))
        #expect(OpenRequests.shortened("not a url") == "not a url")
        let request = try #require(OpenPageRequest(id: Self.id, sessionId: "s-1", url: "https://example.com/x"))
        #expect(request.shown == "example.com/x")
    }

    @Test func theMessageRoundTrips() throws {
        let request = try #require(OpenPageRequest(id: Self.id, sessionId: "s-1", url: Self.artifact))
        let message = ServerMessage.openRequest(request)
        #expect(try LineCodec.decode(ServerMessage.self, from: LineCodec.encode(message)) == message)
    }

    @Test func theFeaturesAreAnnouncedBothWays() {
        #expect(HostFeature.current.contains(.openRequests))
        #expect(ClientFeature.current.contains(.openRequests))
        // An older client skips the line.
        let line = Data(#"{"openRequest":{"_0":{"id":"x"}}}"#.utf8)
        #expect((try? LineCodec.decodeKnown(OlderServerMessage.self, from: line)) == .some(nil))
    }

    private enum OlderServerMessage: Codable, Equatable {
        case pong(nonce: Int64)
    }
}
