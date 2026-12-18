import Foundation
import MCAccess
import MCClient
@testable import MCHost
import MCProtocol
import MCSocket
import Security
import ServiceManagement
import Synchronization
import Testing
@testable import MCUI

/// Hold one local reply until the test has made a newer change.
@MainActor
private final class PendingStudioReply {
    private var waiting: CheckedContinuation<Data?, Never>?
    var pending: Bool { waiting != nil }

    func listen(_ root: HostRoot) throws -> UnixSocketServer {
        let server = try UnixSocketServer(path: root.paths.root.appendingPathComponent("studio.sock").path) { connection in
            guard (try? await connection.readLine()) != nil,
                  let data = await self.response() else { return }
            try? await connection.write(data)
        }
        try server.start()
        return server
    }

    private func response() async -> Data? {
        if pending { return try? LineCodec.encode(StudioLink.Reply.ok) }
        return await withCheckedContinuation { waiting = $0 }
    }

    func release(_ data: Data? = nil) {
        waiting?.resume(returning: data)
        waiting = nil
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(15)))
struct AlfredStartupTests {
    private func link(_ root: HostRoot) throws -> StudioLink {
        StudioLink(paths: root.paths, executable: try #require(ProcessIdentity.executable(of: getpid())))
    }

    @Test func aFailedStartupMarkerClosesAdmissionAndReleasesTheLockForRetry() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root, helpers: nil)
        defer { runtime.stop() }
        try FileManager.default.createDirectory(at: root.paths.runMarker, withIntermediateDirectories: false)
        await #expect(throws: HostRuntimeError.self) { try await runtime.start() }
        #expect(runtime.runningEngine == nil)
        #expect(!FileManager.default.fileExists(atPath: root.paths.controlSocket.path))
        _ = try HostLock.acquire(at: root.paths.lock)

