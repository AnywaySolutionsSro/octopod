import Foundation
import MCProtocol

/// The standing grants the user gave, in the host's SQLite store, with the time of every use.
/// Not a numbered migration: every method first runs `schema`, which is idempotent.
///
/// `give` is the only way a grant comes to exist, and the host calls it only for the user.
/// Triggers keep a grant's terms as they were given: its row is never deleted or replaced, its
/// scope, project, goal and times never change, `revoked_at` is set once, and `uses` only goes
/// up by one. Use times are append-only. `give`, `revoke` and `recordUse` write their audit
/// rows (`AuditStore`) in the same transaction as the change they record.
struct GrantStore: Sendable {
    static let schema = [
        """
        CREATE TABLE IF NOT EXISTS supervisor_grants (
            id TEXT PRIMARY KEY NOT NULL,
            scope TEXT NOT NULL,
            project_path TEXT NOT NULL,
            goal_id TEXT,
            created_at REAL NOT NULL,
            expires_at REAL NOT NULL,
            uses INTEGER NOT NULL,
            revoked_at REAL
        ) STRICT
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grants_no_delete BEFORE DELETE ON supervisor_grants
        BEGIN SELECT RAISE(ABORT, 'grants are an audit trail'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grants_no_replace BEFORE INSERT ON supervisor_grants
        WHEN EXISTS (SELECT 1 FROM supervisor_grants WHERE id = NEW.id OR rowid = NEW.rowid)
        BEGIN SELECT RAISE(ABORT, 'a grant is never replaced'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grants_fixed_terms
        BEFORE UPDATE OF id, scope, project_path, goal_id, created_at, expires_at ON supervisor_grants
        BEGIN SELECT RAISE(ABORT, 'a grant keeps the terms it was given'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grants_revoke_once BEFORE UPDATE OF revoked_at ON supervisor_grants
        WHEN OLD.revoked_at IS NOT NULL OR NEW.revoked_at IS NULL
        BEGIN SELECT RAISE(ABORT, 'a grant is revoked once'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grants_uses_step BEFORE UPDATE OF uses ON supervisor_grants
        WHEN NEW.uses IS NOT OLD.uses + 1
        BEGIN SELECT RAISE(ABORT, 'a use is counted one at a time'); END
        """,
        """
        CREATE TABLE IF NOT EXISTS supervisor_grant_uses (
            grant_id TEXT NOT NULL,
            used_at REAL NOT NULL
        ) STRICT
        """,
        "CREATE INDEX IF NOT EXISTS supervisor_grant_uses_grant ON supervisor_grant_uses (grant_id, used_at)",
        // The sessions a grant started that were seen ending `errored`: kept when the session is gone.
        """
        CREATE TABLE IF NOT EXISTS supervisor_grant_errors (
            grant_id TEXT NOT NULL,
            session_id TEXT NOT NULL,
            at REAL NOT NULL,
            PRIMARY KEY (grant_id, session_id)
        ) STRICT
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grant_errors_no_change BEFORE UPDATE ON supervisor_grant_errors
        BEGIN SELECT RAISE(ABORT, 'grant errors are append-only'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grant_errors_no_delete BEFORE DELETE ON supervisor_grant_errors
        BEGIN SELECT RAISE(ABORT, 'grant errors are append-only'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grant_uses_no_replace BEFORE INSERT ON supervisor_grant_uses
        WHEN EXISTS (SELECT 1 FROM supervisor_grant_uses WHERE rowid = NEW.rowid)
        BEGIN SELECT RAISE(ABORT, 'grant uses are append-only'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grant_uses_no_update BEFORE UPDATE ON supervisor_grant_uses
        BEGIN SELECT RAISE(ABORT, 'grant uses are append-only'); END
        """,
        """
        CREATE TRIGGER IF NOT EXISTS supervisor_grant_uses_no_delete BEFORE DELETE ON supervisor_grant_uses
        BEGIN SELECT RAISE(ABORT, 'grant uses are append-only'); END
        """,
    ]

