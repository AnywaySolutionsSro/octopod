import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(2))) struct ManagerGrantRecoveryTests {
    private let scope = SupervisorGrantServiceTests.sessions

    private func host(_ rig: GrantRig) throws -> EngineHarness {
        try EngineHarness(agents: StubPool(), supervisor: rig.service, sharedStore: rig.store)
    }

    private func check(_ rig: GrantRig, grant: SupervisorGrant, allowed: Bool,
                       sourceLocation: SourceLocation = #_sourceLocation) async {
        let verdict = await rig.service.grantVerdict(for: .startBrief(rig.brief()), project: rig.path)
        #expect(verdict == (allowed ? .perform(grantId: grant.id) : .card), sourceLocation: sourceLocation)
        #expect(await rig.service.grantMayAct(grant.id) == allowed, sourceLocation: sourceLocation)
    }

    @Test func pausePreservesTheGrantAndStopEndsItAcrossRestart() async throws {
        let project = try TempProject()
        defer { project.cleanup() }
        let file = project.base.appendingPathComponent("manager.sqlite").path
        let rig = try GrantRig(store: Store(path: file), project: project)
        let h = try host(rig)
        defer { h.cleanup() }
        let grant = try await rig.give(scope)
        await check(rig, grant: grant, allowed: true)
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        await check(rig, grant: grant, allowed: true)
        let paused = try await h.engine.manage(.pause, revision: active.revision)
        await check(rig, grant: grant, allowed: false)
        #expect(try rig.audit().map(\.kind) == [.given])
        let resumed = try await h.engine.manage(.resume, revision: paused.revision)
        await check(rig, grant: grant, allowed: true)
        _ = try await h.engine.manage(.stop, revision: resumed.revision)
        let restored = try GrantRig(store: Store(path: file), project: project)
        let restarted = try host(restored)
        defer { restarted.cleanup() }
        let stopped = try ManagerJournal(store: restored.store).read()
        #expect(stopped.mode == .stopped)
        #expect(try restored.audit().map(\.kind) == [.revoked, .given])
        let draft = try #require(GrantDraft(scope: scope, projectPath: restored.path, durationSeconds: 3600))
        #expect(await restarted.engine.handle(.giveGrant(draft: draft)).contains(where: HostEngine.isRefusal))
        await check(restored, grant: grant, allowed: false)
        _ = try await restarted.engine.manage(.resume, revision: stopped.revision)
        await check(restored, grant: grant, allowed: false)
        let fresh = try await restored.give(scope)
        #expect(fresh.id != grant.id)
        await check(restored, grant: fresh, allowed: true)
    }

    @Test func failedStopStillInterruptsAndPreventsRevivalAfterRestartOrDisable() async throws {
        let project = try TempProject()
        defer { project.cleanup() }
        let file = project.base.appendingPathComponent("manager.sqlite").path
        let rig = try GrantRig(store: Store(path: file), project: project)
        let h = try host(rig)
        defer { h.cleanup() }
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        let (_, row) = try await pendingRequest(h)
        let grant = try await rig.give(scope)
        try rig.store.withDatabase { db in
            try db.execute("CREATE TRIGGER no_revoke BEFORE UPDATE OF revoked_at ON supervisor_grants BEGIN SELECT RAISE(ABORT, 'locked'); END")
        }
        let reply = await h.engine.handle(.manageSupervisor(.stop, revision: active.revision), client: ClientOutbox(studioApp: true))
        #expect(reply.first?.errorText?.contains("grants") == true)
        #expect(try rig.store.decision(id: row.id)?.status == .expired)
        #expect(try rig.audit().map(\.kind) == [.given])
        let restored = try GrantRig(store: Store(path: file), project: project)
        let restarted = try host(restored)
        defer { restarted.cleanup() }
        let journal = ManagerJournal(store: restored.store)
        #expect(try journal.read().mode == .stopped)
        await check(restored, grant: grant, allowed: false)
        await #expect(throws: ManagerIssue.self) {
            try await restarted.engine.manage(.resume, revision: journal.read().revision)
        }
        await check(restored, grant: grant, allowed: false)
        await #expect(throws: ManagerIssue.self) {
            try await restarted.engine.manage(.disable, revision: journal.read().revision)
        }
        #expect(try journal.read().mode == .off)
        await check(restored, grant: grant, allowed: false)
        try restored.store.withDatabase { try $0.execute("DROP TRIGGER no_revoke") }
        await check(restored, grant: grant, allowed: false)
        #expect(await restarted.engine.handle(.revokeGrants(id: nil)) == [])
        #expect(try restored.audit().map(\.kind) == [.revoked, .given])
        await check(restored, grant: grant, allowed: false)
        let fresh = try await restored.give(scope)
        await check(restored, grant: fresh, allowed: true)
    }

    @Test(arguments: [true, false])
    func aFailedGrantMarkerDoesNotRollBackAStopOrAllowEarlyResume(active: Bool) async throws {
        let project = try TempProject()
        defer { project.cleanup() }
        let file = project.base.appendingPathComponent("stop.sqlite").path
        let rig = try GrantRig(store: Store(path: file), project: project)
        let h = try host(rig)
        defer { h.cleanup() }
        let journal = ManagerJournal(store: rig.store)
        let draft = try #require(GrantDraft(scope: scope, projectPath: rig.path, durationSeconds: 3600))
        let grant = try rig.grantStore.give(draft, id: UUID(), at: h.clock.now)
        try rig.store.withDatabase { db in
            try db.execute("""
                CREATE TRIGGER skip_marker BEFORE INSERT ON supervisor_grant_revocation
                BEGIN SELECT RAISE(IGNORE); END
                """)
        }
        if active {
            try journal.edit(expected: nil, event: "Active", at: h.clock.now) { $0.mode = .active }
            let (_, row) = try await pendingRequest(h)
            let current = try journal.edit(expected: nil, event: "Queued", at: h.clock.now) {
                $0.jobs.append(ManagerAssignment(project: rig.path, objective: "Check tests", agent: .claude))
            }
            await #expect(throws: ManagerIssue.grantsPending) {
                try await h.engine.manage(.stop, revision: current.revision)
            }
            #expect(try rig.store.decision(id: row.id)?.status == .expired)
        } else {
            await #expect(throws: ManagerIssue.grantsPending) { try await h.engine.revokeStandingGrants() }
        }

        let reopened = try Store(path: file)
        let restarted = ManagerJournal(store: reopened)
        let grants = GrantStore(store: reopened)
        let state = try restarted.read()
        #expect(state.mode == (active ? .stopped : .off))
        try reopened.withDatabase { try $0.execute("DROP TRIGGER skip_marker") }
        if active {
            #expect(throws: GrantStore.Failure.notLive) { try grants.live(now: h.clock.now, forUse: true) }
            #expect(state.jobs.map(\.phase) == [.cancelled])
            #expect(throws: ManagerIssue.grantsPending) {
                try restarted.edit(expected: state.revision, event: "Resume", at: h.clock.now) { $0.mode = .active }
            }
        } else {
            #expect(throws: ManagerIssue.grantsPending) { try grants.live(now: h.clock.now, forUse: true) }
        }
        #expect(try grants.revoke(nil, at: grant.expiresAt) == 1)
        if active {
            try restarted.edit(expected: state.revision, event: "Resume", at: h.clock.now) { $0.mode = .active }
        }
        #expect(try grants.live(now: h.clock.now, forUse: true).isEmpty)
        #expect(try grants.give(draft, id: UUID(), at: h.clock.now).id != grant.id)
    }

    @Test(arguments: [true, false])
    func anUnrecordedStopReportsFailureAndCanBeRetried(ignored: Bool) async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            let journal = ManagerJournal(store: rig.store)
            let active = try journal.edit(expected: nil, event: "Active", at: h.clock.now) { $0.mode = .active }
            try rig.store.withDatabase { db in
                let action = ignored ? "IGNORE" : "ABORT, 'locked'"
                try db.execute("CREATE TRIGGER skip_stop BEFORE INSERT ON manager_state BEGIN SELECT RAISE(\(action)); END")
            }
            do {
                _ = try await h.engine.manage(.stop, revision: active.revision)
                Issue.record("An unrecorded stop must report failure")
            } catch let issue as ManagerIssue {
                #expect(issue.rawValue.contains("Emergency stop"))
            }
            #expect(try journal.read() == active)
            try rig.store.withDatabase { try $0.execute("DROP TRIGGER skip_stop") }
            #expect(try await h.engine.manage(.stop, revision: active.revision).mode == .stopped)
        }
    }

    @Test func eachGrantsSwitchChangeInvalidatesDelayedGivesButIdleSweepsDoNot() async throws {
        try await withGrantRig { rig in
            let draft = try #require(GrantDraft(scope: scope, projectPath: rig.path, durationSeconds: 3600))
            let grants = rig.grantStore
            let original = try grants.approvalRevision(signedAt: nil)
            await rig.service.reconfigure(budget: SupervisorBudgetConfig(billingDay: 1, grantsEnabled: false))
            let disabled = try grants.approvalRevision(signedAt: nil)
            #expect(disabled != original)
            rig.clock.advance(by: 100)
            await rig.service.sweepGrants()
            #expect(try grants.approvalRevision(signedAt: nil) == disabled)
            #expect(try grants.approvalRevision(signedAt: rig.clock.now) == disabled)
            await rig.service.reconfigure(budget: SupervisorBudgetConfig(billingDay: 1, grantsEnabled: true))
            #expect(try grants.approvalRevision(signedAt: nil) != disabled)
            #expect(throws: ManagerIssue.stale) {
                try grants.give(draft, id: UUID(), at: rig.clock.now, expectedRevision: original)
            }
            #expect(try rig.audit().isEmpty)
        }
    }

    @Test func grantsStayOffWhenTheSwitchChangeCannotBeRecorded() async throws {
        try await withGrantRig(enabled: false) { rig in
            let enabled = SupervisorBudgetConfig(billingDay: 1, grantsEnabled: true)
            _ = try rig.grantStore.approvalRevision(signedAt: nil)
            try rig.store.withDatabase { db in
                try db.execute("CREATE TRIGGER skip_block BEFORE INSERT ON manager_grant_block BEGIN SELECT RAISE(IGNORE); END")
            }
            await rig.service.reconfigure(budget: enabled)
            #expect(await !rig.service.grantsState().enabled)
            try rig.store.withDatabase { try $0.execute("DROP TRIGGER skip_block") }
            await rig.service.reconfigure(budget: enabled)
            #expect(await rig.service.grantsState().enabled)
        }
    }

    @Test(arguments: [TelegramCommand.stop, .revoke], [false, true])
    func telegramVerifiesEveryRevocationIncludingWhenManagerIsOff(command: TelegramCommand, enabled: Bool) async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            if enabled { _ = try await h.engine.manage(.enable, revision: ManagerState().revision) }
            let grant = try await rig.give(scope)
            try rig.store.withDatabase { db in
                try db.execute("CREATE TRIGGER skip_revoke BEFORE UPDATE OF revoked_at ON supervisor_grants BEGIN SELECT RAISE(IGNORE); END")
            }
            let reply = try await h.telegramText(command)
            #expect(reply.contains("grants") && !reply.contains("grants revoked"))
            await #expect(throws: ManagerIssue.self) { try await h.engine.applyTelegramEmergency(command) }
            await check(rig, grant: grant, allowed: false)
            let draft = try #require(GrantDraft(scope: .controlOwnSessions, projectPath: rig.path, durationSeconds: 3600))
            #expect(await h.engine.handle(.giveGrant(draft: draft)).contains(where: HostEngine.isRefusal))
            try rig.store.withDatabase { try $0.execute("DROP TRIGGER skip_revoke") }
            try await h.engine.applyTelegramEmergency(command)
            let state = try ManagerJournal(store: rig.store).read()
            #expect(state.mode == (enabled ? (command == .stop ? .stopped : .active) : .off))
            if state.mode == .stopped { _ = try await h.engine.manage(.resume, revision: state.revision) }
            await check(rig, grant: grant, allowed: false)
            #expect(try rig.audit().map(\.kind) == [.revoked, .given])
            let fresh = try await rig.give(scope)
            await check(rig, grant: fresh, allowed: true)
        }
    }

    @Test(arguments: [false, true])
    func anIgnoredRevocationMarkerReportsFailureWithoutClaimingADurableBlock(existing: Bool) async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            if existing {
                let grant = try await rig.give(scope)
                try await h.engine.applyTelegramEmergency(.revoke)
                await check(rig, grant: grant, allowed: false)
            }
            let fresh = try await rig.give(scope)
            try rig.store.withDatabase { db in
                try db.execute("""
                    CREATE TRIGGER skip_marker BEFORE INSERT ON supervisor_grant_revocation
                    BEGIN SELECT RAISE(IGNORE); END
                    """)
            }
            let reply = try await h.telegramText(.stop)
            #expect(reply.contains("cannot verify") && !reply.contains("grants revoked") && !reply.contains("are blocked"))
            try rig.store.withDatabase { try $0.execute("DROP TRIGGER skip_marker") }
            try await h.engine.applyTelegramEmergency(.revoke)
            await check(rig, grant: fresh, allowed: false)
        }
    }

    @Test func aSingleRevokeCannotReleaseAFailedBulkRevokeOrRestoreItsUses() async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            let grant = try await rig.give(scope)
            let second = try await rig.give(.controlOwnSessions)
            try rig.store.withDatabase { db in
                try db.execute("""
                    CREATE TRIGGER skip_clear BEFORE UPDATE OF pending_since ON supervisor_grant_revocation
                    WHEN NEW.pending_since IS NULL BEGIN SELECT RAISE(IGNORE); END
                    """)
            }
            await #expect(throws: ManagerIssue.grantsPending) { try await h.engine.applyTelegramEmergency(.revoke) }
            #expect(try rig.audit().map(\.kind) == [.given, .given])
            #expect(await h.engine.handle(.revokeGrants(id: second.id)) == [])
            await check(rig, grant: grant, allowed: false)
            #expect(throws: ManagerIssue.grantsPending) {
                try rig.grantStore.recordUse(grant.id, proposalId: UUID(), action: .startBrief(rig.brief()), at: rig.clock.now)
            }
            try rig.store.withDatabase { try $0.execute("DROP TRIGGER skip_clear") }
            h.clock.advance(by: 8000)
            try await h.engine.applyTelegramEmergency(.revoke)
            h.clock.advance(by: -8000)
            await check(rig, grant: grant, allowed: false)
            #expect(Set(try rig.audit().filter { $0.kind == .revoked }.map(\.grantId)) == [grant.id, second.id])
        }
    }

    @Test(arguments: [true, false])
    func emergencyRevokesGrantsEvenWhenTheClockRolledBack(manager: Bool) async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            if manager { _ = try await h.engine.manage(.enable, revision: ManagerState().revision) }
            rig.clock.advance(by: 600)
            let grant = try await rig.give(scope)
            rig.clock.advance(by: -600)
            #expect(try rig.grantStore.live(now: rig.clock.now).isEmpty)
            try await h.engine.applyTelegramEmergency(.stop)
            if manager {
                let stopped = try ManagerJournal(store: rig.store).read()
                _ = try await h.engine.manage(.resume, revision: stopped.revision)
            }
            rig.clock.advance(by: 600)
            await check(rig, grant: grant, allowed: false)
            #expect(try rig.audit().filter { $0.kind == .revoked }.map(\.grantId) == [grant.id])
        }
    }

    @Test func pauseWhileCheckingAProjectPreventsTheGrantVerdict() async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let grant = try await rig.give(scope)
            let requests = rig.gate.withLock { $0.open = false; return $0.asked }
            defer { rig.gate.withLock { $0.open = true } }
            let pending = Task { await rig.service.grantVerdict(for: .startBrief(rig.brief()), project: rig.path) }
            try #require(await eventually { rig.gate.withLock { $0.asked > requests } })
            let paused = try await h.engine.manage(.pause, revision: active.revision)
            rig.gate.withLock { $0.open = true }
            #expect(await pending.value == .card)
            _ = try await h.engine.manage(.resume, revision: paused.revision)
            await check(rig, grant: grant, allowed: true)
        }
    }

    @Test func aLaptopApprovalSignedBeforeTheStopCannotBePresentedAfterResume() async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let old = try await rig.give(scope)
            let draft = try #require(GrantDraft(scope: scope, projectPath: rig.path, durationSeconds: 3600))
            let key = LaptopKey()
            let client = SupervisorGrantServiceTests.laptop(key)
            let earlier = try key.proof(.giveGrant(draft), at: h.clock.now)
            h.clock.advance(by: 5)
            let ambiguous = try key.proof(.giveGrant(draft), at: h.clock.now.addingTimeInterval(0.9))
            let stopped = try await h.engine.manage(.stop, revision: active.revision)
            _ = try await h.engine.manage(.resume, revision: stopped.revision)
            #expect(await h.engine.handle(.giveGrant(draft: draft, proof: earlier), client: client).contains(where: HostEngine.isRefusal))
            #expect(await h.engine.handle(.giveGrant(draft: draft, proof: ambiguous), client: client).contains(where: HostEngine.isRefusal))
            await check(rig, grant: old, allowed: false)
            h.clock.advance(by: PresenceGate.maxSkew + 1)
            let fresh = try key.proof(.giveGrant(draft), at: h.clock.now)
            #expect(await h.engine.handle(.giveGrant(draft: draft, proof: fresh), client: client) == [])
            let renewed = try #require(try rig.grantStore.live(now: rig.clock.now).first)
            #expect(renewed.id != old.id)
            await check(rig, grant: renewed, allowed: true)
        }
    }

    enum Revocation: CaseIterable { case stop, telegram, individual, switchOff }

    @Test(arguments: Revocation.allCases)
    func grantWaitingForProjectLookupCannotCrossARevocation(action: Revocation) async throws {
        try await withGrantRig { rig in
            let h = try host(rig)
            defer { h.cleanup() }
            if action == .stop { _ = try await h.engine.manage(.enable, revision: ManagerState().revision) }
            let grant = try await rig.give(scope)
            let draft = try #require(GrantDraft(scope: scope, projectPath: rig.path, durationSeconds: 3600))
            let requests = rig.gate.withLock { $0.open = false; return $0.asked }
            defer { rig.gate.withLock { $0.open = true } }
            let pending = Task { await h.engine.handle(.giveGrant(draft: draft)) }
            try #require(await eventually { rig.gate.withLock { $0.asked > requests } })
            switch action {
            case .stop:
                let stopped = try await h.engine.manage(.stop, revision: UUID())
                _ = try await h.engine.manage(.resume, revision: stopped.revision)
            case .telegram:
                try await h.engine.applyTelegramEmergency(.revoke)
            case .individual:
                #expect(await h.engine.handle(.revokeGrants(id: grant.id)) == [])
            case .switchOff:
                await rig.service.reconfigure(budget: SupervisorBudgetConfig(billingDay: 1, grantsEnabled: false))
            }
            rig.gate.withLock { $0.open = true }
            #expect(await pending.value.contains(where: HostEngine.isRefusal))
            if action == .switchOff {
                await rig.service.reconfigure(budget: SupervisorBudgetConfig(billingDay: 1, grantsEnabled: true))
            }
            await check(rig, grant: grant, allowed: false)
            #expect(try rig.audit().map(\.kind) == [.revoked, .given])
            let fresh = try await rig.give(scope)
            await check(rig, grant: fresh, allowed: true)
        }
    }
}
