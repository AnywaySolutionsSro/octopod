import Foundation
import Testing
@testable import MCProtocol

/// PAR1 on the wire: a start's limit and a session's reported limit, and what an older peer
/// sends or reads.
struct ParallelLimitProtocolTests {
    @Test func theRangeIsOneToSixteen() {
        #expect(ParallelLimit.range == 1...16)
        #expect(ParallelLimit.isValid(1) && ParallelLimit.isValid(16))
        #expect(!ParallelLimit.isValid(0) && !ParallelLimit.isValid(17))
    }

    @Test func aStartCarriesItsLimitAndAnOlderOneNone() throws {
        let start = ClientMessage.startSession(projectPath: "/p", prompt: nil, parallelLimit: 4)
        let line = try LineCodec.encode(start)
        #expect(String(decoding: line, as: UTF8.self).contains(#""parallelLimit":4"#))
        #expect(try LineCodec.decode(ClientMessage.self, from: line) == start)
        // An older client's start has no field: no limit.
        let old = Data(#"{"startSession":{"projectPath":"/p","prompt":null}}"#.utf8)
        #expect(try LineCodec.decode(ClientMessage.self, from: old) == .startSession(projectPath: "/p", prompt: nil))
        let none = try LineCodec.encode(ClientMessage.startSession(projectPath: "/p", prompt: nil))
        #expect(!String(decoding: none, as: UTF8.self).contains("parallelLimit"))
        let resume = ClientMessage.resumeConversation(projectPath: "/p", agent: .codex, conversationId: "c", parallelLimit: 2)
        #expect(try LineCodec.decode(ClientMessage.self, from: try LineCodec.encode(resume)) == resume)
    }

    @Test func aSessionsLimitIsReportedAndAnUnreadableOneIsNone() throws {
        let state = SessionLifecycleState(
            sessionId: "s", needsLogin: false, model: nil, effort: nil, restartAvailable: false, busy: false, parallelLimit: 4)
        let line = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(SessionLifecycleState.self, from: line) == state)
        func decoded(_ limit: String) throws -> Int? {
            let json = #"{"sessionId":"s","needsLogin":false,"restartAvailable":false,"busy":false"# + limit + "}"
            return try JSONDecoder().decode(SessionLifecycleState.self, from: Data(json.utf8)).parallelLimit
        }
        #expect(try decoded("") == nil)
        #expect(try decoded(#","parallelLimit":"x""#) == nil)
        #expect(try decoded(#","parallelLimit":40"#) == nil)
        #expect(try decoded(#","parallelLimit":3"#) == 3)
        #expect(SessionLifecycleState(
            sessionId: "s", needsLogin: false, model: nil, effort: nil, restartAvailable: false, busy: false, parallelLimit: 0)
            .parallelLimit == nil)
    }
}
