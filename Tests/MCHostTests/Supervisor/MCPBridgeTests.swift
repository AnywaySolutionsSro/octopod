import CryptoKit
import Foundation
import MCProtocol
import MCSocket
import Synchronization
import Testing
@testable import MCPBridge
@testable import MCHost

private extension HostEngine {
    func checkMCPLaunch(_ job: ManagerAssignment, client: MCPGrant, state: ManagerState, review: Bool) -> Bool {
        mcpDispatch = (job.id, client, review)
        defer { mcpDispatch = nil }
        return mcpDispatchAllowed(job, state: state)
    }
}

@Suite(.timeLimit(.minutes(1))) struct MCPBridgeTests {
    private static let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"fake","version":"1"},"capabilities":{}}}"#
    private static let ready = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
    private static let list = #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#

    private final class Output: Sendable {
        private let storage = Mutex([Data]())
        func write(_ value: Data) { storage.withLock { $0.append(value) } }
        var values: [JSONValue] { storage.withLock { $0.compactMap { try? LineCodec.decode(JSONValue.self, from: $0) } } }
    }

    @Test func stdioNegotiatesBoundsFramesAndRejectsBadArguments() async throws {
        let output = Output()
        let server = MCPServer { request in
            switch request {
            case .discover: return .tools(MCPTool.allCases)
            case .call(.brief, [:]): return .text("Fixture")
            default: return .refused
            }
        } write: { output.write($0) }
        let frames = [
            Self.list,
            "broken",
            String(repeating: "a", count: MCPLink.maxBytes + 1),
            #"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,
            Self.initialize, Self.list, Self.ready,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"issue_grant"}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_brief","arguments":{"session_id":"sibling"}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"send_message","arguments":{"text":8}}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"get_brief"}}"#,
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"list_sessions"}}"#,
            Self.list, "truncated"
        ]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(frames.joined(separator: "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        await server.run(input: input)
        let values = output.values
        #expect(values.count == frames.count - 2)
        #expect(values[0]["error"]?["code"] == .number(-32002))
        #expect(values[1]["error"]?["code"] == .number(-32700))
        #expect(values[2]["error"]?["code"] == .number(-32700))
        #expect(values[3]["error"]?["code"] == .number(-32600))
        #expect(values[4]["result"]?["protocolVersion"] == .string("2025-11-25"))
        #expect(values[5]["error"]?["code"] == .number(-32002))
        #expect(values[6...8].allSatisfy { $0["error"]?["code"] == .number(-32602) })
        #expect(values.first { $0["id"] == .number(6) }?["result"]?["isError"] == .bool(false))
        #expect(values.first { $0["id"] == .number(7) }?["result"]?["isError"] == .bool(true))
        #expect(values.contains { $0["result"]?["tools"] == .array(MCPTool.allCases.map(\.schema)) })
    }

    @Test func cancellationDiscardsPendingResponse() async throws {
        let gate = PathGate()
        let output = Output()
        let server = MCPServer { _ in
            await gate.pass()
            return .tools([])
        } write: { output.write($0) }
        for frame in [Self.initialize, Self.ready, Self.list] { await server.receive(Data(frame.utf8)) }
        #expect(await eventually { gate.arrived == 1 })
        let cancel = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#
        await server.receive(Data(cancel.utf8))
        gate.open()
        await server.drain()
        #expect(output.values.count == 1)
    }

    private static func seed(_ h: EngineHarness, worker: String) throws -> ManagerAssignment {
        let git = URL(fileURLWithPath: h.projectPath).appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git.appendingPathComponent("objects"), withIntermediateDirectories: true)
        try Data().write(to: git.appendingPathComponent("HEAD"))
        let scanner = InventoryScanner(home: HostEngine.noHome)
        var inventory = scanner.scan(roots: [h.projectPath], previous: .init())
        let item = try #require(inventory.resources.first)
        try scanner.apply(.admit(item.id, provider: true), to: &inventory)
        let agent = try h.session(worker)?.agent ?? .claude
        var job = ManagerAssignment(project: h.projectPath, objective: "Check tests", agent: agent)
        job.worker = worker
        job.phase = .running
        let draft = BoardStoreTests.draft(project: h.projectPath, steps: [BoardStoreTests.step("Check tests")])
        let board = BoardStore(store: h.store)
        let plan = try board.save(draft, id: job.id, at: h.clock.now)
        let step = try #require(plan.steps.first)
        try board.link(step: step.id, sessionId: worker)
        job.goal = job.id
        job.step = step.id
        job.boardRevision = try board.plan(job.id)?.goal.revision
        let foreign = ManagerAssignment(project: "/elsewhere", objective: "Hidden", agent: .codex)
        try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
            $0.mode = .active
            $0.inventory = inventory
            $0.jobs = [job, foreign]
            $0.owners[worker] = .managed
        }
        return job
    }

    private static func enroll(_ h: EngineHarness, _ key: Data, role: MCPGrant.Role = .manager,
                               job: ManagerAssignment? = nil, controls: [MCPGrant.Control] = []) async throws -> MCPGrant {
        let grant = MCPGrant(publicKey: key, role: role, project: h.projectPath,
                             assignment: job?.id, session: job?.worker, controls: controls,
                             expires: Int(h.clock.now.timeIntervalSince1970) + 3600)
        let state = try ManagerJournal(store: h.store).read()
        _ = try await h.engine.manage(.mcp(.enroll(grant)), revision: state.revision)
        return grant
    }

    @Test func workerCannotImpersonateAManagerOrTouchSiblings() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let sibling = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
            await #expect(throws: ManagerIssue.ineligible) {
                try await Self.enroll(h, key, role: .worker, job: job, controls: [.send])
            }
            _ = try await Self.enroll(h, key, role: .worker, job: job)
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .tools([.brief, .progress, .result]))
            #expect(await h.engine.mcpReply(to: .call(.brief, [:]), key: key) == .text("\(job.id) · running\nCheck tests"))
            for tool in MCPTool.allCases where tool.role == .manager {
                #expect(await h.engine.mcpReply(to: .call(tool, [:]), key: key) == .refused)
            }
            #expect(await h.engine.mcpReply(to: .call(.brief, ["session_id": sibling]), key: key) == .refused)
            #expect(await h.engine.mcpReply(to: .call(.status, ["session_id": sibling]), key: key) == .refused)
            #expect(await h.engine.mcpReply(to: .call(.result, ["text": "token=abc"]), key: key) == .refused)
            for tool in [MCPTool.progress, .result] {
                #expect(await h.engine.mcpReply(to: .call(tool, ["text": "Claim"]), key: key) == .text("Recorded for verification."))
            }
            let state = try ManagerJournal(store: h.store).read()
            #expect(state.jobs.first == job)
            #expect(state.mcpReports?.map(\.result) == [true, false])
            #expect(state.recentEvents.allSatisfy { !$0.contains("Claim") })
            try await h.engine.managerOwnerInput(worker)
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
            #expect(try ManagerJournal(store: h.store).read().mcpClients?.isEmpty == true)
        }
    }

    @Test func queuedStartOnlyWakesTheBoundAssignmentAndHonorsCapacity() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let running = try Self.seed(h, worker: worker)
            let queued = ManagerAssignment(project: h.projectPath, objective: "Wait for a slot", agent: .claude)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.jobs.append(queued)
                $0.workerLimit = 1
            }
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, job: queued, controls: [.start])
            #expect(await h.engine.mcpReply(to: .call(.start, ["assignment_id": running.id.uuidString]), key: key) == .refused)
            let request = MCPRequest.call(.start, ["assignment_id": queued.id.uuidString])
            guard case .text = await h.engine.mcpReply(to: request, key: key) else {
                Issue.record("Dispatch should consult the native queue")
                return
            }
            let current = try journal.read()
            #expect(current.jobs.first == running && current.jobs.last == queued)
            #expect(try h.store.sessions().count == 1)
            try journal.edit(expected: nil, event: "fixture", at: h.clock.now) { $0.rules["delegate"] = .forbidden }
            #expect(await h.engine.mcpReply(to: request, key: key) == .refused)
        }
    }

    @Test func checkoutReplacementAndPauseSuspendAccess() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            _ = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "pause", at: h.clock.now) { $0.mode = .paused }
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
            try journal.edit(expected: nil, event: "resume", at: h.clock.now) { $0.mode = .active }
            let marker = h.projectPath + "/.git"
            try FileManager.default.moveItem(atPath: marker, toPath: h.base.appendingPathComponent("moved").path)
            try FileManager.default.createDirectory(atPath: marker, withIntermediateDirectories: false)
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
            _ = try await h.engine.manage(.disable, revision: journal.read().revision)
            #expect(try journal.read().mcpClients == nil)
        }
    }

    @Test func reviewLaunchRechecksClientAndAuthorityAfterTheWorktreeWait() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            var job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key)
            let journal = ManagerJournal(store: h.store)
            var state = try journal.read()
            let client = try #require(state.mcpClients?.first)
            job.phase = .dispatching
            job.candidate = "fixture"
            #expect(await h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            state.rules["review"] = .ask
            #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            state.rules.removeAll()
            state.owners[worker] = .manual
            #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            state = try await h.engine.manage(.mcp(.revoke(client.id)), revision: state.revision)
            #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
        }
    }

    @Test func externalManagerCannotReadOtherProjectsOrSessionContents() async throws {
        try await withHarness { h in
            let worker = try await h.start(prompt: "Never expose this text")
            let job = try Self.seed(h, worker: worker)
            try h.store.upsert(SessionInfo(id: "hidden", name: "secret", projectPath: "/elsewhere", status: .working,
                                           lastActivity: h.clock.now, task: "hidden", drive: .structured))
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key)
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .tools([.list, .status, .assignment, .review]))
            guard case .text(let listing) = await h.engine.mcpReply(to: .call(.list, [:]), key: key) else {
                Issue.record("Missing project listing")
                return
            }
            #expect(listing.contains(worker) && listing.contains(job.id.uuidString))
            #expect(!listing.contains("hidden") && !listing.contains("Never expose"))
            #expect(await h.engine.mcpReply(to: .call(.status, ["session_id": worker]), key: key) == .text(listing))
            #expect(await h.engine.mcpReply(to: .call(.status, ["session_id": "hidden"]), key: key) == .refused)
            let journal = ManagerJournal(store: h.store)
            let other = try #require(try journal.read().jobs.last)
            #expect(await h.engine.mcpReply(to: .call(.assignment, ["assignment_id": other.id.uuidString]), key: key) == .refused)
            #expect(await h.engine.mcpReply(to: .call(.interrupt, ["session_id": worker, "request_id": UUID().uuidString]),
                                            key: key) == .refused)
            try journal.edit(expected: nil, event: "ask", at: h.clock.now) { $0.rules["review"] = .ask }
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .tools([.list, .status, .assignment]))
            h.clock.advance(by: 3600)
            #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
        }
    }

    @Test func editedBoardDeniesMCPInstructionsBeforeTheNextSchedulerTick() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, job: job, controls: [.send])
            let stub = try #require(h.agents.agent(of: worker))
            try h.store.upsert(try #require(try h.session(worker)).with(status: .idle, lastActivity: h.clock.now))
            let board = BoardStore(store: h.store)
            try board.setGoal(job.id, status: .paused, follows: nil)
            try board.setGoal(job.id, status: .active, follows: nil)
            let send = MCPRequest.call(.send, ["session_id": worker, "request_id": UUID().uuidString, "text": "Check"])
            #expect(await h.engine.mcpReply(to: send, key: key) == .refused)
            #expect(stub.calls.sends.isEmpty)
        }
    }

    @Test func controlsRequireOneExactManagedWorkerAndAUniqueRequest() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, job: job, controls: [.send, .interrupt])
            let notifications = DriveLog()
            await h.engine.setManagerNotifier { notifications.sink($0) }
            try ManagerJournal(store: h.store).edit(expected: nil, event: "fixture", at: h.clock.now) {
                $0.rules["delegate"] = .notify
            }
            let stub = try #require(h.agents.agent(of: worker))
            let request = UUID().uuidString
            func send(_ text: String, to id: String) async -> MCPReply {
                await h.engine.mcpReply(to: .call(.send, ["session_id": id, "request_id": request, "text": text]), key: key)
            }
            try h.store.upsert(try #require(try h.session(worker)).with(status: .idle, lastActivity: h.clock.now))
            #expect(await send("Check", to: "other") == .refused)
            for bad in ["/command", "@file", "!command", "token=abc"] { #expect(await send(bad, to: worker) == .refused) }
            #expect(await send("Check", to: worker) == .text("Delivered."))
            #expect(await send("Repeat", to: worker) == .refused)
            #expect(stub.calls.sends == ["Check"])
            #expect(await eventually { notifications.contains("send_message") })
            let interrupt = MCPRequest.call(.interrupt, ["session_id": worker, "request_id": UUID().uuidString])
            #expect(await h.engine.mcpReply(to: interrupt, key: key) == .text("Interrupt requested."))
            #expect(await h.engine.mcpReply(to: interrupt, key: key) == .refused)
            #expect(stub.calls.interrupts == 1)
        }
    }

    @Test func freshChallengeAndRevocationApplyToInFlightCalls() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let challenge = UUID()
        let proof = try MCPLink.Proof(.discover, challenge: challenge, signingKey: key)
        #expect(try proof.verifies(challenge))
        #expect(try !proof.verifies(UUID()))
        #expect(AgentEnvironment.strips(MCPLink.keyName))
        try await withHarness { h in
            let worker = try await h.start()
            _ = try Self.seed(h, worker: worker)
            let client = try await Self.enroll(h, key.publicKey.rawRepresentation)
            let executable = try #require(MCSocket.ProcessIdentity.executable(of: getpid()))
            let image = URL(fileURLWithPath: executable)
            let socket = h.paths.root.appendingPathComponent("mcp.sock").path
            let gate = PathGate()
            let endpoint = try MCPLink.listen(path: socket, helper: image) { publicKey, request in
                await gate.pass()
                return await h.engine.mcpReply(to: request, key: publicKey)
            }
            defer { gate.open(); endpoint.stop() }
            let pending = Task { try await MCPLink.exchange(.discover, path: socket, host: image, key: key) }
            for _ in 0..<300 where gate.arrived == 0 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(gate.arrived == 1)
            let journal = ManagerJournal(store: h.store)
            let revision = try journal.read().revision
            _ = try await h.engine.manage(.mcp(.revoke(client.id)), revision: revision)
            gate.open()
            #expect(try await pending.value == .refused)
            #expect(try journal.read().mcpClients?.isEmpty == true)
            #expect(try await MCPLink.exchange(.discover, path: socket, host: image, key: key) == .refused)
            await #expect(throws: SocketError.peerRejected) {
                try await MCPLink.exchange(.discover, path: socket, host: h.base, key: key)
            }
        }
    }
}