    /// Why a grant was not given, revoked or used.
    enum Failure: Error, Equatable {
        /// The time is not a finite number of seconds from 1970 to before `Date.distantFuture`.
        case timeOutOfRange
        /// No such grant, or it is revoked, expired or not yet given at that time.
        case notLive
        /// Its count of sessions, or its rate of messages in the last hour, is reached.
        case usedUp
        /// The grant it would make ends after `validTimes` or is outside `SupervisorGrant.Limits`.
        case outsideLimits
        /// The project already has a live grant of the same scope kind (`Limits.livePerKind`).
        case alreadyLive
    }

    /// The most grants, or use times, one read returns.
    static let maxRead = 512
    /// Characters of a stored scope read back; a longer one is cut and then fails to decode.
    static let maxScopeCharacters = 1_024
    /// Characters of a stored project path read back; a longer one fails `SupervisorGrant`'s check.
    static let maxPathCharacters = BoardLimits.pathBytes + 1
    static let validTimes = AuditStore.validTimes

    let store: Store

    init(store: Store) {
        self.store = store
    }

    // The Manager can commit a stop even when the grant revision or audit cannot
    // be written. Keep the original cutoff and the latest change through retries.
    private static let blockSchema = """
        CREATE TABLE IF NOT EXISTS manager_grant_block (
            id INTEGER PRIMARY KEY CHECK(id=1), pending_since REAL NOT NULL, changed_at REAL NOT NULL
        ) STRICT
        """

    @discardableResult
    static func blockGrants(_ db: SQLiteDatabase, at date: Date) throws -> (pending: Double, changed: Double) {
        try db.execute(blockSchema)
        let rows = try db.query("""
            INSERT INTO manager_grant_block VALUES (1, ?1, ?1)
            ON CONFLICT(id) DO UPDATE SET pending_since = MIN(pending_since, excluded.pending_since),
                changed_at = MAX(changed_at, excluded.changed_at)
            RETURNING pending_since, changed_at
            """, [.real(date.timeIntervalSince1970)]) { ($0.real(0), $0.real(1)) }
        guard let block = rows.first else { throw ManagerIssue.grantsPending }
        return block
    }

    private static let revocationSchema = """
        CREATE TABLE IF NOT EXISTS supervisor_grant_revocation (
            id INTEGER PRIMARY KEY CHECK(id=1), revision TEXT NOT NULL, changed_at REAL NOT NULL, pending_since REAL
        ) STRICT
        """

    /// An individual change leaves any pending bulk cutoff intact.
    private static func changeRevision(_ db: SQLiteDatabase, at seconds: Double, pending: Double? = nil) throws -> Double {
        try db.execute(revocationSchema)
        let revision = UUID().uuidString
        let rows = try db.query("""
            INSERT INTO supervisor_grant_revocation VALUES(1, ?1, ?2, ?3)
            ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, changed_at = MAX(changed_at, excluded.changed_at),
                pending_since = COALESCE(MIN(pending_since, excluded.pending_since), pending_since, excluded.pending_since)
            RETURNING revision, pending_since
            """, [.text(revision), .real(seconds), pending.map(SQLValue.real) ?? .null]) { (try $0.text(0), $0.optionalReal(1)) }
        guard let row = rows.first, row.0 == revision, validTimes.contains(row.1 ?? seconds) else { throw ManagerIssue.grantsPending }
        return row.1 ?? seconds
    }

    static func revocationRevision(_ db: SQLiteDatabase, signedAt: Date? = nil) throws -> String {
        try db.execute(blockSchema)
        guard try db.query("SELECT 1 FROM manager_grant_block", row: { $0.int(0) }).isEmpty else { throw ManagerIssue.grantsPending }
        try db.execute(revocationSchema)
        return try db.query("SELECT revision, pending_since, changed_at FROM supervisor_grant_revocation") { row in
            guard row.optionalReal(1) == nil else { throw ManagerIssue.grantsPending }
            // Even the earliest time compatible with this whole second and the
            // permitted clock difference must be later than the last change.
            if let signedAt, signedAt.timeIntervalSince1970.rounded(.down) <= row.real(2) + PresenceGate.maxSkew {
                throw ManagerIssue.stale
            }
            return try row.text(0)
        }.first ?? ""
    }

