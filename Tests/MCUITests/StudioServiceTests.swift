import Foundation
import MCHost
import MCSocket
import Security
import ServiceManagement
import Testing
@testable import MCUI

@MainActor
struct StudioServiceTests {
    @Test func cancellingAWaitingServiceLeavesTheCurrentHostInCharge() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let owner = makeRuntime(root)
        let waiting = makeRuntime(root)
        try await owner.start()
        defer { owner.stop() }
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        let waiter = Task { @MainActor in
            await StudioService.run(runtime: waiting, executable: URL(fileURLWithPath: executable)) {
                Issue.record("A second service took over an occupied root")
            }
        }
        waiter.cancel()
        #expect(await waiter.value == 1)
        #expect(waiting.runningEngine == nil)
        #expect(owner.runningEngine != nil)
        #expect(throws: HostLockError.alreadyRunning) { try HostLock.acquire(at: root.paths.lock) }
        await owner.drainService()
        _ = try HostLock.acquire(at: root.paths.lock)
    }

    @Test func updatesAndServiceActivationAreMutuallyExclusive() {
        let agent = FakeLoginService(status: .notRegistered)
        let updater = FakeUpdater()
        let service = StudioService(agent: agent, login: nil, updater: updater)
        let gate = StudioUpdateGate(agent: agent)
        #expect(gate.mayCheck())
        updater.hasPostponedUpdate = true
        service.enable()
        #expect(agent.registrations == 0)
        updater.hasPostponedUpdate = false
        service.enable()
        #expect(!gate.mayCheck())
        agent.status = .requiresApproval
        #expect(!gate.mayCheck())
        service.stop()
        #expect(gate.mayCheck())
    }

    @Test func registrationReplacesLoginOnceAndRollsBackOnFailure() {
        let login = FakeLoginService(status: .enabled)
        let agent = FakeLoginService(status: .notRegistered)
        let service = StudioService(agent: agent, login: login)
        agent.fail = true
        service.enable()
        #expect(login.status == .enabled)
        #expect(!service.registered)
        agent.fail = false
        login.fail = true
        service.enable()
        #expect(!service.registered)
        login.fail = false
        service.enable()
        service.enable()
        #expect(agent.registrations == 3)
        #expect(login.status == .notRegistered)
        #expect(service.registered)
        service.stop()
        #expect(!service.registered)
    }

    @Test func savingASettingsDraftKeepsConcurrentMcpPreferences() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root)
        try await runtime.start()
        defer { runtime.stop() }
        let engine = try #require(runtime.runningEngine)
        var draft = HostSettingsDraft(try HostConfig.load(from: root.paths.config))
        for index in 0..<4 {
            let name = "fixture-\(index)"
            draft.ntfyTopic = name
            async let toggle = engine.handle(.setMcpServersOff(agent: .claude, names: [name], off: true))
            let saved = await runtime.applySettings(draft)
            _ = await toggle
            #expect(saved != nil)
            let config = try HostConfig.load(from: root.paths.config)
            #expect(config.ntfy.topic == name)
            #expect(config.mcpServersOff(.claude).count == index + 1)
        }
    }

    @Test func serviceRunsWithoutASceneAndReleasesItsLock() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root)
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        let link = StudioLink(paths: root.paths, executable: executable)
        let result = await StudioService.run(runtime: runtime, executable: URL(fileURLWithPath: executable)) {
            #expect(await link.call(.health) == .ok)
            #expect(await link.call(.away(.on)) == .away(.on))
            #expect(await link.call(.away(nil)) == .away(.on))
            #expect(await link.call(.away(.off)) == .away(.off))
        }
        #expect(result == 0)
        #expect(runtime.runningEngine == nil)
        #expect(await link.call(.health) == nil)
        _ = try HostLock.acquire(at: root.paths.lock)
    }

    @Test func separateHostSurvivesTwoUIConnections() async throws {
        let rig = try ShellRig()
        rig.store.save(role: .both, clientConfig: nil)
        let runtime = makeRuntime(rig.root)
        try await runtime.start()
        defer { runtime.stop() }
        var env = rig.environment()
        env.studioAgent = FakeLoginService(status: .enabled)
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        env.executable = URL(fileURLWithPath: executable)
        let link = StudioLink(paths: rig.root.paths, executable: executable)
        let server = try link.listen(runtime)
        defer { server.stop() }
        #expect(await link.call(.health) == .ok)
        #expect(await StudioLink(paths: rig.root.paths, executable: "/wrong").call(.health) == nil)
        for _ in 0..<2 {
            let shell = AppShell(environment: env)
            #expect(await eventually { shell.model.connection == .connected })
            let settings = try #require(shell.hostSettings)
            await settings.refresh()
            #expect(settings.draft != nil)
            settings.draft?.ntfyTopic = "mc-test-" + UUID().uuidString
            await settings.save()
            #expect(settings.status == .applied)
            #expect(await shell.coordinator?.reloadHostConfig() == true)
            let resilience = try #require(shell.resilience)
            resilience.keepAwake.toggle()
            await resilience.applying?.value
            #expect(resilience.problem == nil)
            await resilience.setAway(.on)
            #expect(resilience.away == .on)
            await resilience.setAway(.off)
            #expect(resilience.away == .off)
            await resilience.checkReadiness()
            #expect(resilience.readiness?.last?.state == .ok)
            shell.changeRole()
            #expect(shell.role == .both)
            #expect(await shell.coordinator?.hostClients() == [])
            #expect(await shell.coordinator?.testPhoneApprovals() == .unavailable)
            await shell.prepareToQuit()
            await shell.shutdown()
            #expect(runtime.runningEngine != nil)
            #expect(throws: HostLockError.alreadyRunning) { try HostLock.acquire(at: rig.root.paths.lock) }
        }
        #expect(rig.runtimes.isEmpty)
        #expect(rig.login.registrations == 0)
        server.stop()
        #expect(await link.call(.health) == nil)
    }
}