        try FileManager.default.removeItem(at: root.paths.runMarker)
        try await runtime.start()
        #expect(await runtime.answer(.health) == .ok)
        #expect(runtime.keepAwake != nil)
        #expect(root.mode(root.paths.runMarker) == 0o600)
        await runtime.drainService()
    }

    @Test func quittingBeforeStartupLeavesTheHostAndLoginItemAlone() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let shell = AppShell(environment: rig.environment())
        let coordinator = try #require(shell.coordinator)
        coordinator.stopHost()
        await shell.shutdown()
        #expect(rig.login.registrations == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.root.paths.database.path))
        let draft = HostSettingsDraft(try HostConfig.load(from: rig.root.paths.config))
        #expect(await coordinator.saveSettings(draft) == nil)
    }

    @Test func stoppingDuringStartupNeverOpensAConnection() async throws {
        final class HeldProbe: ProcessRunning {
            let gate = AsyncGate()
            let started = Mutex(false)
            func run(_ executable: URL, _ args: [String], stdin: Data?) async throws -> ProcessResult {
                started.withLock { $0 = true }
                await gate.wait()
                return try await NoTmuxRunner().run(executable, args, stdin: stdin)
            }
        }
        let rig = try ShellRig()
        let probe = HeldProbe()
        let runtime = HostRuntime.fake(paths: rig.root.paths, helpers: nil, runner: probe)
        let model = AppModel()
        let coordinator = AppCoordinator(
            role: .both, model: model,
            makeConnection: { _ in
                Issue.record("Stopped coordinator opened a new connection")
                return HostConnection(makeChannel: { ScriptedChannel() })
            }, host: runtime,
            notifications: NotificationRouter(center: rig.center, model: model, isAppActive: { false }, onOpen: {}))
        let opening = Task { await coordinator.start() }
        #expect(await eventually { probe.started.withLock { $0 } })
        coordinator.stopHost()
        await probe.gate.open()
        await opening.value
        #expect(runtime.runningEngine == nil)
        #expect(!FileManager.default.fileExists(atPath: runtime.controlSocketPath))
        await coordinator.stop()
        await runtime.sessionsStopped()
    }

    @Test func anOldServiceReadCannotUndoANewerSave() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let initial = try HostConfig.load(from: root.paths.config)
        let settings = HostSettings(url: root.paths.config, home: root.base.path, reload: { true })
        settings.load()
        settings.studio = try link(root)
        settings.saveAtHost = { $0.applied(to: initial) }
        let reply = PendingStudioReply()
        let server = try reply.listen(root)
        defer { server.stop(); reply.release() }
        let refresh = Task { await settings.refresh() }
        try #require(await eventually { reply.pending })
        settings.draft?.ntfyTopic = "new-topic"
        await settings.save()
        #expect(settings.status == .applied)
        reply.release(try LineCodec.encode(StudioLink.Reply.saved(initial)))
        await refresh.value
        #expect(settings.draft?.ntfyTopic == "new-topic")
        #expect(!settings.hasChanges)
    }

    @Test func aPendingSaveKeepsLaterEditsForAnExplicitRetry() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let settings = HostSettings(url: root.paths.config, home: root.base.path, reload: { true })
        let initial = try HostConfig.load(from: root.paths.config)
        settings.load()
        let studio = try link(root)
        let gate = AsyncGate()
        var writes: [String] = []
        settings.saveAtHost = { draft in
            writes.append(draft.ntfyTopic)
            if writes.count == 1 { await gate.wait() }
            return draft.applied(to: initial)
        }
        settings.draft?.ntfyTopic = "first"
        let first = Task { await settings.save() }
        #expect(await eventually { writes == ["first"] })

        // Reverting temporarily to the old value must not admit a competing read.
        settings.draft?.ntfyTopic = initial.ntfy.topic
        settings.studio = studio
        await settings.refresh()
        #expect(settings.loadProblem == nil)

        settings.draft?.ntfyTopic = "second"
        #expect(!settings.canSave)
        await settings.save()
        #expect(writes == ["first"])
        await gate.open()
        await first.value
        #expect(settings.draft?.ntfyTopic == "second" && settings.canSave)
        await settings.save()
        #expect(writes == ["first", "second"])
        #expect(settings.status == .applied && !settings.hasChanges)
    }

    @Test func grantEnablementNeedsVerifiedRevocationBeforeSavingAndCanBeRetried() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root, helpers: nil)
        defer { runtime.stop() }
        let url = root.paths.config
        // Avoid startup discovery changing the saved fixture on another Mac.
        var original = try HostConfig.load(from: url)
        original.codexPath = original.claudePath
        try original.save(to: url)
        let settings = HostSettings(url: url, home: root.base.path, reload: { false })
        settings.saveAtHost = { await runtime.applySettings($0) }
        settings.load()
        settings.draft?.supervisor.grantsEnabled = true
        await settings.save()
        #expect(settings.canSave)
        #expect(try HostConfig.load(from: url) == original)

        try await runtime.start()
        let store = try Store(path: root.paths.database.path)
        let grants = GrantStore(store: store)
        let draft = try #require(GrantDraft(scope: .controlOwnSessions, projectPath: root.base.path, durationSeconds: 3600))
        let grant = try grants.give(draft, id: UUID(), at: Date())
        let skipBlock = "CREATE TRIGGER skip_block BEFORE INSERT ON manager_grant_block BEGIN SELECT RAISE(IGNORE); END"
        try store.withDatabase { try $0.execute(skipBlock) }
        await settings.save()
        #expect(settings.status == .failed("Couldn’t confirm the save. Check the host and reload settings."))
        #expect(settings.canSave)
        #expect(try HostConfig.load(from: url) == original)
        #expect(await runtime.runningEngine?.supervisorConfig.grantsEnabled == false)
        #expect(await runtime.supervisor?.grantsState().enabled == false)

        await runtime.drainService()
        try await runtime.start()
        #expect(await runtime.supervisor?.grantsState().enabled == false)
        try store.withDatabase { db in
            try db.execute("DROP TRIGGER skip_block")
            try db.execute("CREATE TABLE grant_changes (id INTEGER PRIMARY KEY)")
            try db.execute("""
                CREATE TRIGGER count_changes AFTER INSERT ON manager_grant_block
                BEGIN INSERT INTO grant_changes VALUES(NULL); END
                """)
        }
        await settings.save()
        #expect(settings.status == .applied && !settings.hasChanges)
        #expect(try HostConfig.load(from: url).supervisor.grantsEnabled)
        #expect(await runtime.runningEngine?.supervisorConfig.grantsEnabled == true)
        #expect(await runtime.supervisor?.grantsState().enabled == true)
        #expect(try grants.live(now: Date()).isEmpty)
        let last = try #require(try AuditStore(store: store).latest(limit: 1).first)
        #expect(last.kind == .revoked && last.grantId == grant.id)
        settings.draft?.ntfyTopic = "unrelated-setting"
        await settings.save()
        #expect(settings.status == .applied)
        let changes = try store.withDatabase { db in
            try db.query("SELECT COUNT(*) FROM grant_changes") { $0.int(0) }
        }
        #expect(changes == [1])

        // A failed grant write must not prevent switching off.
        try store.withDatabase { try $0.execute(skipBlock) }
        settings.draft?.supervisor.grantsEnabled = false
        await settings.save()
        #expect(settings.status == .applied && !settings.hasChanges)
        #expect(try !HostConfig.load(from: url).supervisor.grantsEnabled)
        #expect(await runtime.supervisor?.grantsState().enabled == false)
    }

    @Test func grantEnablementFromReloadAlsoKeepsTheSwitchOffOnFailure() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root, helpers: nil)
        try await runtime.start()
        defer { runtime.stop() }
        let store = try Store(path: root.paths.database.path)
        _ = try GrantStore(store: store).approvalRevision(signedAt: nil)
        try store.withDatabase { db in
            try db.execute("CREATE TRIGGER skip_block BEFORE INSERT ON manager_grant_block BEGIN SELECT RAISE(IGNORE); END")
        }
        var changed = try HostConfig.load(from: root.paths.config)
        changed.ntfy.topic = "edited-elsewhere"
        changed.supervisor.grantsEnabled = true
        try changed.save(to: root.paths.config)
        #expect(await !runtime.reloadConfig())
        changed.supervisor.grantsEnabled = false
        #expect(try HostConfig.load(from: root.paths.config) == changed)
        #expect(await runtime.runningEngine?.supervisorConfig.grantsEnabled == false)
        #expect(await runtime.supervisor?.grantsState().enabled == false)
    }

    @Test func aLateHealthReplyCannotBringAStoppedServiceBackOnline() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let reply = PendingStudioReply()
        let server = try reply.listen(root)
        defer { server.stop(); reply.release() }
        let service = StudioService(agent: FakeLoginService(status: .enabled), login: nil, link: try link(root))
        let check = Task { await service.check() }
        try #require(await eventually { reply.pending })
        service.stop()
        reply.release(try LineCodec.encode(StudioLink.Reply.ok))
        await check.value
        #expect(!service.registered)
        #expect(!service.healthy)
    }

    @Test func aFailedOldProbeCannotOverwriteTheNewConnectionsHealth() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let reply = PendingStudioReply()
        let server = try reply.listen(root)
        defer { server.stop(); reply.release() }
        let service = StudioService(agent: FakeLoginService(status: .enabled), login: nil, link: try link(root))
        let first = Task { await service.check() }
        try #require(await eventually { reply.pending })
        await service.check()
        #expect(service.healthy)
        reply.release(Data("invalid reply\n".utf8))
        await first.value
        #expect(service.healthy)
    }

    @Test func anInterruptedAwayRequestKeepsTheLastConfirmedState() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let reply = PendingStudioReply()
        let server = try reply.listen(root)
        defer { server.stop(); reply.release() }
        let service = StudioService(agent: FakeLoginService(status: .enabled), login: nil, link: try link(root))
        let resilience = StudioResilience(
            url: root.paths.resilienceConfig, runtime: nil, agent: nil,
            service: service, executable: nil, loginItem: nil, loginService: nil)
        let first = Task { await resilience.setAway(.on) }
        try #require(await eventually { reply.pending })
        await resilience.setAway(.off)
        #expect(resilience.changingAway && resilience.problem == nil)
        reply.release()
        await first.value
        #expect(!resilience.changingAway && resilience.away == .off)
        #expect(resilience.problem?.contains("Couldn’t confirm Away mode") == true)
    }

    @Test func theWindowWaitsForItsServiceThenRecoversSettingsAndReadiness() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        var env = rig.environment()
        env.studioAgent = FakeLoginService(status: .enabled)
        env.executable = URL(fileURLWithPath: executable)
        let shell = AppShell(environment: env)
        let coordinator = try #require(shell.coordinator)
        let settings = try #require(shell.hostSettings)
        let resilience = try #require(shell.resilience)
        let link = try #require(coordinator.studio)
        await settings.refresh()
        #expect(settings.draft == nil && settings.loadProblem != nil)
        await resilience.checkReadiness()
        #expect(resilience.startItem().state == .warning)
        #expect(resilience.startItem().detail.contains("not responding"))
        #expect(resilience.problem != nil)
        #expect(rig.runtimes.isEmpty)

        let runtime = makeRuntime(rig.root, helpers: nil)
        try await runtime.start()
        defer { runtime.stop() }
        let server = try link.listen(runtime)
        defer { server.stop() }
        #expect(await eventually { shell.model.connection == .connected })
        await settings.refresh()
        #expect(settings.draft != nil && settings.loadProblem == nil)
        await resilience.checkReadiness()
        #expect(resilience.startItem().state == .ok)
        #expect(resilience.problem == nil)
        #expect(await coordinator.telegram(.status) == .failed("Telegram is unavailable on this host."))
        await resilience.setAway(.until(.distantPast))
        #expect(resilience.away == .off && resilience.problem != nil)
        await resilience.setAway(.on)
        #expect(resilience.away == .on && resilience.problem == nil)

        let paths = rig.root.paths
        try FileManager.default.createDirectory(at: paths.resilienceConfig, withIntermediateDirectories: false)
        resilience.keepAwake.toggle()
        await resilience.applying?.value
        #expect(resilience.problem == "Couldn’t confirm the Studio service setting.")
        try FileManager.default.removeItem(at: paths.resilienceConfig)

        let before = try Data(contentsOf: paths.config)
        settings.draft?.ntfyTopic = "offline-draft"
        server.stop()
        await settings.refresh()
        await settings.save()
        #expect(settings.hasChanges && settings.draft?.ntfyTopic == "offline-draft")
        #expect(settings.status == .failed("Couldn’t confirm the save. Check the host and reload settings."))
        let warning = HostSaveBar.line(problem: settings.draft?.problem, hasChanges: settings.hasChanges, status: settings.status)
        #expect(warning.text == "Couldn’t confirm the save. Check the host and reload settings.")
        #expect(warning.symbol == "xmark.octagon.fill" && settings.canSave)
        #expect(try Data(contentsOf: paths.config) == before)
        let back = try link.listen(runtime)
        defer { back.stop() }
        await settings.save()
        #expect(settings.status == .applied && !settings.hasChanges)
        #expect(try HostConfig.load(from: paths.config).ntfy.topic == "offline-draft")
        #expect(rig.runtimes.isEmpty)
        await shell.shutdown()
        #expect(runtime.runningEngine != nil)
    }

    @Test func theHostRejectsInvalidSettingsAndDoesNotRepairAnUnreadableConfig() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root, helpers: nil)
        #expect(await runtime.answer(.health) == .failed)
        try await runtime.start()
        defer { runtime.stop() }
        let config = try HostConfig.load(from: root.paths.config)
        var draft = HostSettingsDraft(config)
        draft.ntfyTopic = "bad topic"
        #expect(await runtime.answer(.save(draft)) == .failed)
        #expect(try HostConfig.load(from: root.paths.config) == config)
        let unreadable = Data("invalid config".utf8)
        try unreadable.write(to: root.paths.config)
        #expect(await runtime.answer(.load) == .failed)
        #expect(await runtime.answer(.reload) == .failed)
        #expect(await runtime.answer(.save(HostSettingsDraft(config))) == .failed)
        #expect(try Data(contentsOf: root.paths.config) == unreadable)
        let resilience = StudioResilience(
            url: root.paths.resilienceConfig, runtime: runtime, agent: nil,
            executable: nil, loginItem: nil, loginService: nil)
        await resilience.setAway(.until(.distantPast))
        #expect(resilience.away == .off && resilience.problem?.contains("end time") == true)
    }

    @Test func savingDuringAHostLockConflictLeavesTheOwnersConfigAlone() async throws {
        let rig = try ShellRig()
        let owner = makeRuntime(rig.root, helpers: nil)
        try await owner.start()
        defer { owner.stop() }
        let before = try Data(contentsOf: rig.root.paths.config)
        rig.store.save(role: .both, clientConfig: nil)
        let shell = AppShell(environment: rig.environment())
        let settings = try #require(shell.hostSettings)
        settings.load()
        settings.draft?.ntfyTopic = "blocked"
        await settings.save()
        #expect(settings.status == .failed("Couldn’t confirm the save. Check the host and reload settings."))
        #expect(await eventually { shell.model.connection == .failed(HostRuntimeError.alreadyRunning.message) })
        #expect(try Data(contentsOf: rig.root.paths.config) == before)
        await shell.shutdown()
        #expect(await owner.answer(.health) == .ok)
    }

    @Test func approvalAfterAnInterruptedRegistrationExplainsBothLoginItemsOnReopen() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let agent = FakeLoginService(status: .requiresApproval)
        rig.login.status = .enabled
        let pending = StudioService(agent: agent, login: rig.login)
        pending.enable()
        #expect(pending.registered && rig.login.unregistrations == 0)
        #expect(!StudioUpdateGate(agent: agent).mayCheck())

        // Approval arrives in System Settings while the app is closed.
        agent.status = .enabled
        var env = rig.environment()
        env.studioAgent = agent
        env.executable = nil
        let reopened = AppShell(environment: env)
        #expect(reopened.resilience?.service?.registered == true)
        #expect(rig.runtimes.isEmpty)
        #expect(reopened.resilience?.service?.problem?.contains("Login Items") == true)
        #expect(rig.login.unregistrations == 0)
        #expect(rig.login.status == .enabled)
        #expect(agent.unregistrations == 0)
        await reopened.shutdown()
    }

    @Test func waitingForAHostHandsOffOnlyAfterItReleasesTheLock() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let owner = makeRuntime(root, helpers: nil)
        try await owner.start()
        defer { owner.stop() }
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        let waiting = Mutex(false)
        let candidate = HostRuntime.fake(paths: root.paths, helpers: nil, log: { line in
            if line.hasPrefix("host: another instance holds") { waiting.withLock { $0 = true } }
        })
        let service = Task { @MainActor in
            await StudioService.run(runtime: candidate, executable: URL(fileURLWithPath: executable)) {
                #expect(owner.runningEngine == nil)
                #expect(candidate.runningEngine != nil)
                #expect(throws: HostLockError.alreadyRunning) { try HostLock.acquire(at: root.paths.lock) }
            }
        }
        defer { service.cancel() }
        try #require(await eventually { waiting.withLock { $0 } })
        #expect(candidate.runningEngine == nil)
        await owner.drainService()
        #expect(await service.value == 0)
        #expect(candidate.runningEngine == nil)
        _ = try HostLock.acquire(at: root.paths.lock)
    }

    @Test func aServiceListenerFailurePreservesTheOccupantAndDrainsTheHost() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let occupied = root.paths.root.appendingPathComponent("studio.sock")
        let sentinel = Data("occupied".utf8)
        try sentinel.write(to: occupied)
        let host = makeRuntime(root, helpers: nil)
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        let result = await StudioService.run(runtime: host, executable: URL(fileURLWithPath: executable)) {
            Issue.record("Service admitted requests despite the existing file")
        }
        #expect(result == 1)
        #expect(try Data(contentsOf: occupied) == sentinel)
        #expect(host.runningEngine == nil)
        #expect(!FileManager.default.fileExists(atPath: root.paths.controlSocket.path))
        _ = try HostLock.acquire(at: root.paths.lock)
    }

    @Test func helperReadinessComparesBothCopiesAndKeepsTheKeyPrivate() async throws {
        struct TestKey: APIKeyProvider {
            func apiKey() async -> String? { "fixture-only" }
        }
        let root = try HostRoot()
        defer { root.cleanUp() }
        let helpers = root.base.appendingPathComponent("helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: false)
        // These files are never run. The readiness check only compares their bytes and modes.
        for name in ["mc-relay", BrokerArguments.program, "octopod-mcp"] {
            let file = helpers.appendingPathComponent(name)
            try Data(name.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let occupied = root.paths.root.appendingPathComponent("mcp.sock")
        try Data("occupied".utf8).write(to: occupied)
        let log = Mutex<[String]>([])
        let runtime = HostRuntime.fake(
            paths: root.paths, helpers: helpers, keys: TestKey(),
            log: { line in log.withLock { $0.append(line) } })
        try await runtime.start()
        defer { runtime.stop() }
        #expect(log.withLock { $0.contains("host: optional MCP endpoint unavailable") })
        #expect(await runtime.answer(.health) == .ok)
        let broker = BrokerPaths(dataRoot: root.paths.root).installedBinary(build: HostRuntime.appBuild)
        try FileManager.default.copyItem(at: helpers.appendingPathComponent(BrokerArguments.program), to: broker)
        let ready = await runtime.serviceReadiness()
        #expect(ready.first { $0.id == "studioHelpers" }?.state == .ok)
        #expect(ready.first { $0.id == "studioKey" }?.state == .ok)
        #expect(!ready.contains { $0.detail.contains("fixture-only") })
        try Data("stale".utf8).write(to: broker)
        let stale = await runtime.serviceReadiness()
        #expect(stale.first { $0.id == "studioHelpers" }?.state == .warning)
    }

    @Test func aRelayConnectionLosesManagerAccessWhenItsFixtureEnrollmentIsRemoved() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let home = root.base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let runtime = HostRuntime.fake(paths: root.paths, helpers: nil, home: home.path)
        try await runtime.start()
        defer { runtime.stop() }
        // The socket sees this test process as the installed relay. No helper is launched.
        let own = try #require(ProcessIdentity.executable(of: getpid()))
        try HostPaths.secureDirectory(root.paths.binDir.path)
        try FileManager.default.createSymbolicLink(atPath: root.paths.installedRelay.path, withDestinationPath: own)
        let identity = ScriptedTools.appKey
        let presence = PresenceKeyText.encode(UIApprovalKey.fixed.publicKey.rawRepresentation)
        let enrollment = AuthorizedKeysInstaller.standard(home: home)
        try enrollment.install(AuthorizedKeyLine(
            key: identity, relayPath: root.paths.installedRelay.path,
            socketPath: runtime.controlSocketPath, presenceKey: presence))
        let connection = try await UnixSocketClient.connect(path: runtime.controlSocketPath)
        await connection.setReceiveTimeout(.seconds(10))
        try await connection.write(LineCodec.encode(ClientMessage.relayHello(
            address: "100.64.0.7", keyFingerprint: identity.fingerprint, presenceKey: presence)))
        let request = try LineCodec.encode(ClientMessage.manageSupervisor(.inspect, revision: ManagerState().revision))
        try await connection.write(request)
        let initial = try #require(try await connection.readLine())
        #expect(try LineCodec.decode(ServerMessage.self, from: initial) == .managerState(ManagerState()))
        try FileManager.default.removeItem(at: enrollment.file)
        try await connection.write(request)
        let revoked = try #require(try await connection.readLine())
        #expect(try LineCodec.decode(ServerMessage.self, from: revoked) == .error("Use Octopod to control the manager."))
        await connection.close()
    }

    @Test func aLocalManagerApprovalNeedsTheCurrentKeyAndExactAction() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let runtime = makeRuntime(rig.root, helpers: nil)
        let paths = PresenceKeyStore.manager(root: rig.root.paths.root).paths
        runtime.managerKeys = UIApprovalKey.store(paths)
        var env = rig.environment()
        env.makeRuntime = { _, _, _ in runtime }
        let shell = AppShell(environment: env)
        try #require(await eventually { shell.model.connection == .connected })
        let engine = try #require(runtime.runningEngine)
        let client = ClientOutbox(studioApp: true)
        let sign = try #require(shell.model.managerSigner)
        let revision = ManagerState().revision
        let statement = PresenceStatement.manager(.enable, revision: revision)
        let unsigned = ClientMessage.manageSupervisor(.enable, revision: revision)
        #expect(await engine.presenceRefusal(unsigned, client: client) != nil)
        let proof = try #require(await sign(statement, "Fixture approval"))
        let valid = ClientMessage.manageSupervisor(.enable, revision: revision, proof: proof)
        let different = ClientMessage.manageSupervisor(.enable, revision: UUID(), proof: proof)
        #expect(await engine.presenceRefusal(different, client: client) != nil)
        #expect(await engine.presenceRefusal(valid, client: client) == nil)

        try FileManager.default.removeItem(at: paths.presenceKey)
        try FileManager.default.createDirectory(at: paths.presenceKey, withIntermediateDirectories: false)
        #expect(await sign(statement, "Fixture approval") == nil)
        #expect(await engine.presenceRefusal(valid, client: client) != nil)
        await shell.shutdown()
    }

    @Test func theBridgeRoutesStatusToThisRuntimeWithoutAProviderOrTransport() async throws {
        struct NoCredentials: KeychainBackend {
            func add(_ attributes: [String: Any]) -> OSStatus { Issue.record("Unexpected add"); return errSecParam }
            func update(_ query: [String: Any], with changes: [String: Any]) -> OSStatus {
                Issue.record("Unexpected update")
                return errSecParam
            }
            func copyData(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
                Issue.record("Unexpected read")
                return (errSecItemNotFound, nil)
            }
            func delete(_ query: [String: Any]) -> OSStatus { Issue.record("Unexpected delete"); return errSecParam }
        }
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = HostRuntime.fake(paths: root.paths, helpers: nil, telegramKeys: NoCredentials())
        let handler = Mutex<TelegramBridge.Handle?>(nil)
        runtime.makeTelegramBridge = { directory, _, backend, emergency, handle in
            handler.withLock { $0 = handle }
            return TelegramBridge(
                directory: directory, studio: "Fixture", keychain: backend,
                send: { _ in Issue.record("Unexpected network request"); throw CancellationError() },
                clock: Date.init, automatic: false, emergency: emergency, handle: handle)
        }
        try await runtime.start()
        defer { runtime.stop() }
        let dispatch = try #require(handler.withLock { $0 })
        let reply = await dispatch(.status) { _ in Issue.record("Unexpected out-of-band reply") }
        guard case .text(let text) = reply else {
            Issue.record("A status check should not require confirmation")
            return
        }
        #expect(text.contains("Manager off · 0 sessions · 0 pending"))
        #expect(await runtime.telegram(.status) == .disabled)
        await runtime.drainService()
    }
}