    /// Capture before the project lookup, then compare inside the give transaction.
    func approvalRevision(signedAt: Date?) throws -> String {
        try store.withDatabase { try revision($0, forUse: false, signedAt: signedAt) }
    }

    private func revision(_ db: SQLiteDatabase, forUse: Bool, signedAt: Date? = nil) throws -> String {
        let mode = try ManagerJournal(store: store).load(db).mode
        guard mode != .stopped, !forUse || mode != .paused else { throw Failure.notLive }
        return try Self.revocationRevision(db, signedAt: signedAt)
    }

    /// The grants live at `now` (given, not expired, never revoked), the soonest to expire
    /// first. A row that is not a valid `SupervisorGrant` is left out.
    func live(now: Date, forUse: Bool = false) throws -> [SupervisorGrant] {
        let seconds = now.timeIntervalSince1970
        return try store.withDatabase { db in
            try Self.makeSchema(db)
            if forUse { _ = try revision(db, forUse: true) }
            return try Self.grants(
                db, where: "revoked_at IS NULL AND created_at <= ?3 AND expires_at > ?3 AND \(Self.notExpiredClause) ORDER BY expires_at, id LIMIT ?4",
                [.real(seconds), .int(Int64(Self.maxRead))]
            ).filter { $0.isLive(at: now) }
        }
    }

