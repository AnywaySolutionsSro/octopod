import Foundation
import MCProtocol

enum ManagerIssue: String, Error {
    case stale = "Manager state changed. Refresh and try again."
    case ineligible = "That session cannot be managed in its current mode."
    case busy = "The worker limit is reached or this project is busy. Try again when a slot and the project are free."
    case invalid = "The requested change is not available."
    case sessionFailed = "The session did not confirm this action. Check its state before trying again."
    case unsupportedAction = "This agent or Studio version doesn’t support that action. The session is unchanged."
    case unavailable = "Enable the manager and resume it before assigning work."
    case stopFailed = "Octopod could not save Emergency stop. Check Manager and retry Emergency stop."
    case grantsPending = "Octopod cannot verify revocation of standing grants. Retry Revoke all."
    case full = "The manager queue is full."
    case restricted = "This action is outside the manager’s authority."
    case uncertainService = "An unverified service action still needs this project. Refresh it in Services or exclude the project to revoke access."
    case uncertainUpdate = "An interrupted package update needs inspection. Check Manager activity or /activity."
}

extension ManagerState {
    mutating func transfer(_ session: SessionInfo, to mode: SessionControlMode) throws {
        if mode != .manual {
            var check = self
            check.owners[session.id] = mode
            guard check.control(of: session) == mode else { throw ManagerIssue.ineligible }
        }
        owners[session.id] = mode
        if mode != .managed { mcpClients?.removeAll { $0.session == session.id } }
        for index in jobs.indices where jobs[index].worker == session.id || jobs[index].reviewer == session.id {
            if mode != .managed, [.dispatching, .running, .review].contains(jobs[index].phase) {
                jobs[index].phase = .ownerHold
                jobs[index].reason = "The owner took over this session."
            }
        }
    }
}

/// Serialized by the host store. The compare, state change and receipt are one transaction.
/// The audit only contains host-authored event labels, never messages or worker output.
struct ManagerJournal: Sendable {
    let store: Store

    func deferTakeover(_ session: String) throws {
        try store.withDatabase { db in
            try db.execute("CREATE TABLE IF NOT EXISTS manager_interventions (session TEXT PRIMARY KEY, revision TEXT NOT NULL) STRICT")
            try db.execute("INSERT OR REPLACE INTO manager_interventions VALUES (?,?)", [.text(session), .text(UUID().uuidString)])
        }
    }

    func load(_ db: SQLiteDatabase) throws -> ManagerState {
        try db.execute("CREATE TABLE IF NOT EXISTS manager_state (id INTEGER PRIMARY KEY CHECK(id=1), body TEXT NOT NULL) STRICT")
        let rows = try db.query("SELECT body FROM manager_state WHERE id=1") { try $0.text(0) }
        guard let json = rows.first else { return ManagerState() }
        var state = try JSONDecoder().decode(ManagerState.self, from: Data(json.utf8))
        // A missing flag on disk is an earlier Studio's journal. Preserve every
        // entry, since old automatic Assisted rows and owner choices look alike.
        state.automaticSessions = true
        state.managesAllModes = true
        try ManagerMemory.restoreLegacy(db, state: &state)
        // A recovery marker is independent of the damaged JSON. Any managed
        // worker whose owner intervened must remain held until a signed handback.
        let table = try db.query("SELECT name FROM sqlite_master WHERE name='manager_interventions'") { try $0.text(0) }
        if !table.isEmpty {
            let held = try db.query("SELECT session,revision FROM manager_interventions ORDER BY rowid") {
                (try $0.text(0), try $0.text(1))
            }
            if let last = held.last, let revision = UUID(uuidString: last.1) { state.revision = revision }
            for (id, _) in held where state.owners[id] == .managed && state.hasAssignment(id) {
                state.owners[id] = .assisted
                state.mcpClients?.removeAll { $0.session == id }
                for i in state.jobs.indices where (state.jobs[i].worker == id || state.jobs[i].reviewer == id)
                        && ![.cancelled, .complete].contains(state.jobs[i].phase) {
                    // Tests run while the journal was unreadable may have
                    // superseded the worker's last result. A reviewer did not run them.
                    if state.jobs[i].worker == id { try clearTestEvidence(state.jobs[i], in: db) }
                    state.jobs[i].phase = .ownerHold
                    state.jobs[i].reason = "Owner intervened during Manager recovery."
                }
            }
        }
        return state
    }

    func read() throws -> ManagerState { try store.withDatabase { try load($0) } }

