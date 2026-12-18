import Foundation
import MCProtocol
import Security
import Testing
@testable import MCHost

private let target = DeploymentTarget(repository: "sample/site", environment: .staging, tag: "release-3",
                                      deploy: "ship.yml", recover: "restore.yaml", healthHost: "stage.example.org")
private let base = String(repeating: "a", count: 40)
private let candidate = String(repeating: "b", count: 40)
private let reference = String(repeating: "c", count: 40)

private final class FixtureDeploymentHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let code = url.path == "/redirect" ? 307 : 200
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = url.path == "/oversize" ? Data(repeating: 0, count: 1_048_577) : Data("{}".utf8)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private extension HostEngine {
    func useDeploymentFixture(_ server: FixtureActions, key: RecordingKeychain) {
        deploymentAPI = DeploymentAPI(backend: key, send: { try await server.send($0) })
    }

    func apply(_ action: DeploymentCommand, to state: ManagerState) async throws -> ManagerState {
        try await manage(.deployment(action), revision: state.revision)
    }
}

private actor FixtureActions {
    enum Fault {
        case changed, moved, mutable, missing, lost, duplicate, wrongRun, waiting, unhealthy, failed, noHealth, badSHA
        case inactive, sharedWorkflow, foreignHealth, unrelatedSite, invalidReceipt, truncated, rerun
    }
    var fault: Fault?
    var live = base
    var healthy = true
    var requests = [[String: String]]()
    var calls = 0
    var workflow = 0
    var lastHookCall: Int?
    private enum Step { case inspect, health, verify, dispatch, run }
    private var hooks = [Step: @Sendable () async throws -> Void]()

    func set(_ fault: Fault?) { self.fault = fault }
    func onInspect(_ hook: @escaping @Sendable () async throws -> Void) { hooks[.inspect] = hook }
    func onHealth(_ hook: @escaping @Sendable () async throws -> Void) { hooks[.health] = hook }
    func onVerify(_ hook: @escaping @Sendable () async throws -> Void) { hooks[.verify] = hook }
    func onDispatch(_ hook: @escaping @Sendable () async throws -> Void) { hooks[.dispatch] = hook }
    func onRun(_ hook: @escaping @Sendable () async throws -> Void) { hooks[.run] = hook }

    private func beforeReply(_ step: Step) async throws {
        guard let hook = hooks.removeValue(forKey: step) else { return }
        lastHookCall = calls
        try await hook()
    }

    func send(_ request: URLRequest) async throws -> Data {
        calls += 1
        func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let url = try #require(request.url)
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        if url.host == target.healthHost {
            try await beforeReply(.health)
            #expect(authorization == nil)
            #expect(url.path == "/.well-known/octopod-health")
            if fault == .noHealth { throw URLError(.timedOut) }
            let revision = fault == .moved ? candidate : live
            return try data(["repository": target.repository, "environment": fault == .foreignHealth ? "production" : "staging",
                             "healthy": healthy && fault != .unhealthy && fault != .unrelatedSite,
                             "revision": fault == .unrelatedSite ? reference : revision])
        }
        #expect(url.host == "api.github.com")
        #expect(authorization == "Bearer fixture")
        #expect(url.path.hasPrefix("/repos/sample/site"))
        let path = String(url.path.dropFirst("/repos/sample/site".count))
        switch path {
        case "": return try data(["full_name": "sample/site", "id": 45])
        case "/environments/staging": return try data(["id": 77, "name": "staging", "protection_rules": []])
        case "/releases/tags/release-3": return try data(["tag_name": "release-3", "immutable": fault != .mutable, "id": 33])
        case "/git/ref/tags/release-3": return try data(["object": ["sha": reference, "type": "commit"]])
        case "/actions/workflows/ship.yml", "/actions/workflows/restore.yaml":
            return try data(["id": path.hasSuffix(target.deploy) || fault == .sharedWorkflow ? 2 : 3,
                             "state": fault == .inactive ? "disabled_manually" : "active",
                             "path": ".github/workflows/" + url.lastPathComponent])
        case "/contents/.github/workflows/ship.yml", "/contents/.github/workflows/restore.yaml":
            #expect(url.query == "ref=" + reference)
            if path.hasSuffix(target.recover) { try await beforeReply(.inspect) }
            return try data(["sha": fault == .changed ? base : reference, "type": "file"])
        case "/git/commits/" + base, "/git/commits/" + candidate:
            try await beforeReply(.verify)
            return try data(["sha": fault == .badSHA ? reference : url.lastPathComponent])
        case "/actions/workflows/2/dispatches", "/actions/workflows/3/dispatches":
            #expect(request.httpMethod == "POST")
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            #expect(body["ref"] as? String == "refs/tags/release-3")
            let inputs = try #require(body["inputs"] as? [String: String])
            #expect(inputs["expected_revision"] == live)
            #expect(inputs["environment"] == "staging")
            workflow = path.contains("/2/") ? 2 : 3
            #expect(inputs["revision"] == (workflow == 2 ? candidate : base))
            requests.append(inputs)
            try await beforeReply(.dispatch)
            if fault == .lost { throw URLError(.timedOut) }
            return try data(["workflow_run_id": fault == .invalidReceipt ? 0 : 13])
        case "/actions/runs/13", "/actions/workflows/2/runs":
            let inputs = try #require(requests.last)
            let run: [String: Any] = [
                "id": 13, "event": "workflow_dispatch", "workflow_id": workflow, "run_attempt": fault == .rerun ? 2 : 1,
                "repository": ["id": 45], "display_title": "Octopod " + (inputs["operation_id"] ?? ""),
                "head_sha": fault == .wrongRun ? base : reference, "status": fault == .waiting ? "waiting" : "completed",
                "conclusion": fault == .failed ? "failure" : "success"
            ]
            if path.hasSuffix("/runs") {
                let items = fault == .missing ? [] : fault == .duplicate ? [run, run] : [run]
                return try data(["total_count": fault == .truncated ? items.count + 1 : items.count, "workflow_runs": items])
            }
            if fault != .waiting, fault != .failed {
                live = inputs["revision"] ?? ""
                healthy = fault != .unhealthy
            }
            try await beforeReply(.run)
            return try data(run)
        default:
            Issue.record("Unexpected route \(path)")
            throw URLError(.badURL)
        }
    }
}

