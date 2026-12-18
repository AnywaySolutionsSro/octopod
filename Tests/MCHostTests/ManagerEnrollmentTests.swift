import Darwin
import Foundation
import MCProtocol
import MCSocket
import Synchronization
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2)))
struct ManagerEnrollmentTests {
    @Test func routineTimelineRoutingDoesNotReadTheEnrollmentFile() async throws {
        try await withHarness { h in
            let client = ClientOutbox()
            let checks = Mutex(0)
            client.setPresence(.remote(key: LaptopKey().raw)) {
                checks.withLock { $0 += 1 }
                return true
            }
            for _ in 0..<100 {
                _ = await h.engine.handle(.unwatchTimeline(sessionId: "s-1"), client: client)
            }
            #expect(checks.withLock { $0 } == 0)
            let state = ManagerState()
            let reply = await h.engine.handle(.manageSupervisor(.inspect, revision: state.revision), client: client)
            #expect(reply == [.managerState(state)])
            #expect(checks.withLock { $0 } >= 2)
            await h.engine.reportManager(state)
            client.finish()
            var messages = client.messages.makeAsyncIterator()
            #expect(await messages.next() == .managerState(state))
        }
    }

    @Test func failedManagerRequestsReportOnlyTheTypedProblem() async throws {
        try await withHarness { h in
            let client = ClientOutbox()
            let laptop = LaptopKey()
            client.setPresence(.remote(key: laptop.raw))
            let revision = ManagerState().revision
            let proof = try laptop.proof(.manager(.limit(0), revision: revision), at: h.clock.now)
            let invalid = ClientMessage.manageSupervisor(.limit(0), revision: revision, proof: proof)
            #expect(await h.engine.handle(invalid, client: client) == [.error(ManagerIssue.invalid.rawValue)])
            _ = try ManagerJournal(store: h.store).read()
            try h.store.withDatabase { db in
                try db.execute("INSERT OR REPLACE INTO manager_state (id,body) VALUES (1,'broken-private-data')")
            }
            let request = ClientMessage.manageSupervisor(.inspect, revision: ManagerState().revision)
            #expect(await h.engine.handle(request, client: client) == [.error(HostErrorText.storeFailure)])
        }
    }

    @Test func aRevocationWhilePreparingTheResponseDropsTheSubscription() async throws {
        try await withHarness { h in
            let outbox = ClientOutbox()
            let first = Mutex(true)
            outbox.setPresence(.remote(key: LaptopKey().raw)) {
                first.withLock { allowed in
                    defer { allowed = false }
                    return allowed
                }
            }
            let reply = await h.engine.handle(.manageSupervisor(.inspect, revision: ManagerState().revision), client: outbox)
            #expect(reply == [.error("Use Octopod to control the manager.")])
            #expect(await h.engine.managerSubscribers.isEmpty)
        }
    }

    @Test func relayRequiresAnEnrolledPairBeforeAnnouncingAndAfterRevocation() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let laptop = LaptopKey()
        let fingerprint = "SHA256:" + String(repeating: "k", count: 43)
        let current = Mutex(true)
        let own = try #require(ProcessIdentity.executable(of: getpid()))
        let relay = RelayPeerCheck.executable(at: URL(fileURLWithPath: own)) { identity, presence in
            identity == fingerprint && presence == laptop.text && current.withLock { $0 }
        }
        let path = h.paths.controlSocket.path
        let control = try ControlServer(engine: h.engine, path: path, relay: relay)
        try control.start()
        defer { control.stop() }
        for (finger, text) in [(nil as String?, laptop.text), ("other", laptop.text),
                               (fingerprint, "bad"), (fingerprint, LaptopKey().text)] {
            let client = try await UnixSocketClient.connect(path: path)
            try await send(ClientMessage.relayHello(address: "100.64.0.9", keyFingerprint: finger, presenceKey: text), on: client)
            #expect(try await readMessage(ServerMessage.self, from: client) == .error(ControlServer.relayRefused))
            await client.close()
        }
        #expect(await h.engine.clients().isEmpty)
        let client = try await UnixSocketClient.connect(path: path)
        try await send(ClientMessage.relayHello(address: "100.64.0.9", keyFingerprint: fingerprint, presenceKey: laptop.text), on: client)
        let initial = ManagerState()
        let inspect = ClientMessage.manageSupervisor(.inspect, revision: initial.revision)
        try await send(inspect, on: client)
        #expect(try await readMessage(ServerMessage.self, from: client) == .managerState(initial))
        current.withLock { $0 = false }
        let proof = try laptop.proof(.manager(.enable, revision: initial.revision), at: h.clock.now)
        try await send(ClientMessage.manageSupervisor(.enable, revision: initial.revision, proof: proof), on: client)
        #expect(try await readMessage(ServerMessage.self, from: client) == .error(PresenceGate.Refusal.notEnrolled.message))
        try await send(inspect, on: client)
        #expect(try await readMessage(ServerMessage.self, from: client) == .error("Use Octopod to control the manager."))
        #expect(try ManagerJournal(store: h.store).read() == initial)
        await h.engine.reportManager(initial)
        #expect(await h.engine.managerSubscribers.isEmpty)
        await client.close()
    }

    @Test func aRevokedKeyCannotFallBackToOrdinaryApproval() async throws {
        try await withHarness { h in
            await h.engine.useStudioManagerKey { nil }
            let request = ClientMessage.decide(id: UUID(), verdict: .allow, message: nil)
            let raw = ClientOutbox()
            #expect(await h.engine.presenceRefusal(request, client: raw) ==
                .error("For approvals and grants, use the Studio app or set up Octopod’s SSH key in Settings › Security."))
            raw.setPresence(.remote(key: LaptopKey().raw), enrollment: { false })
            #expect(await h.engine.presenceRefusal(request, client: raw) == .error(PresenceGate.Refusal.notEnrolled.message))
            raw.setPresence(.remote(key: LaptopKey().raw), enrollment: { true })
            #expect(await h.engine.presenceRefusal(request, client: raw) == nil)
        }
    }
}
