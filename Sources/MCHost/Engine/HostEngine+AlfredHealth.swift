import CryptoKit
import Foundation
import MCProtocol

struct AlfredVitals {
    var issues = [String]()
    var critical = false
    var ready: Bool { issues.isEmpty }

    init(_ reading: StudioHealth, minimumFree: Int64) {
        if reading.memoryPressure != .normal {
            issues.append("memory pressure \(reading.memoryPressure.rawValue)")
            critical = reading.memoryPressure == .critical
        }
        if ![.nominal, .fair].contains(reading.thermal) {
            issues.append("thermal state \(reading.thermal.rawValue)")
            if reading.thermal == .critical { critical = true }
        }
        if let free = reading.diskFreeBytes {
            if free < minimumFree {
                issues.append("low disk space")
                if free < minimumFree / 2 { critical = true }
            }
        } else {
            issues.append("disk space unknown")
        }
        if let cpu = reading.cpuPercent {
            if cpu >= 70 { issues.append("high CPU load") }
        } else {
            issues.append("CPU load unknown")
        }
    }
}

/// Separate from signed settings. A background reading does not invalidate an
/// approval preview. The table stores digests only and expires after seven days.
struct MaintenanceReceipts {
    let store: Store

    /// Routine updates reserve work atomically. Alerts first check without
    /// reserving and only record the batch after the outbox accepts it.
    func unseen(_ items: [String], at now: Date, recording: Bool = true) throws -> [String] {
        guard !items.isEmpty else { return [] }
        return try store.withDatabase { db in
            try db.transaction {
                try db.execute("CREATE TABLE IF NOT EXISTS manager_receipts (digest TEXT PRIMARY KEY, created REAL NOT NULL) STRICT")
                try db.execute("DELETE FROM manager_receipts WHERE created <= ?", [.real(now.timeIntervalSince1970 - 7 * 86400)])
                var batch = Set<String>()
                return try items.filter { item in
                    let key = Data(SHA256.hash(data: Data(item.utf8))).base64EncodedString()
                    if !recording {
                        guard batch.insert(key).inserted else { return false }
                        return try db.query("SELECT 1 FROM manager_receipts WHERE digest = ?", [.text(key)]) { $0.int(0) }.isEmpty
                    }
                    return try !db.query("INSERT OR IGNORE INTO manager_receipts VALUES (?, ?) RETURNING 1",
                                         [.text(key), .real(now.timeIntervalSince1970)]) { $0.int(0) }.isEmpty
                }
            }
        }
    }
}

extension HostEngine {
    /// A minute sweep can outlive the task that scheduled it during shutdown.
    var maintenanceAllowed: Bool { !drive.stopping && !Task.isCancelled }

    public func observeManagerHealth(_ monitor: HealthMonitor) {
        managerMonitor = monitor
    }

    func reportingHealth(_ state: ManagerState) -> ManagerState {
        var result = state
        if state.mode == .active { result.health = latestManagerHealth }
        // An older laptop understands only the per-session map. This copy
        // never goes back to the journal or authorizes a standing grant.
        if state.mode != .off, let sessions = try? store.sessions() {
            for session in sessions where state.owners[session.id] == nil && state.control(of: flagged(session)) == .managed {
                result.owners[session.id] = .managed
            }
        }
        return result
    }