// MARK: - Enrollment and assignment bindings

extension MCPBridgeTests {
    @Test func untrustedFolderSuspendsEnrollmentRequestsAndPendingReview() async throws {
        let stub = StubAgent()
        let h = try await stubHarness([stub])
        defer { h.cleanup() }
        let worker = try await h.start(agent: .codex)
        var job = try Self.seed(h, worker: worker)
        let manager = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        let control = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        _ = try await Self.enroll(h, manager)
        _ = try await Self.enroll(h, control, job: job, controls: [.send])
        let state = try ManagerJournal(store: h.store).read()
        let client = try #require(state.mcpClients?.first)
        let status = MCPRequest.call(.status, ["session_id": worker])
        let idle = try #require(try h.session(worker)).with(status: .idle, lastActivity: h.clock.now)
        try h.store.upsert(idle)
        #expect(await h.engine.mcpReply(to: status, key: manager) != .refused)
        stub.emit(.notice(.warning(CodexSession.untrustedFolderWarning)))
        try #require(await eventually { await h.engine.flaggedSession(worker)?.restriction == .untrustedFolder })
        #expect(await h.engine.mcpReply(to: status, key: manager) == .refused)
        #expect(await h.engine.mcpReply(to: .call(.list, [:]), key: manager) == .text(""))
        let send = MCPRequest.call(.send, ["session_id": worker, "request_id": UUID().uuidString, "text": "Check"])
        #expect(await h.engine.mcpReply(to: send, key: control) == .refused)
        #expect(stub.calls.sends.isEmpty)
        let another = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        await #expect(throws: ManagerIssue.ineligible) {
            try await Self.enroll(h, another, role: .worker, job: job)
        }
        job.candidate = "fixture"
        #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
        #expect(try ManagerJournal(store: h.store).read().revision == state.revision)
    }

    @Test func changedWorkerRoleOrAgentInvalidatesScopedAccess() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, role: .worker, job: job)
            let original = try #require(try h.session(worker))
            let otherAgent = SessionInfo(id: worker, name: "fixture", projectPath: h.projectPath, status: .idle,
                                         lastActivity: h.clock.now, task: nil, agent: .codex, drive: .structured)
            for changed in [original.with(permissionMode: .plan), otherAgent] {
                try h.store.upsert(changed)
                #expect(await h.engine.mcpReply(to: .discover, key: key) == .refused)
                let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
                await #expect(throws: ManagerIssue.ineligible) {
                    try await Self.enroll(h, other, job: job, controls: [.send])
                }
            }
            try h.store.upsert(original)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "review", at: h.clock.now) { $0.jobs[0].reviewer = "reviewer" }
            let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            await #expect(throws: ManagerIssue.ineligible) {
                try await Self.enroll(h, other, role: .worker, job: job)
            }
        }
    }

    @Test func enrollmentRejectsInvalidScopesAndOnlyReclaimsExpiredClients() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let journal = ManagerJournal(store: h.store)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            let enrolled = try await Self.enroll(h, key)
            let before = try journal.read()
            let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            let now = Int(h.clock.now.timeIntervalSince1970)
            var spoof = MCPGrant(publicKey: other, role: .manager, project: h.projectPath, expires: now + 60)
            spoof.claims = [UUID()]
            let invalid = [
                spoof,
                MCPGrant(publicKey: Data([1]), role: .manager, project: h.projectPath, expires: now + 60),
                MCPGrant(publicKey: other, role: .manager, project: h.projectPath, expires: now + 86_401),
                MCPGrant(publicKey: other, role: .manager, project: h.projectPath, expires: now),
                MCPGrant(publicKey: key, role: .manager, project: h.projectPath, expires: now + 60),
                MCPGrant(id: enrolled.id, publicKey: other, role: .manager, project: h.projectPath, expires: now + 60),
                MCPGrant(publicKey: other, role: .manager, project: h.projectPath, assignment: job.id, expires: now + 60),
                MCPGrant(publicKey: other, role: .manager, project: h.projectPath, assignment: job.id,
                         session: worker, controls: [.send, .send], expires: now + 60),
                MCPGrant(publicKey: other, role: .worker, project: h.projectPath, assignment: UUID(),
                         session: worker, expires: now + 60)
            ]
            for grant in invalid {
                await #expect(throws: ManagerIssue.invalid) {
                    try await h.engine.manage(.mcp(.enroll(grant)), revision: before.revision)
                }
            }
            await #expect(throws: ManagerIssue.ineligible) {
                try await Self.enroll(h, other, job: job, controls: [.start])
            }
            await #expect(throws: ManagerIssue.stale) {
                try await h.engine.manage(.mcp(.revoke(UUID())), revision: before.revision)
            }
            #expect(try journal.read() == before)
            h.clock.advance(by: 3600)
            let replacement = try await Self.enroll(h, key)
            #expect(try journal.read().mcpClients?.map(\.id) == [replacement.id])
        }
    }

    @Test func inventoryOnlyClientsLoseAccessWithProviderPermission() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            _ = try Self.seed(h, worker: worker)
            await h.engine.useProjectSources([])
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key)
            let session = MCPRequest.call(.status, ["session_id": worker])
            #expect(await h.engine.mcpReply(to: session, key: key) != .refused)
            let journal = ManagerJournal(store: h.store)
            try journal.edit(expected: nil, event: "withdraw", at: h.clock.now) { $0.inventory?.resources[0].provider = false }
            #expect(await h.engine.mcpReply(to: session, key: key) == .refused)
        }
    }

    @Test func projectIdentityRequiresRealPrivateDirectories() async throws {
        try await withHarness { h in
            let path = h.projectPath
            let alias = h.base.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: URL(fileURLWithPath: path))
            #expect(throws: ManagerIssue.invalid) { try HostEngine.mcpProjectIdentity(alias.path) }
            #expect(throws: ManagerIssue.invalid) { try HostEngine.mcpProjectIdentity(path + "/missing") }
            try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: path + "/.git")
            #expect(throws: ManagerIssue.invalid) { try HostEngine.mcpProjectIdentity(path) }
        }
    }

    @Test func staleWorkerAndStartGrantsLoseEvenDiscovery() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let other = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let journal = ManagerJournal(store: h.store)
            let queued = ManagerAssignment(project: h.projectPath, objective: "Next", agent: .claude)
            try journal.edit(expected: nil, event: "next", at: h.clock.now) {
                $0.jobs.append(queued)
                $0.owners[other] = .managed
            }
            let reporter = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            let start = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, reporter, role: .worker, job: job)
            _ = try await Self.enroll(h, start, job: queued, controls: [.start])
            var state = try journal.read()
            let client = try #require(state.mcpClients?.last)
            #expect(await h.engine.checkMCPLaunch(queued, client: client, state: state, review: false))
            state.rules["delegate"] = .ask
            #expect(await !h.engine.checkMCPLaunch(queued, client: client, state: state, review: false))
            try journal.edit(expected: nil, event: "replace", at: h.clock.now) {
                $0.jobs[0].worker = other
                $0.jobs[2].phase = .cancelled
            }
            #expect(await h.engine.mcpReply(to: .discover, key: reporter) == .refused)
            #expect(await h.engine.mcpReply(to: .discover, key: start) == .refused)
            try journal.edit(expected: nil, event: "finish", at: h.clock.now) {
                $0.jobs[0].worker = worker
                $0.jobs[0].phase = .complete
            }
            #expect(await h.engine.mcpReply(to: .call(.result, ["text": "Claim"]), key: reporter) == .refused)
            try journal.edit(expected: nil, event: "prune", at: h.clock.now) { $0.jobs.removeAll() }
            #expect(await h.engine.mcpReply(to: .discover, key: reporter) == .refused)
            var orphan = MCPGrant(publicKey: reporter, role: .worker, project: h.projectPath, expires: client.expires)
            orphan.projectIdentity = client.projectIdentity
            try journal.edit(expected: nil, event: "incomplete", at: h.clock.now) { $0.mcpClients = [orphan] }
            #expect(await h.engine.mcpReply(to: .discover, key: reporter) == .refused)
            #expect(try journal.read().mcpReports == nil)
        }
    }
}

