import Foundation
import MCProtocol
import Synchronization
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct AlfredHealthTests {
    private static let date = TestCalendar.date(2026, 12, 17)
    private func sample(_ pressure: MemoryPressure = .normal, free: UInt64 = 100_000_000_000,
                        thermal: ThermalLevel = .nominal, cpu: Double? = 10) -> StudioHealth {
        StudioHealth(sampledAt: Self.date, cpuPercent: cpu, memoryPressure: pressure,
                     diskFreeBytes: free, thermal: thermal)
    }

    @Test func anOldPolicyOrPreviewCannotSignUpForAutomaticInstallations() async throws {
        try await withHarness { h in
            let state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let legacy = ManagerCommand.policy(.updates, .autonomous, project: nil)
            let current = ManagerCommand.automaticUpdates(.autonomous)
            #expect(PresenceStatement.manager(legacy, revision: state.revision) != .manager(current, revision: state.revision))
            let old = try await h.engine.manage(legacy, revision: state.revision)
            #expect(!old.automaticMaintenance)
            await #expect(throws: ManagerIssue.invalid) { try await h.engine.manage(.automaticUpdates(.ask), revision: old.revision) }
            let grant = try await h.engine.manage(current, revision: old.revision)
            #expect(grant.automaticMaintenance)
            let revoked = try await h.engine.manage(legacy, revision: grant.revision)
            #expect(!revoked.automaticMaintenance)
        }
    }

    @Test func incompleteOrBusySamplesNeverAllowMaintenance() {
        func reading(_ value: StudioHealth) -> AlfredVitals { AlfredVitals(value, minimumFree: 10_000_000_000) }
        #expect(reading(sample()).ready)
        for value in [sample(.warning), sample(.unknown), sample(cpu: nil), sample(cpu: 84),
                      sample(thermal: .serious), sample(thermal: .unknown), sample(free: 9_000_000_000),
                      StudioHealth(sampledAt: Self.date)] {
            let situation = reading(value)
            #expect(!situation.ready && !situation.critical && !situation.issues.isEmpty)
        }
        let incident = reading(sample(.critical, free: 500_000_000, thermal: .critical))
        #expect(!incident.ready && incident.critical && incident.issues.count == 3)
    }

    @Test func incidentsAreGroupedAndDeduplicatedAcrossRestarts() throws {
        let store = try Store(path: ":memory:")
        let notices = MaintenanceReceipts(store: store)
        let now = Self.date
        #expect(try notices.unseen(["a", "b"], at: now) == ["a", "b"])
        #expect(try MaintenanceReceipts(store: store).unseen(["a", "b", "c"], at: now) == ["c"])
        #expect(try notices.unseen(["a"], at: now.addingTimeInterval(3600)).isEmpty)
        #expect(try notices.unseen(["a"], at: now.addingTimeInterval(8 * 86400)) == ["a"])
        #expect(try notices.unseen([], at: now).isEmpty)
    }

    @Test func onlyActiveManagerSamplesAndARepeatedCriticalReadingAlertsOnce() async throws {
        try await withHarness { h in
            let alerts = Mutex<[String]>([])
            let samples = Mutex(0)
            let when = h.clock.now
            let monitor = HealthMonitor {
                samples.withLock { $0 += 1 }
                return StudioHealth(sampledAt: when, cpuPercent: 9, memoryPressure: .critical,
                                    diskFreeBytes: 150_000_000_000, thermal: .nominal)
            }
            await h.engine.observeManagerHealth(monitor)
            await h.engine.setManagerUrgent { notice in alerts.withLock { $0.append(notice) } }
            await h.engine.maintainDevelopment()
            #expect(samples.withLock { $0 == 0 })
            _ = try await h.engine.manage(.enable, revision: ManagerState().revision)
            await h.engine.maintainDevelopment()
            await h.engine.maintainDevelopment()
            #expect(samples.withLock { $0 == 1 })
            #expect(alerts.withLock { $0.count == 1 && $0[0].contains("memory") })
            #expect(try await h.telegramText(.chat("/health")).contains("memory"))
            #expect(try await h.telegramText(.chat("/health")).contains("checks incomplete"))
            #expect(await monitor.watcherCount == 0)
            let revision = try ManagerJournal(store: h.store).read().revision
            _ = try await h.engine.manage(.pause, revision: revision)
            #expect(try await h.telegramText(.chat("/health")).contains("paused"))
        }
    }
}
