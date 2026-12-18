import AppKit
import MCHost
import MCSocket
import ServiceManagement
import SwiftUI
import Testing
@testable import MCUI

@MainActor
extension ManagerViewTests {
    @Test func studioServiceChangesRequireConfirmationAndKeepRegistrationSeparateFromHealth() async throws {
        let agent = FakeLoginService(status: .notRegistered)
        let login = FakeLoginService(status: .enabled)
        let service = StudioService(agent: agent, login: login)
        let row = StudioServiceRow(service: service, relaunch: false)
        let blocked = StudioServiceRow(service: service, relaunch: true)
        #expect(blocked.detail.contains("Turn off Restart"))
        try await expectButtons([false], in: panel(blocked))
        #expect(row.detail.contains("must stay logged in"))
        let card = try panel(row)
        let asking = ControlValue(false)
        let prompt = try panel(row.request("Enable Studio service…", asking.binding))
        try await click(0, in: prompt)
        #expect(asking.value && agent.registrations == 0 && login.unregistrations == 0)
        let enable = try panel(VStack { row.enableWarning(); row.enable() })
        try await click(0, in: enable)
        #expect(agent.registrations == 1 && login.unregistrations == 1)
        #expect(row.detail.contains("finish switching hosts"))
        try await expectButtons([true], in: card)
        let stop = try panel(VStack { row.stopWarning(); row.stop() })
        agent.fail = true
        try await click(0, in: stop)
        #expect(service.registered && service.problem != nil)
        agent.fail = false
        try await click(0, in: stop)
        #expect(!service.registered && service.problem == nil)
        agent.status = .requiresApproval
        await service.check()
        #expect(row.detail.contains("Approve in System Settings"))
        agent.status = .notFound
        await service.check()
        #expect(row.detail.contains("Reinstall"))
        try await expectButtons([false], in: card)
        #expect(agent.registrations == 1 && agent.unregistrations == 2)
    }

    @Test func studioCardTracksTheFakeHostWithoutChangingItsRegistration() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root)
        try await runtime.start()
        defer { runtime.stop() }
        let executable = try #require(ProcessIdentity.executable(of: getpid()))
        let link = StudioLink(paths: root.paths, executable: executable)
        let agent = FakeLoginService(status: .enabled)
        let service = StudioService(agent: agent, login: nil, link: link)
        let row = StudioServiceRow(service: service, relaunch: false)
        #expect(row.detail.hasPrefix("Waiting"))
        let server = try link.listen(runtime)
        defer { server.stop() }
        let resilience = StudioResilience(url: root.paths.resilienceConfig, runtime: nil, agent: nil,
                                          service: service, executable: nil, loginItem: nil, loginService: nil)
        let card = try panel(StudioCard(resilience: resilience))
        try #require(await eventually { service.healthy && !resilience.changingAway })
        #expect(row.detail.hasPrefix("Connected"))
        try await expectButtons([true], in: card)
        service.stop()
        #expect(row.detail.contains("Service stopped"))
        try await expectButtons([false], in: card)
        #expect(agent.registrations == 0 && agent.unregistrations == 1)
    }

    @Test func awayChoicesApplyToTheFakePowerAssertionAndCancelTheCountdown() async throws {
        let root = try HostRoot()
        defer { root.cleanUp() }
        let runtime = makeRuntime(root)
        try await runtime.start()
        defer { runtime.stop() }
        let agent = FakeLoginService(status: .notRegistered)
        let service = StudioService(agent: agent, login: nil)
        let resilience = StudioResilience(url: root.paths.resilienceConfig, runtime: runtime, agent: nil,
                                          service: service, executable: nil, loginItem: nil, loginService: nil)
        let row = AwayRow(resilience: resilience)
        let awake = try #require(runtime.keepAwake)
        _ = try panel(ReadinessCard(resilience: resilience))
        _ = try panel(StudioCard(resilience: resilience))
        let choices = try panel(VStack { row.choices() })
        #expect(row.title == "Off")
        try await click(5, in: choices)
        try #require(await eventually { resilience.away == .on && !resilience.changingAway })
        #expect(row.title == "Until turned off")
        #expect(await awake.isHolding)
        let earliest = Date().addingTimeInterval(3600)
        try await click(1, in: choices)
        try #require(await eventually { resilience.away != .on && !resilience.changingAway })
        guard case .until(let date) = resilience.away else {
            Issue.record("Expected Away mode with an end time")
            return
        }
        #expect(date >= earliest && date <= Date().addingTimeInterval(3600))
        #expect(row.title == "Until " + date.formatted(date: .abbreviated, time: .shortened))
        try await click(0, in: choices)
        try #require(await eventually { resilience.away == .off && !resilience.changingAway })
        #expect(await !awake.isHolding)
        await resilience.setAway(.until(Date().addingTimeInterval(0.5)))
        #expect(resilience.away != .off)
        try #require(await eventually { resilience.away == .off && !resilience.changingAway })
        #expect(await !awake.isHolding)
        #expect(agent.registrations == 0)
    }
}