// MARK: - Dispatch and delivery

private extension HostEngine {
    func duringDispatch(_ request: MCPRequest, key: Data) async -> MCPReply {
        managerRunning = true
        defer { managerRunning = false }
        return await mcpReply(to: request, key: key)
    }
}

extension MCPBridgeTests {
    @Test func dispatchRechecksTheLiveAssignmentAndClientRole() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            var job = try Self.seed(h, worker: worker)
            let native = try ManagerJournal(store: h.store).read()
            #expect(await h.engine.mcpDispatchAllowed(job, state: native))
            let manager = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            let reporter = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, manager)
            _ = try await Self.enroll(h, reporter, role: .worker, job: job)
            var state = try ManagerJournal(store: h.store).read()
            let client = try #require(state.mcpClients?.first)
            let reportingClient = try #require(state.mcpClients?.last)
            job.candidate = "fixture"
            #expect(await h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            let gate = PathGate()
            let pending = Task { [job, state] in
                await gate.pass()
                return await h.engine.checkMCPLaunch(job, client: client, state: state, review: true)
            }
            pending.cancel()
            gate.open()
            #expect(await !pending.value)
            #expect(await !h.engine.checkMCPLaunch(job, client: reportingClient, state: state, review: true))
            state.mode = .paused
            #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            state.mode = .active
            for phase in [ManagerAssignment.Phase.complete, .cancelled, .ownerHold] {
                state.jobs[0].phase = phase
                #expect(await !h.engine.checkMCPLaunch(job, client: client, state: state, review: true))
            }
        }
    }

    @Test func reviewRequiresAnIdleManagedWorkerAndNativeEvidence() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let unrelated = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key)
            let request = MCPRequest.call(.review, ["assignment_id": job.id.uuidString])
            let journal = ManagerJournal(store: h.store)
            let notices = DriveLog()
            await h.engine.setManagerNotifier { notices.sink($0) }
            let session = try #require(try h.session(worker))
            try h.store.upsert(session.with(status: .working, lastActivity: h.clock.now))
            #expect(await h.engine.mcpReply(to: request, key: key) == .refused)
            try h.store.upsert(session.with(status: .done, lastActivity: h.clock.now))
            #expect(await h.engine.duringDispatch(request, key: key) == .refused)
            try journal.edit(expected: nil, event: "manual", at: h.clock.now) { $0.owners[worker] = .manual }
            #expect(await h.engine.mcpReply(to: request, key: key) == .refused)
            let status = MCPRequest.call(.status, ["session_id": unrelated])
            guard case .text(let info) = await h.engine.mcpReply(to: status, key: key) else {
                Issue.record("Missing status for an unassigned session")
                return
            }
            #expect(info.hasSuffix("assignment none"))
            try journal.edit(expected: nil, event: "managed", at: h.clock.now) {
                $0.owners[worker] = .managed
                $0.rules["delegate"] = .notify
            }
            guard case .text = await h.engine.mcpReply(to: request, key: key) else {
                Issue.record("Expected a native review check")
                return
            }
            #expect(await eventually { notices.contains("request_review") })
            // This single-step plan has no independent review step or verified checkout.
            #expect(try journal.read().jobs.first?.phase == .blocked)
            #expect(try h.store.sessions().count == 2)
        }
    }

    @Test func expiryBetweenDiscoveryAndRecordingRejectsTheReport() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, role: .worker, job: job)
            let initial = h.clock.now
            let clock = Mutex(initial)
            let host = Self.bridgeHost(h) {
                clock.withLock { now in
                    defer { now = initial.addingTimeInterval(3600) }
                    return now
                }
            }
            let request = MCPRequest.call(.progress, ["text": "Claim"])
            #expect(await host.mcpReply(to: request, key: key) == .refused)
            #expect(try ManagerJournal(store: h.store).read().mcpReports == nil)
        }
    }

    @Test func claimsSurviveQueuedAndUnknownDeliveryWithNoReplay() async throws {
        let agent = ComposeAgent()
        let (h, _) = try await composeHarness([agent])
        defer { h.cleanup() }
        let worker = try await h.start()
        let job = try Self.seed(h, worker: worker)
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        _ = try await Self.enroll(h, key, job: job, controls: [.send])
        let journal = ManagerJournal(store: h.store)
        let session = try #require(try h.session(worker))
        try h.store.upsert(session.with(status: .idle, lastActivity: h.clock.now))
        func message(_ uuid: UUID) -> MCPRequest {
            .call(.send, ["session_id": worker, "request_id": uuid.uuidString, "text": "Check"])
        }
        let first = UUID()
        let second = UUID()
        #expect(await h.engine.duringDispatch(message(first), key: key) == .refused)
        #expect(try journal.read().mcpClients?.first?.claims == nil)
        agent.receipt = .queued
        #expect(await h.engine.mcpReply(to: message(first), key: key) == .text("Queued."))
        #expect(await h.engine.mcpReply(to: message(first), key: key) == .refused)
        agent.sendFailure = .notRunning
        #expect(await h.engine.mcpReply(to: message(second), key: key) == .uncertain)
        #expect(await h.engine.mcpReply(to: message(second), key: key) == .refused)
        #expect(try journal.read().mcpClients?.first?.claims == [first, second])
        try journal.edit(expected: nil, event: "full", at: h.clock.now) {
            $0.mcpClients?[0].claims = (0..<64).map { _ in UUID() }
        }
        #expect(await h.engine.mcpReply(to: message(UUID()), key: key) == .refused)
        #expect(agent.calls.inputs.map(\.text) == ["Check", "Check"])
    }

    @Test func staleControlCannotClaimAfterRevocationOrACompetingRequest() async throws {
        try await withHarness { h in
            let worker = try await h.start()
            let job = try Self.seed(h, worker: worker)
            let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
            _ = try await Self.enroll(h, key, job: job, controls: [.send])
            var state = try ManagerJournal(store: h.store).read()
            let client = try #require(state.mcpClients?.first)
            let first = UUID()
            try state.claimMCPRequest(first, for: client)
            #expect(throws: ManagerIssue.stale) { try state.claimMCPRequest(UUID(), for: client) }
            #expect(state.mcpClients?.first?.claims == [first])
            state.mcpClients = []
            #expect(throws: ManagerIssue.stale) { try state.claimMCPRequest(first, for: client) }
            #expect(state.mcpClients == [])
        }
    }
}