struct DeploymentTests {
    @Test func ephemeralTransportRequiresACompleteBoundedReply() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        await host.engine.useDeploymentKeychain(RecordingKeychain()) {
            let config = URLSessionExchanger.makeConfiguration()
            config.protocolClasses = [FixtureDeploymentHTTP.self]
            return config
        }
        let transport = try #require(await host.engine.deploymentAPI)
        func read(_ path: String) async throws -> Data {
            try await transport.send(URLRequest(url: URL(string: "https://example.invalid/" + path)!))
        }
        #expect(try await read("success") == Data("{}".utf8))
        for path in ["redirect", "oversize"] {
            await #expect(throws: DeploymentState.Problem.unavailable) { _ = try await read(path) }
        }
    }

    @Test func newHostHasNoLiveDeploymentTransport() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        #expect(await h.engine.deploymentAPI == nil)
        let absent = try await h.engine.apply(.inspect(target), to: active)
        #expect(absent.deployment?.problem == .credentials)
        let key = RecordingKeychain()
        await h.engine.useDeploymentKeychain(key)
        let blank = try await h.engine.apply(.inspect(target), to: absent)
        #expect(blank.deployment?.problem == .credentials)
        #expect(key.calls.first?.query[kSecAttrAccount as String] as? String == target.repository)
        #expect(key.calls.first?.query[kSecAttrService as String] as? String == "app.missioncontrol.deployment")

        // A self-contained JSON response has no HTTP status and cannot prove success.
        let transport = try #require(await h.engine.deploymentAPI)
        let inline = try #require(URL(string: "data:application/json,%7B%7D"))
        await #expect(throws: DeploymentState.Problem.unavailable) {
            try await transport.send(URLRequest(url: inline))
        }
    }

    @Test func ownerCardNamesThePinnedPairAndIsConsumedOnce() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        _ = try await enable(h, server)
        let grouped = String(candidate.prefix(20)) + " " + String(candidate.suffix(20))
        let commands = [
            "/inspectdeploy sample/site staging release-3 ship.yml restore.yaml stage.example.org",
            "/enrolldeploy", "/deploy " + grouped, "/deploycheck", "/recover", "/deploycheck", "/forgetdeploy"
        ]
        for command in commands {
            guard case .preview(let preview, let action) = await h.engine.handleTelegram(.chat(command)) else {
                Issue.record("Missing preview for \(command)")
                return
            }
            #expect(preview.contains(target.repository))
            #expect(preview.contains(target.recover))
            #expect(preview.contains(target.deploy))
            #expect(TelegramJournal.safe(preview))
            if command.hasPrefix("/deploy ") { #expect(preview.contains(grouped)) }
            guard case .text(let result) = await h.engine.handleTelegram(.confirm(action)) else {
                Issue.record("Missing evidence for \(command)")
                return
            }
            #expect(TelegramJournal.safe(result))
            if case .text(let replay) = await h.engine.handleTelegram(.confirm(action)) {
                #expect(replay == ManagerIssue.stale.rawValue)
            }
        }
        #expect(await server.requests.count == 2)
    }

    private func enable(_ h: EngineHarness, _ server: FixtureActions, credentials: Bool = true) async throws -> ManagerState {
        let key = RecordingKeychain()
        if credentials { key.copyResult = (errSecSuccess, Data("fixture".utf8)) }
        await h.engine.useDeploymentFixture(server, key: key)
        return try await h.engine.manage(.enable, revision: ManagerState().revision)
    }

    private func enroll(_ h: EngineHarness, _ server: FixtureActions) async throws -> ManagerState {
        let active = try await enable(h, server)
        let preview = try await h.engine.apply(.inspect(target), to: active)
        #expect(preview.deployment?.enrolled == false)
        #expect(DeploymentCommand.deploy(candidate).confirmation(in: preview) == nil)
        let result = try await h.engine.apply(.enroll, to: preview)
        #expect(result.deployment?.enrolled == true)
        return result
    }

    @Test func explicitDeploymentThenSeparateRecovery() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        #expect(DeploymentCommand.enroll.confirmation(in: ready) == nil)
        #expect(DeploymentCommand.refresh.confirmation(in: ready) == nil)
        #expect(ready.authority(.deploy) == .ask)
        #expect(ready.authority(.recover) == .ask)
        let preview = try #require(DeploymentCommand.deploy(candidate).confirmation(in: ready))
        #expect(TelegramJournal.safe(preview))
        #expect(preview.contains(target.deploy))
        let sent = try await h.engine.apply(.deploy(candidate), to: ready)
        #expect(sent.deployment?.operation?.status == .waiting)
        #expect(DeploymentCommand.recover.confirmation(in: sent) == nil)
        await #expect(throws: ManagerIssue.stale) { _ = try await h.engine.apply(.deploy(candidate), to: ready) }
        let done = try await h.engine.apply(.refresh, to: sent)
        #expect(done.deployment?.operation?.status == .succeeded)
        #expect(done.deployment?.recovery == base)
        #expect(done.deployment?.live?.revision == candidate)
        let blocked = try await h.engine.manage(.policy(.recover, .forbidden, project: nil), revision: done.revision)
        #expect(DeploymentCommand.recover.confirmation(in: blocked) == nil)
        await #expect(throws: ManagerIssue.restricted) { _ = try await h.engine.apply(.recover, to: blocked) }
        let allowed = try await h.engine.manage(.policy(.recover, .ask, project: nil), revision: blocked.revision)
        let restoring = try await h.engine.apply(.recover, to: allowed)
        let back = try await h.engine.apply(.refresh, to: restoring)
        #expect(back.deployment?.live?.revision == base)
        #expect(back.deployment?.operation?.status == .succeeded)
        let effects = await server.requests
        #expect(effects.count == 2)
        #expect(effects[0]["operation_id"] != effects[1]["operation_id"])
        #expect(!String(decoding: try JSONEncoder().encode(back), as: UTF8.self).contains("fixture"))
        let removed = try await h.engine.apply(.forget, to: back)
        #expect(removed.deployment == nil)
    }

    @Test(arguments: [DeploymentCommand.enroll, .deploy(candidate), .recover])
    func shutdownDuringPreflightPreventsEnrollmentAndDispatch(_ command: DeploymentCommand) async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let engine = host.engine
        let active = try await enable(host, server)
        var state = try await engine.apply(.inspect(target), to: active)
        if command != .enroll { state = try await engine.apply(.enroll, to: state) }
        if command == .recover {
            let sent = try await engine.apply(.deploy(candidate), to: state)
            state = try await engine.apply(.refresh, to: sent)
        }
        let ready = state
        let prior = await server.requests
        await server.onHealth { await engine.shutdownSessions() }
        await #expect(throws: ManagerIssue.stale) { try await engine.apply(command, to: ready) }
        #expect(try await engine.managerJournal.read() == ready)
        #expect(await server.requests == prior)
    }

    @Test(arguments: [true, false], [true, false])
    func shutdownBetweenDeploymentChecksSkipsTheNextRead(inspecting: Bool, afterWorkflows: Bool) async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let engine = host.engine
        let server = FixtureActions()
        let ready = inspecting ? try await enable(host, server) : try await enroll(host, server)
        let action: DeploymentCommand = inspecting ? .inspect(target) : .deploy(candidate)
        if afterWorkflows {
            await server.onInspect { await engine.shutdownSessions() }
        } else if inspecting {
            await server.onHealth { await engine.shutdownSessions() }
        } else {
            await server.onVerify { await engine.shutdownSessions() }
        }
        await #expect(throws: ManagerIssue.stale) { try await engine.apply(action, to: ready) }
        let stopped = try #require(await server.lastHookCall)
        #expect(await server.calls == stopped)
        #expect(await server.requests.isEmpty)
        #expect(try await engine.managerJournal.read() == ready)
    }

    @Test func shutdownDuringRunLookupPreservesRecoveredIDWithoutStartingHealthCheck() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let engine = host.engine
        let ready = try await enroll(host, server)
        await server.set(.lost)
        let sent = try await engine.apply(.deploy(candidate), to: ready)
        await server.set(.missing)
        let missing = try await engine.apply(.refresh, to: sent)
        let prior = try #require(missing.deployment?.operation)
        #expect(prior.run == nil && prior.unverifiedSite?.revision == base)
        let notices = LogCollector()
        await engine.setManagerNotifier { notices.onLog($0) }
        await server.set(nil)
        await server.onRun { await engine.shutdownSessions() }
        let checked = try await engine.apply(.refresh, to: missing)
        let stopped = try #require(await server.lastHookCall)
        #expect(await server.calls == stopped)
        let saved = try #require(checked.deployment?.operation)
        #expect(saved.id == prior.id && saved.run == 13)
        #expect(saved.status == .uncertain && checked.deployment?.problem == .uncertain)
        #expect(saved.unverifiedSite == prior.unverifiedSite)
        #expect(checked.deployment?.live == missing.deployment?.live)
        #expect(try await engine.managerJournal.read() == checked)
        #expect(notices.all.isEmpty)

        let restored = try EngineHarness(sharedStore: host.store)
        defer { restored.cleanup() }
        let key = RecordingKeychain()
        key.copyResult = (errSecSuccess, Data("fixture".utf8))
        await restored.engine.useDeploymentFixture(server, key: key)
        await restored.engine.reconcileDeployment(firstTick: true)
        let result = try await restored.engine.managerJournal.read()
        #expect(result.deployment?.operation?.id == prior.id)
        #expect(result.deployment?.operation?.status == .succeeded)
        #expect(result.deployment?.live?.revision == candidate)
        #expect(await server.requests.count == 1)
    }

    @Test func pausingDuringDeploymentNotificationReturnsTheLatestSnapshot() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let engine = host.engine
        let sent = try await engine.apply(.deploy(candidate), to: ready)
        let journal = await engine.managerJournal
        await engine.setManagerNotifier { [weak engine] text in
            do {
                let receipt = try journal.read()
                #expect(receipt.deployment?.operation?.status == .succeeded)
                #expect(text == receipt.deployment?.summary)
                _ = try await engine?.manage(.pause, revision: receipt.revision)
            } catch { Issue.record(error) }
        }
        let reply = try await engine.apply(.refresh, to: sent)
        let current = try journal.read()
        #expect(current.mode == .paused)
        #expect(reply == current)
    }

    @Test func shutdownRefusesAnOutstandingDeploymentCardBeforePreflight() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let command = "/deploy \(candidate.prefix(20)) \(candidate.suffix(20))"
        guard case .preview(_, let card) = await host.engine.handleTelegram(.chat(command)) else {
            Issue.record("Missing deployment preview")
            return
        }
        let calls = await server.calls
        await host.engine.shutdownSessions()
        guard case .text(let reply) = await host.engine.handleTelegram(.confirm(card)) else {
            Issue.record("Missing refusal")
            return
        }
        #expect(reply == ManagerIssue.unavailable.rawValue)
        #expect(await server.calls == calls)
        #expect(try await host.engine.managerJournal.read() == ready)
    }

    @Test(arguments: [true, false])
    func shutdownDuringDispatchPreservesTheReceiptAndRevocationOnRestart(lost: Bool) async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let engine = host.engine
        if lost { await server.set(.lost) }
        await server.onDispatch {
            let claim = try await engine.managerJournal.read()
            #expect(claim.deployment?.operation?.status == .uncertain)
            _ = try await engine.manage(.policy(.deploy, .forbidden, project: nil), revision: claim.revision)
            await engine.shutdownSessions()
        }
        let pending = try await engine.apply(.deploy(candidate), to: ready)
        let operation = try #require(pending.deployment?.operation)
        #expect(operation.status == (lost ? .uncertain : .waiting))
        #expect(operation.run == (lost ? nil : 13))
        #expect(pending.authority(.deploy) == .forbidden)
        let calls = await server.calls
        await engine.reconcileDeployment(firstTick: true)
        #expect(await server.calls == calls)
        #expect(try await engine.managerJournal.read() == pending)

        let restored = try EngineHarness(sharedStore: host.store)
        defer { restored.cleanup() }
        let key = RecordingKeychain()
        key.copyResult = (errSecSuccess, Data("fixture".utf8))
        await restored.engine.useDeploymentFixture(server, key: key)
        await server.set(nil)
        restored.clock.advance(by: 86_400)
        await restored.engine.reconcileDeployment(firstTick: true)
        let result = try await restored.engine.managerJournal.read()
        #expect(result.authority(.deploy) == .forbidden)
        #expect(result.deployment?.operation?.id == operation.id)
        #expect(result.deployment?.operation?.status == .succeeded)
        #expect(result.deployment?.live?.revision == candidate)
        #expect(await server.requests.map { $0["operation_id"] } == [operation.id.uuidString])
    }

    @Test(arguments: [true, false], [true, false])
    func deploymentReceiptsAreSavedButOnlyAnnouncedWhileRunning(shutdown: Bool, verified: Bool) async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let engine = host.engine
        let sent = try await engine.apply(.deploy(candidate), to: ready)
        let notices = LogCollector()
        await engine.setManagerNotifier { notices.onLog($0) }
        if !verified { await server.set(.unrelatedSite) }
        if shutdown { await server.onHealth { await engine.shutdownSessions() } }
        let checked = try await engine.apply(.refresh, to: sent)
        let saved = try #require(try await engine.managerJournal.read().deployment)
        #expect(saved == checked.deployment)
        #expect(saved.operation?.id == sent.deployment?.operation?.id)
        #expect(saved.operation?.status == (verified ? .succeeded : .uncertain))
        #expect(saved.live?.revision == (verified ? candidate : base))
        if !verified {
            #expect(saved.operation?.unverifiedSite?.healthy == false)
            #expect(saved.operation?.unverifiedSite?.revision == reference)
            #expect(saved.summary.contains("unhealthy"))
        }
        #expect(notices.all == (shutdown ? [] : [saved.summary]))
        await engine.reconcileDeployment()
        #expect(try await engine.managerJournal.read() == checked)
        #expect(notices.all == (shutdown ? [] : [saved.summary]))
    }

    @Test(arguments: [FixtureActions.Fault.lost, .invalidReceipt])
    fileprivate func lostReceiptNeverReplaysAndNeedsOneRun(_ fault: FixtureActions.Fault) async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        await server.set(fault)
        var state = try await h.engine.apply(.deploy(candidate), to: ready)
        #expect(state.deployment?.operation?.status == .uncertain)
        for action in [DeploymentCommand.deploy(candidate), .recover, .forget, .inspect(target)] {
            #expect(action.confirmation(in: state) == nil)
        }
        for issue in [FixtureActions.Fault.missing, .duplicate, .truncated, .wrongRun, .rerun] {
            await server.set(issue)
            state = try await h.engine.apply(.refresh, to: state)
            #expect(state.deployment?.operation?.status == .uncertain)
            #expect(state.deployment?.operation?.unverifiedSite?.healthy == true)
            #expect(state.deployment?.operation?.run == nil)
            #expect(state.deployment?.live?.revision == base)
        }
        await server.set(nil)
        h.clock.advance(by: 86_400)
        await h.engine.reconcileDeployment()
        #expect(try await h.engine.managerJournal.read().deployment?.operation?.status == .uncertain)
        await h.engine.reconcileDeployment(firstTick: true)
        let restored = try await h.engine.managerJournal.read()
        #expect(restored.deployment?.operation?.status == .succeeded)
        #expect(await server.requests.count == 1)
    }

    @Test func malformedOrUntrustedTargetsNeverReachGitHub() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let active = try await enable(h, server, credentials: false)
        for (repo, workflow, host) in [("../bad", "one.yml", target.healthHost), ("sample/site", "../one.yml", target.healthHost),
                                      (target.repository, "restore.yaml", target.healthHost), (target.repository, "one.yml", "localhost"),
                                      (target.repository, "one.yml", "127.0.0.1"), (target.repository, "one.yml", "example.org?x=y")] {
            let bad = DeploymentTarget(repository: repo, environment: .production, tag: target.tag, deploy: workflow,
                                       recover: target.recover, healthHost: host)
            #expect(DeploymentCommand.inspect(bad).confirmation(in: active) == nil)
        }
        let blocked = try await h.engine.apply(.inspect(target), to: active)
        #expect(blocked.deployment?.problem == .credentials)
        #expect(DeploymentCommand.enroll.confirmation(in: blocked) == nil)
        #expect(DeploymentCommand.deploy(candidate).confirmation(in: blocked) == nil)
        #expect(await server.requests.isEmpty)
    }

    @Test func opaqueTagIsRefusedBeforeCredentialLookup() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let key = RecordingKeychain()
        let server = FixtureActions()
        await host.engine.useDeploymentFixture(server, key: key)
        let api = try #require(await host.engine.deploymentAPI)
        let active = try await host.engine.manage(.enable, revision: ManagerState().revision)
        let opaque = DeploymentTarget(repository: target.repository, environment: .staging, tag: base,
                                      deploy: target.deploy, recover: target.recover, healthHost: target.healthHost)
        #expect(opaque.valid)
        #expect(throws: ManagerIssue.invalid) { try api.connect(opaque) }
        await #expect(throws: ManagerIssue.invalid) { try await host.engine.apply(.inspect(opaque), to: active) }
        #expect(key.calls.isEmpty)
        #expect(await server.calls == 0)
    }

    @Test(arguments: [FixtureActions.Fault.noHealth, .foreignHealth, .unhealthy, .inactive, .sharedWorkflow])
    fileprivate func inspectionRejectsUnhealthySitesAndUntrustedWorkflowPairs(_ fault: FixtureActions.Fault) async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let active = try await enable(host, server)
        await server.set(fault)
        let preview = try await host.engine.apply(.inspect(target), to: active)
        #expect(preview.deployment?.problem == .unavailable)
        #expect(preview.deployment?.pin == nil)
        #expect(preview.deployment?.live == nil)
        #expect(DeploymentCommand.enroll.confirmation(in: preview) == nil)
        #expect(await server.requests.isEmpty)
    }

    @Test func aLateCheckCannotReplaceNewerEvidenceForTheSameOperation() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let engine = host.engine
        let sent = try await engine.apply(.deploy(candidate), to: ready)
        let journal = await engine.managerJournal
        await server.onHealth {
            await #expect(throws: ManagerIssue.stale) { try await engine.apply(.refresh, to: sent) }
            // A second host reconciled the operation before this reply arrived.
            try journal.edit(expected: sent.revision, event: "fixture", at: .now) {
                $0.deployment?.operation?.status = .failed
                $0.deployment?.problem = .failed
            }
        }
        await #expect(throws: ManagerIssue.stale) { try await engine.apply(.refresh, to: sent) }
        let saved = try journal.read()
        #expect(saved.deployment?.operation?.id == sent.deployment?.operation?.id)
        #expect(saved.deployment?.operation?.status == .failed)
        #expect(saved.deployment?.live?.revision == base)
        #expect(await server.requests.count == 1)
    }

    @Test func aPendingRunMissingItsPinCannotBeVerifiedOrReplayed() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(host, server)
        let sent = try await host.engine.apply(.deploy(candidate), to: ready)
        let journal = await host.engine.managerJournal
        let damaged = try journal.edit(expected: sent.revision, event: "fixture", at: .now) { $0.deployment?.pin = nil }
        let calls = await server.calls
        await #expect(throws: ManagerIssue.invalid) { try await host.engine.apply(.refresh, to: damaged) }
        await #expect(throws: ManagerIssue.restricted) { try await host.engine.apply(.deploy(candidate), to: damaged) }
        #expect(try journal.read() == damaged)
        #expect(await server.calls == calls)
    }

    @Test(arguments: [FixtureActions.Fault.changed, .moved, .badSHA, .mutable, .noHealth])
    fileprivate func changedProofOrStaleTargetCannotDispatch(_ fault: FixtureActions.Fault) async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        for invalid in ["main", "HEAD", "123", base, candidate.uppercased(), candidate + "/../"] {
            #expect(DeploymentCommand.deploy(invalid).confirmation(in: ready) == nil)
        }
        await server.set(fault)
        let blocked = try await h.engine.apply(.deploy(candidate), to: ready)
        #expect(blocked.deployment?.problem == (fault == .changed || fault == .moved ? .changed : .unavailable))
        #expect(await server.requests.isEmpty)
    }

    @Test(arguments: [ManagerCommand.pause, .deployment(.forget)])
    func revocationWinsWhileTheTargetIsBeingChecked(_ revoke: ManagerCommand) async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        let engine = h.engine
        await server.onHealth {
            _ = try await engine.manage(revoke, revision: ready.revision)
        }
        await #expect(throws: ManagerIssue.stale) { _ = try await engine.apply(.deploy(candidate), to: ready) }
        #expect(await server.requests.isEmpty)
    }

    @Test func waitingForProtectionTimeoutAndFailedHealthCheck() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        let sent = try await h.engine.apply(.deploy(candidate), to: ready)
        await server.set(.waiting)
        let waiting = try await h.engine.apply(.refresh, to: sent)
        #expect(waiting.revision == sent.revision)
        h.clock.advance(by: 1800)
        await h.engine.reconcileDeployment()
        let timedOut = try await h.engine.managerJournal.read()
        #expect(timedOut.deployment?.operation?.status == .uncertain)
        await server.set(.noHealth)
        let uncertain = try await h.engine.apply(.refresh, to: timedOut)
        #expect(uncertain.deployment?.operation?.status == .uncertain)
        await server.set(.unhealthy)
        let failed = try await h.engine.apply(.refresh, to: uncertain)
        #expect(failed.deployment?.operation?.status == .failed)
        #expect(DeploymentCommand.recover.confirmation(in: failed) != nil)
        #expect(await server.requests.count == 1)
        await server.set(nil)
        let recover = try await h.engine.apply(.recover, to: failed)
        let done = try await h.engine.apply(.refresh, to: recover)
        #expect(done.deployment?.operation?.status == .succeeded)
        #expect(done.deployment?.recovery == nil)
        #expect(await server.requests.count == 2)
    }

    @Test func failureCannotBecomeSuccessFromTheHealthCheckAlone() async throws {
        let h = try EngineHarness()
        defer { h.cleanup() }
        let server = FixtureActions()
        let ready = try await enroll(h, server)
        let sent = try await h.engine.apply(.deploy(candidate), to: ready)
        await server.set(.failed)
        let failed = try await h.engine.apply(.refresh, to: sent)
        #expect(failed.deployment?.live?.healthy == true)
        #expect(failed.deployment?.operation?.status == .failed)
        #expect(DeploymentCommand.recover.confirmation(in: failed) == nil)
        #expect(await server.requests.count == 1)
    }
}