    @discardableResult
    func edit(expected: UUID?, event: String, at date: Date, claiming idea: SupervisorIdea? = nil, revokeGrants: Bool = false,
              _ change: (inout ManagerState) throws -> Void) throws -> ManagerState {
        try store.withDatabase { db in
            try db.transaction {
                var state = try load(db)
                if let expected, state.revision != expected { throw ManagerIssue.stale }
                if let idea, state.hasClaimedIdea(idea.id) { throw ManagerIssue.stale }
                let before = state.learned
                let owners = state.owners
                let wasStopped = state.mode == .stopped
                try change(&state)
                // Commit loss of the worker's test receipt with the hold.
                // Intervening in a reviewer only invalidates that review.
                for job in state.jobs where job.phase == .ownerHold {
                    if let id = job.worker, owners[id] == .managed, state.owners[id] != .managed {
                        try clearTestEvidence(job, in: db)
                    }
                }
                if revokeGrants { try GrantStore.blockGrants(db, at: date) }
                if wasStopped && state.mode == .active { _ = try GrantStore.revocationRevision(db) }
                if let idea {
                    // A direct session may have claimed this suggestion while the
                    // feed was being checked. Commit the claim and job together.
                    let visible = try db.query("""
                        SELECT id FROM supervisor_ideas WHERE id = ? AND project_path = ? AND status = 'new'
                        AND title = ? AND rationale = ? AND kind = ? AND proposed_prompt IS ? AND business_logic = ?
                        AND NOT EXISTS (SELECT 1 FROM supervisor_proposal_starts WHERE proposal_id = supervisor_ideas.id)
                        """, [.text(idea.id.uuidString), .text(idea.projectPath), .text(idea.title), .text(idea.rationale),
                              .text(idea.kind.rawValue), idea.proposedPrompt.map(SQLValue.text) ?? .null,
                              .int(idea.businessLogic ? 1 : 0)]) { try $0.text(0) }
                    guard !visible.isEmpty, try state.admittedBeforeIdeaRun(idea, in: db) else { throw ManagerIssue.stale }
                    state.claimedIdeas = Array(((state.claimedIdeas ?? []) + [idea.id]).suffix(256))
                }
                state.revision = UUID()
                try ManagerMemory.record(db, before: before, state: &state, now: date)
                state.recentEvents = [event] + state.recentEvents.prefix(19)
                let data = try JSONEncoder().encode(state)
                // Leave headroom for stop, pause and revocation when a full queue is active.
                let limit = state.mode == .active ? 252 : 256
                guard data.count <= limit * 1024 else { throw ManagerIssue.full }
                let saved = try db.query("INSERT OR REPLACE INTO manager_state(id, body) VALUES(1, ?) RETURNING id",
                                         [.text(String(decoding: data, as: UTF8.self))]) { $0.int(0) }
                guard saved == [1] else { throw StoreError.invalid("Manager state was not saved") }
                if try !db.query("SELECT name FROM sqlite_master WHERE name='manager_interventions'", row: { try $0.text(0) }).isEmpty {
                    try db.execute("DELETE FROM manager_interventions")
                }
                try db.execute("CREATE TABLE IF NOT EXISTS manager_activity (revision TEXT PRIMARY KEY, at REAL NOT NULL, event TEXT NOT NULL) STRICT")
                try db.execute("INSERT INTO manager_activity VALUES (?, ?, ?)", [
                    .text(state.revision.uuidString), .real(date.timeIntervalSince1970), .text(event)])
                return state
            }
        }
    }

    /// The unique proposal receipt is durable before first delivery. After a
    /// lost send response, retrying requires a new owner assignment.
    func reserveIdea(_ idea: UUID, for assignment: UUID?, session: SessionInfo, at date: Date) throws {
        try store.withDatabase { db in
            try db.transaction {
                let state = try load(db)
                if let assignment {
                    guard let job = state.jobs.first(where: { $0.id == assignment }),
                          job.worker == session.id, job.phase == .dispatching,
                          (job.ownerIdea ?? job.initiative) == idea else { throw ManagerIssue.stale }
                } else if state.hasClaimedIdea(idea) {
                    throw ManagerIssue.stale
                }
                try db.execute("""
                    INSERT INTO supervisor_proposal_starts (proposal_id, kind, project_path, session_id, started_at)
                    VALUES (?, 'idea', ?, ?, ?)
                    """, [.text(idea.uuidString), .text(session.projectPath), .text(session.id), .real(date.timeIntervalSince1970)])
            }
        }
    }
}