// MARK: - Stdio requests and cancellation

private extension MCPServer {
    // Deliver complete frames in one actor turn to exercise pre-exchange cancellation.
    func receiveBatch(_ frames: [String]) {
        for frame in frames { receive(Data(frame.utf8)) }
    }
}

extension MCPBridgeTests {
    @Test func stdioDistinguishesProtocolErrorsFromToolResults() async throws {
        let output = Output()
        let server = MCPServer { request in
            switch request {
            case .discover: return .refused
            case .call(.brief, _): return .uncertain
            case .call(.list, _): return .text(String(repeating: "b", count: MCPLink.maxBytes))
            default: throw SocketError.closed
            }
        } write: { output.write($0) }
        await server.receiveBatch([
            #"{"jsonrpc":"2.0","id":0,"method":"ping","result":{}}"#,
            #"{"jsonrpc":"2.0","id":"hello","method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":[]}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":""}}"#,
            Self.initialize, Self.ready,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/list","params":{"cursor":"x"}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"resources/read"}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/list","params":{"_meta":{}}}"#,
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_brief"}}"#,
            #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"list_sessions"}}"#,
            #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"get_session_status","arguments":{"session_id":"one"}}}"#,
            #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"send_message","arguments":{"session_id":"one","request_id":"\#(UUID())","provider":"extra"}}}"#
        ])
        await server.drain()
        let values = output.values
        #expect(values.count == 12)
        #expect(values.first?["id"] == .null)
        #expect(values.first?["error"]?["code"] == .number(-32600))
        #expect(values.first { $0["id"] == .string("hello") }?["result"] == .object([:]))
        let codes: [Double: Double] = [
            2: -32602, 3: -32602, 4: -32602, 5: -32601, 6: -32001, 8: -32603, 9: -32000, 10: -32602
        ]
        for (id, code) in codes {
            #expect(values.first { $0["id"] == .number(id) }?["error"]?["code"] == .number(code))
        }
        let uncertain = try #require(values.first { $0["id"] == .number(7) }?["result"])
        #expect(uncertain["isError"] == .bool(true))
        #expect(uncertain["content"] == .array([.object([
            "type": .string("text"), "text": .string("Delivery uncertain. Check the session before retrying.")
        ])]))
    }

    @Test func boundedCallsRejectDuplicatesAndCancelBeforeExchange() async throws {
        let output = Output()
        let gate = PathGate()
        defer { gate.open() }
        let server = MCPServer { _ in
            await gate.pass()
            return .tools([])
        } write: { output.write($0) }
        let requests = (3...10).map { #"{"jsonrpc":"2.0","id":\#($0),"method":"tools/list"}"# }
        let cancel = #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":2}}"#
        await server.receiveBatch([Self.initialize, Self.ready, Self.list, Self.list] + requests + [cancel])
        gate.open()
        await server.drain()
        #expect(gate.arrived == 7)
        let values = output.values
        #expect(!values.contains { $0["id"] == .number(2) })
        #expect(values.first { $0["id"] == .null }?["error"]?["code"] == .number(-32600))
        #expect(values.first { $0["id"] == .number(10) }?["error"]?["code"] == .number(-32000))
        #expect(values.filter { $0["result"]?["tools"] == .array([]) }.count == 7)
    }

    @Test func unreadableStdinCancelsOutstandingExchange() async throws {
        let output = Output()
        let entered = Mutex(false)
        let server = MCPServer { _ in
            entered.withLock { $0 = true }
            try await Task.sleep(for: .seconds(5))
            return .tools([])
        } write: { output.write($0) }
        await server.receiveBatch([Self.initialize, Self.ready, Self.list])
        try #require(await eventually { entered.withLock { $0 } })
        // A directory descriptor fails a read with EISDIR instead of reporting EOF.
        try await withHarness { h in
            let fd = open(h.base.path, O_RDONLY | O_DIRECTORY)
            try #require(fd >= 0)
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            await server.run(input: input)
        }
        #expect(output.values.map { $0["id"] } == [.number(1)])
    }
}