    /// Stores the grant the user gave and its `given` audit row, together. Its life starts at
    /// `at` cut to the whole second, so it lasts exactly `draft.durationSeconds`. A start
    /// outside `validTimes` is `Failure.timeOutOfRange`; an end outside it, or a grant
    /// `SupervisorGrant` refuses, is `Failure.outsideLimits`. An unrevoked grant of the same scope
    /// kind in the project whose life overlaps this one's is `Failure.alreadyLive`
    /// (`SupervisorGrant.Limits.livePerKind`). A reused id is a store error.
    func give(_ draft: GrantDraft, id: UUID, at: Date, expectedRevision: String? = nil) throws -> SupervisorGrant {
        guard Self.validTimes.contains(at.timeIntervalSince1970) else { throw Failure.timeOutOfRange }
        let start = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down))
        let end = start.addingTimeInterval(TimeInterval(draft.durationSeconds))
        guard Self.validTimes.contains(end.timeIntervalSince1970), let grant = SupervisorGrant(
            id: id, scope: draft.scope, projectPath: draft.projectPath, goalId: draft.goalId, createdAt: start,
            expiresAt: end, uses: 0, revokedAt: nil) else { throw Failure.outsideLimits }
        let scope = String(decoding: try JSONEncoder().encode(grant.scope), as: UTF8.self)
        try store.withDatabase { db in
            try Self.makeSchema(db)
            try db.transaction {
                let current = try revision(db, forUse: false)
                if let expectedRevision, current != expectedRevision { throw ManagerIssue.stale }
                // Two gives at once cannot both pass. A recorded expiry ends
                // the overlap permanently, even after the clock moves back.
                let live = try Self.grants(
                    db, where: """
                        project_path = ?3 AND revoked_at IS NULL AND expires_at > ?4 AND created_at < ?5
                        AND \(Self.notExpiredClause) LIMIT ?6
                        """,
                    [.text(grant.projectPath), .real(start.timeIntervalSince1970), .real(end.timeIntervalSince1970),
                     .int(Int64(Self.maxRead))])
                guard live.count(where: { $0.scope.kind == grant.scope.kind }) < SupervisorGrant.Limits.livePerKind else {
                    throw Failure.alreadyLive
                }
                try db.execute(
                    """
                    INSERT INTO supervisor_grants (id, scope, project_path, goal_id, created_at, expires_at, uses, revoked_at)
                    VALUES (?, ?, ?, ?, ?, ?, 0, NULL)
                    """,
                    [.text(id.uuidString), .text(scope), .text(grant.projectPath), grant.goalId.map { .text($0.uuidString) } ?? .null,
                     .real(grant.createdAt.timeIntervalSince1970), .real(grant.expiresAt.timeIntervalSince1970)])
                try AuditStore.insert(.given(grantId: id, at: start), into: db)
            }
        }
        return grant
    }

    /// Revokes the grant with `id`, or every grant when `id` is nil, that is not revoked and
    /// not expired at `at` (a grant given for later included), each with a `revoked` audit
    /// row. Returns how many it revoked.
    func revoke(_ id: UUID?, at: Date) throws -> Int {
        let seconds = at.timeIntervalSince1970
        guard Self.validTimes.contains(seconds) else { throw Failure.timeOutOfRange }
        return try store.withDatabase { db in
            // Commit the block before touching grant data, including when Manager is off.
            let cutoff: Double
            if id == nil {
                let block = try Self.blockGrants(db, at: at)
                cutoff = try Self.changeRevision(db, at: block.changed, pending: block.pending)
            } else {
                cutoff = seconds
            }
            try Self.makeSchema(db)
            return try db.transaction {
                if id == nil {
                    // Finish every missed expiry in this transaction. A clock rollback
                    // cannot revive a grant once its original expiry is in the audit.
                    while try Self.expirePage(db, through: cutoff).count == Self.maxRead {}
                }
                let target = id.map { SQLValue.text($0.uuidString) } ?? .null
                let revoked = try db.query(
                    """
                    UPDATE supervisor_grants SET revoked_at = ?1
                    WHERE revoked_at IS NULL AND expires_at > ?3 AND (?2 IS NULL OR id = ?2)
                      AND \(Self.notExpiredClause) RETURNING id
                    """,
                    [.real(seconds), target, .real(cutoff)]
                ) { try $0.text(0) }
                for value in revoked {
                    guard let grantId = UUID(uuidString: value) else { throw ManagerIssue.grantsPending }
                    try Self.recordEnd(.revoked(grantId: grantId, at: at), in: db)
                }
                // A skipped write must not count as a successful end. For revoke
                // all, even rows outside the live list must have a durable end.
                let remaining = try db.query("""
                    SELECT 1 FROM supervisor_grants WHERE revoked_at IS NULL AND \(Self.notExpiredClause)
                        AND (?1 IS NULL OR (id = ?1 AND expires_at > ?2)) LIMIT 1
                    """, [target, .real(cutoff)]) { $0.int(0) }
                guard remaining.isEmpty else { throw ManagerIssue.grantsPending }
                if id == nil {
                    try db.execute("UPDATE supervisor_grant_revocation SET pending_since = NULL")
                    try db.execute("DELETE FROM manager_grant_block")
                    _ = try Self.revocationRevision(db)
                } else if !revoked.isEmpty {
                    _ = try Self.changeRevision(db, at: seconds)
                }
                return revoked.count
            }
        }
    }

    /// Counts one use at `at` for the proposal's `action`, after checking again what the gate
    /// checked: the grant is live, and under its count (`startSessions`) or its hourly rate
    /// (`messageOwnSessions`). The `used` audit row, the count and the use time are written
    /// together or not at all. Throws when the action cannot be encoded for its hash.
    func recordUse(_ id: UUID, proposalId: UUID, action: ThreadAction, at: Date) throws {
        let seconds = at.timeIntervalSince1970
        guard Self.validTimes.contains(seconds) else { throw Failure.timeOutOfRange }
        let entry = try AuditEntry.used(grantId: id, proposalId: proposalId, action: action, at: at)
        try store.withDatabase { db in
            try Self.makeSchema(db)
            try db.transaction {
                _ = try revision(db, forUse: true)
                let found = try Self.grants(db, where: "id = ?3", [.text(id.uuidString)])
                guard let grant = found.first, grant.isLive(at: at), try !Self.hasExpiredRow(id, db) else { throw Failure.notLive }
                guard try Self.hasRoom(grant, at: at, db) else { throw Failure.usedUp }
                try AuditStore.insert(entry, into: db)
                try db.execute("UPDATE supervisor_grants SET uses = uses + 1 WHERE id = ?", [.text(id.uuidString)])
                try db.execute(
                    "INSERT INTO supervisor_grant_uses (grant_id, used_at) VALUES (?, ?)", [.text(id.uuidString), .real(seconds)])
            }
        }
    }

    /// Every grant's uses later than one hour before `now`, uses dated after `now` included,
    /// oldest first: what `GrantGate` counts against a rate. When there are more than
    /// `maxRead`, the newest are kept.
    func usage(now: Date) throws -> GrantUsage {
        let since = now.addingTimeInterval(-GrantUsage.rateWindowSeconds).timeIntervalSince1970
        let uses = try store.withDatabase { db in
            try Self.makeSchema(db)
            return try db.query(
                "SELECT grant_id, used_at FROM supervisor_grant_uses WHERE used_at > ? ORDER BY used_at DESC, rowid DESC LIMIT ?",
                [.real(since), .int(Int64(Self.maxRead))]
            ) { row in (UUID(uuidString: try row.text(0)), Date(timeIntervalSince1970: row.real(1))) }
        }
        let known = uses.reversed().compactMap { id, time in id.map { ($0, [time]) } }
        return GrantUsage(useTimes: Dictionary(known, uniquingKeysWith: +))
    }

    /// The grants with these ids (at most `maxRead` are looked up), in no order. A row that is
    /// not a valid grant is left out.
    func grants(ids: [UUID]) throws -> [SupervisorGrant] {
        let wanted = Array(Set(ids).prefix(Self.maxRead))
        guard !wanted.isEmpty else { return [] }
        return try store.withDatabase { db in
            try Self.makeSchema(db)
            return try Self.grants(db, where: "id IN (\(BoardStore.placeholders(wanted.count)))", wanted.map { .text($0.uuidString) })
        }
    }

    /// Writes an `expired` audit row, dated at its expiry, for each grant that expired by `now`
    /// without being revoked and has none yet (at most `maxRead` at a time). Returns their ids.
    func expire(now: Date) throws -> [UUID] {
        let seconds = now.timeIntervalSince1970
        guard Self.validTimes.contains(seconds) else { throw Failure.timeOutOfRange }
        return try store.withDatabase { db in
            try Self.makeSchema(db)
            return try db.transaction { try Self.expirePage(db, through: seconds) }
        }
    }

    private static func expirePage(_ db: SQLiteDatabase, through seconds: Double) throws -> [UUID] {
        let ended = try db.query("""
            SELECT id, expires_at FROM supervisor_grants
            WHERE revoked_at IS NULL AND expires_at <= ?1 AND \(notExpiredClause)
            ORDER BY expires_at LIMIT ?2
            """, [.real(seconds), .int(Int64(maxRead))]) { (try $0.text(0), $0.real(1)) }
        return try ended.compactMap { value, at in
            // The audit stores UUIDs in canonical form. Only an exact match
            // removes this grant from the next page of unaudited expiries.
            guard let id = UUID(uuidString: value), id.uuidString == value, validTimes.contains(at) else { return nil }
            try recordEnd(.expired(grantId: id, at: Date(timeIntervalSince1970: at)), in: db)
            return id
        }
    }

    private static func recordEnd(_ entry: AuditEntry, in db: SQLiteDatabase) throws {
        try AuditStore.insert(entry, into: db)
        guard try db.query("SELECT changes()", row: { $0.int(0) }) == [1] else { throw ManagerIssue.grantsPending }
    }

    /// A grant with an `expired` audit row is never live again, even when the clock goes back.
    static let notExpiredClause =
        "NOT EXISTS (SELECT 1 FROM supervisor_audit WHERE kind = 'expired' AND grant_id = supervisor_grants.id)"

    private static func hasExpiredRow(_ id: UUID, _ db: SQLiteDatabase) throws -> Bool {
        try db.query(
            "SELECT COUNT(*) FROM supervisor_audit WHERE kind = 'expired' AND grant_id = ?", [.text(id.uuidString)]) { $0.int(0) }[0] > 0
    }

    /// Notes that session `sessionId`, which grant `id` started, was seen ending `errored`; once.
    func noteErrored(_ id: UUID, sessionId: String, at: Date) throws {
        try store.withDatabase { db in
            try Self.makeSchema(db)
            try db.execute(
                "INSERT INTO supervisor_grant_errors (grant_id, session_id, at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
                [.text(id.uuidString), .text(sessionId), .real(at.timeIntervalSince1970)])
        }
    }

    /// How many sessions grant `id` started were ever seen ending `errored`.
    func erroredCount(_ id: UUID) throws -> Int {
        try store.withDatabase { db in
            try Self.makeSchema(db)
            return Int(try db.query(
                "SELECT COUNT(*) FROM supervisor_grant_errors WHERE grant_id = ?", [.text(id.uuidString)]) { $0.int(0) }[0])
        }
    }

    private static func hasRoom(_ grant: SupervisorGrant, at: Date, _ db: SQLiteDatabase) throws -> Bool {
        switch grant.scope {
        case .startSessions(let max, _, _):
            return grant.uses < max
        case .messageOwnSessions(let maxPerHour):
            let since = at.addingTimeInterval(-GrantUsage.rateWindowSeconds).timeIntervalSince1970
            let recent = try db.query(
                "SELECT COUNT(*) FROM supervisor_grant_uses WHERE grant_id = ? AND used_at > ?",
                [.text(grant.id.uuidString), .real(since)]) { $0.int(0) }[0]
            return recent < Int64(maxPerHour)
        case .controlOwnSessions:
            return true
        }
    }

    /// Rows of `supervisor_grants` matching `clause`, whose binds start at `?3` (`?1` and
    /// `?2` are the read caps). A row that is not a valid grant is left out.
    private static func grants(_ db: SQLiteDatabase, where clause: String, _ binds: [SQLValue]) throws -> [SupervisorGrant] {
        try db.query(
            """
            SELECT id, substr(scope, 1, ?1), substr(project_path, 1, ?2), goal_id, created_at, expires_at, uses, revoked_at
            FROM supervisor_grants WHERE \(clause)
            """,
            [.int(Int64(maxScopeCharacters)), .int(Int64(maxPathCharacters))] + binds,
            row: grant(from:))
            .compactMap { $0 }
    }

    private static func grant(from row: Row) throws -> SupervisorGrant? {
        let goalText = try row.optionalText(3)
        let goal = goalText.flatMap(UUID.init(uuidString:))
        let times = [row.real(4), row.real(5)] + (row.optionalReal(7).map { [$0] } ?? [])
        guard let id = UUID(uuidString: try row.text(0)), (goal == nil) == (goalText == nil),
              times.allSatisfy(validTimes.contains), let uses = Int(exactly: row.int(6)),
              let scope = try? JSONDecoder().decode(SupervisorGrant.Scope.self, from: Data(try row.text(1).utf8))
        else { return nil }
        return SupervisorGrant(
            id: id, scope: scope, projectPath: try row.text(2), goalId: goal, createdAt: Date(timeIntervalSince1970: times[0]),
            expiresAt: Date(timeIntervalSince1970: times[1]), uses: uses,
            revokedAt: row.optionalReal(7).map(Date.init(timeIntervalSince1970:)))
    }

    /// Its own tables, and the audit's, which `give` and `revoke` write to.
    private static func makeSchema(_ db: SQLiteDatabase) throws {
        try AuditStore.makeSchema(db)
        for statement in schema {
            try db.execute(statement)
        }
    }
}