    /// The minute tick invokes this without holding up session reconciliation.
    /// No automatic work while disabled, waiting on a durable claim or already sampling.
    func maintainDevelopment() async {
        let now = clock()
        guard maintenanceAllowed, !maintenanceInProgress, let monitor = managerMonitor,
              !(0..<900).contains(now.timeIntervalSince(lastMaintenance)),
              let state = try? managerJournal.read(), state.mode == .active else { return }
        maintenanceInProgress = true
        defer { maintenanceInProgress = false }
        let reading = await monitor.managerReading(at: now)
        let snapshot = try? await supervisor?.checkedSuggestions(projectPath: nil)
        let feed = snapshot?.items ?? []
        let reports = await projectHealth(state, suggestions: feed)
        guard maintenanceAllowed, (try? managerJournal.read())?.revision == state.revision,
              (0...60).contains(clock().timeIntervalSince(reading.sampledAt)) else { return }
        lastMaintenance = now
        let threshold = config.effectiveHousekeeping.lowDiskBytes(totalBytes: reading.diskTotalBytes.map(Int64.init))
        let vitals = AlfredVitals(reading, minimumFree: threshold)
        var host = vitals.issues
        if snapshot == nil { host.append("suggestions unavailable · checks incomplete") }
        else if snapshot?.more != 0 { host.append("visible suggestions only · checks incomplete") }
        let setup = feed.count { $0.kind == .environment && $0.projectPath == nil }
        if setup > 0 { host.append("\(setup) setup warnings") }
        let interrupted = managerBatch == nil ? state.updateClaim : nil
        if interrupted != nil { host.append("update on hold · check /activity") }
        let managed = state.inventory?.resources.count { $0.status == .managed } ?? 0
        if reports.count < managed { host.append("project checks incomplete") }
        let machine = feed.filter { $0.projectPath == nil }
        let major = machine.filter { $0.maintenanceRisk == .major }.map { item in
            let label = SupervisorText.line(item.title, maxBytes: 80)
            let facts = SupervisorText.line(item.facts, maxBytes: 60)
            let line = "\(label) · \(facts)"
            return TelegramJournal.safe(line) ? line : "Check \(item.kind.rawValue) in Suggestions"
        }
        let routine = machine.filter { $0.maintenanceRisk == .routine }
        latestManagerHealth = AlfredHealth(sampledAt: reading.sampledAt, host: host,
            projects: reports.map { .init(id: $0.id, issues: $0.issues, checked: $0.checked) },
            decisions: Array(major.prefix(20)), routine: routine.count)
        reportManager(state)
        do {
            if let interrupted {
                await notifyUpdateHold(interrupted)
                guard maintenanceAllowed, (try? managerJournal.read())?.revision == state.revision else { return }
            }
            var incidents = reports.filter(\.critical).map {
                "Project \($0.id.uuidString.prefix(8)) · " + $0.issues.joined(separator: " · ")
            }
            if vitals.critical { incidents.insert("Studio · " + vitals.issues.joined(separator: " · "), at: 0) }
            try await notifyHealth("Health needs attention", incidents, urgent: true)
            guard maintenanceAllowed, (try? managerJournal.read())?.revision == state.revision else { return }
            try await notifyHealth("Updates for your review", major, urgent: false)
            guard state.automaticMaintenance, state.updateClaim == nil, vitals.ready, snapshot?.more == 0,
                  setup == 0, incidents.isEmpty, managed == reports.count, reports.allSatisfy(\.checked),
                  maintenanceAllowed, managerBatch == nil, !routine.isEmpty else { return }
            // The runner independently checks idle state and authority before launch.
            // Suppress repeated work on a stale feed, even after a process restart.
            for item in routine {
                do {
                    _ = try await startRoutineUpdate(item, revision: state.revision)
                    return
                } catch ManagerIssue.restricted {
                    return
                } catch ManagerIssue.stale {
                    guard maintenanceAllowed, (try? managerJournal.read())?.revision == state.revision else { return }
                }
            }
        } catch {
            log("manager: maintenance deferred. Inspect the current feed and activity.")
        }
    }

    func noticeSender(urgent: Bool) -> (@Sendable (String) async -> Bool)? {
        if let enqueue = managerNoticeQueue { return { text in await enqueue(text, urgent) } }
        // A direct notifier accepts the message when its callback completes.
        guard let send = (urgent ? managerUrgent : nil) ?? managerNotifier else { return nil }
        return { text in await send(text); return true }
    }

    private func notifyHealth(_ title: String, _ items: [String], urgent: Bool) async throws {
        guard maintenanceAllowed, let send = noticeSender(urgent: urgent) else { return }
        let receipts = MaintenanceReceipts(store: store)
        let rows = try receipts.unseen(items, at: clock(), recording: false)
        guard !rows.isEmpty else { return }
        let extra = rows.count > 6 ? "\nAnd \(rows.count - 6) more." : ""
        let text = title + "\n" + rows.prefix(6).joined(separator: "\n") + extra + "\n/health · /suggestions"
        if await send(text) { _ = try receipts.unseen(rows, at: clock()) }
    }

    func notifyUpdateHold(_ claim: ManagerUpdateClaim) async {
        guard maintenanceAllowed, let send = noticeSender(urgent: true) else { return }
        let receipts = MaintenanceReceipts(store: store)
        let key = "inspect \(claim.id)"
        // If the ledger is unavailable, err towards another alert.
        guard (try? receipts.unseen([key], at: clock(), recording: false).isEmpty) != true else { return }
        if await send("Inspect the installed version before clearing the update hold · " + claim.label + "\n/activity") {
            _ = try? receipts.unseen([key], at: clock())
        }
    }

    func healthSummary(_ state: ManagerState) -> String {
        guard state.mode == .active else { return "Health checks are \(state.mode.rawValue)." }
        guard let report = latestManagerHealth else { return "Waiting for Alfred’s first health check." }
        let age = Int(max(0, clock().timeIntervalSince(report.sampledAt) / 60))
        var lines = ["Alfred · last check \(age) min ago", report.overview]
        for project in report.projects.filter({ !$0.issues.isEmpty }).prefix(8) {
            lines.append("Project \(project.id.uuidString.prefix(8)) · " + project.issues.joined(separator: " · "))
        }
        lines += report.decisions.prefix(6)
        lines.append("Routine updates · \(report.routine) eligible · automatic maintenance \(state.automaticMaintenance ? "on" : "off")")
        return lines.joined(separator: "\n")
    }
}