// MARK: - Local helper and signed socket

extension MCPBridgeTests {
    private static func testImage() throws -> URL {
        URL(fileURLWithPath: try #require(MCSocket.ProcessIdentity.executable(of: getpid())))
    }

    private static func bridgeHost(_ h: EngineHarness, clock: @escaping @Sendable () -> Date) -> HostEngine {
        HostEngine(store: h.store, rules: .init(home: HostEngine.noHome),
                   tmux: .init(runner: h.runner, tmux: URL(fileURLWithPath: h.config.tmuxPath), server: "mc-fake"),
                   notifier: nil, paths: h.paths, config: h.config, clock: clock,
                   gitTools: .none, hookProcesses: FakeHookProcesses(), agentEnvironment: { [:] })
    }

    @Test func optionalHostListenerOnlyRoutesWhileTheHostIsAlive() async throws {
        try await withHarness { h in
            let image = try Self.testImage()
            let key = Curve25519.Signing.PrivateKey()
            #expect(try h.engine.listenForMCP(in: h.base) == nil)
            try FileManager.default.createSymbolicLink(at: h.base.appendingPathComponent(MCPLink.program),
                                                       withDestinationURL: image)
            _ = try Self.seed(h, worker: "fixture")
            _ = try await Self.enroll(h, key.publicKey.rawRepresentation)
            func listener() async throws -> UnixSocketServer {
                let host = Self.bridgeHost(h) { h.clock.now }
                let endpoint = try #require(try host.listenForMCP(in: h.base))
                let response = try await MCPLink.exchange(.discover, path: endpoint.path, host: image, key: key)
                #expect(response == .tools([.list, .status, .assignment, .review]))
                withExtendedLifetime(host) {}
                return endpoint
            }
            let endpoint = try await listener()
            defer { endpoint.stop() }
            #expect(try await MCPLink.exchange(.discover, path: endpoint.path, host: image, key: key) == .refused)
        }
    }

    @Test func linkRejectsForeignHelpersAndMalformedOrReplayedProofs() async throws {
        try await withHarness { h in
            let image = try Self.testImage()
            let key = Curve25519.Signing.PrivateKey()
            let handler: MCPLink.Handler = { _, _ in
                Issue.record("A rejected connection must never reach the host")
                return .refused
            }
            let foreign = try MCPLink.listen(path: h.paths.root.appendingPathComponent("wrong").path,
                                             helper: h.base, handle: handler)
            defer { foreign.stop() }
            // Observe the listener directly. Its immediate close can race the
            // client's independent host identity check in a full exchange.
            let rejected = try await UnixSocketClient.connect(path: foreign.path)
            await rejected.setReceiveTimeout(.seconds(5))
            #expect(try await rejected.readLine() == nil)
            await rejected.close()
            let endpoint = try MCPLink.listen(path: h.paths.root.appendingPathComponent("test").path,
                                              helper: image, handle: handler)
            defer { endpoint.stop() }
            let proof = try MCPLink.Proof(.discover, challenge: UUID(), signingKey: key)
            let oversized = Data(repeating: 97, count: MCPLink.maxBytes + 1) + Data([10])
            for frame in [try LineCodec.encode(proof), Data("invalid\n".utf8), oversized] {
                let connection = try await UnixSocketClient.connect(path: endpoint.path)
                await connection.setReceiveTimeout(.seconds(5))
                let line = try #require(try await connection.readLine())
                let challenge = try LineCodec.decode(UUID.self, from: line)
                #expect(try !proof.verifies(challenge))
                try await connection.write(frame)
                #expect(try await connection.readLine() == nil)
                await connection.close()
            }
        }
    }

    @Test func linkRejectsAnOversizedChallengeBeforeSigning() async throws {
        try await withHarness { h in
            let image = try Self.testImage()
            let key = Curve25519.Signing.PrivateKey()
            // Keep the JSON valid, one byte over the 64-byte limit before the newline.
            let line = try LineCodec.encode(UUID())
            let challenge = Data(repeating: 32, count: 66 - line.count) + line
            let (observations, observer) = AsyncStream<Bool>.makeStream()
            let path = h.paths.root.appendingPathComponent("long").path
            let endpoint = try UnixSocketServer(path: path, idleTimeout: .seconds(5)) { connection in
                defer { observer.finish() }
                do {
                    try await connection.write(challenge)
                    // Stay connected through the client's host identity check.
                    let proof = try await connection.readLine()
                    observer.yield(proof == nil)
                } catch { Issue.record(error) }
            }
            try endpoint.start()
            defer { endpoint.stop() }
            await #expect(throws: SocketError.closed) {
                try await MCPLink.exchange(.discover, path: path, host: image, key: key)
            }
            var iterator = observations.makeAsyncIterator()
            let closedWithoutProof = await iterator.next()
            #expect(closedWithoutProof == true)
        }
    }

    @Test func linkDropsOversizedResultsAndCancelsPendingHandlerOnDisconnect() async throws {
        try await withHarness { h in
            let image = try Self.testImage()
            let key = Curve25519.Signing.PrivateKey()
            let entered = Mutex(false)
            let cancelled = Mutex(false)
            let endpoint = try MCPLink.listen(path: h.paths.root.appendingPathComponent("test").path, helper: image) {
                _, request in
                if request == .discover { return .text(String(repeating: "x", count: MCPLink.maxBytes)) }
                entered.withLock { $0 = true }
                do { try await Task.sleep(for: .seconds(15)) }
                catch { cancelled.withLock { $0 = Task.isCancelled } }
                return .refused
            }
            defer { endpoint.stop() }
            await #expect(throws: SocketError.closed) {
                try await MCPLink.exchange(.discover, path: endpoint.path, host: image, key: key)
            }
            let call = Task { try await MCPLink.exchange(.call(.brief, [:]), path: endpoint.path, host: image, key: key) }
            try #require(await eventually { entered.withLock { $0 } })
            call.cancel()
            await #expect(throws: SocketError.closed) { try await call.value }
            #expect(await eventually { cancelled.withLock { $0 } })
        }
    }
}
