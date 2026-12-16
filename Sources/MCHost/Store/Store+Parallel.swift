import Foundation
import MCProtocol

/// Each session's parallel limit (PAR1, `ParallelLimit`), beside its session as its name is:
/// set once when the session starts, read at every launch of its agent, and removed with the
/// session. A session without a row has no limit.
extension Store {
    /// 23: one row per session that has a limit.
    static let parallelMigration = [
        """
        CREATE TABLE IF NOT EXISTS session_parallel_limits (
            session_id TEXT PRIMARY KEY NOT NULL,
            parallel_limit INTEGER NOT NULL
        ) STRICT
        """,
    ]

    /// Keeps the session's limit (`nil` removes it). A value outside `ParallelLimit.range` is
    /// never stored: it removes the row too.
    public func setParallelLimit(_ limit: Int?, sessionId: String) throws {
        try queue.sync {
            if let limit, ParallelLimit.isValid(limit) {
                try database.execute(
                    """
                    INSERT INTO session_parallel_limits (session_id, parallel_limit) VALUES (?, ?)
                    ON CONFLICT(session_id) DO UPDATE SET parallel_limit = excluded.parallel_limit
                    """,
                    [.text(sessionId), .int(Int64(limit))])
            } else {
                try database.execute("DELETE FROM session_parallel_limits WHERE session_id = ?", [.text(sessionId)])
            }
        }
    }

    /// The session's limit; nil when it has none, or the stored value is out of range.
    public func parallelLimit(sessionId: String) throws -> Int? {
        try queue.sync {
            try database.query(
                "SELECT parallel_limit FROM session_parallel_limits WHERE session_id = ?", [.text(sessionId)]
            ) { Int(exactly: $0.int(0)) }.first?.flatMap { ParallelLimit.isValid($0) ? $0 : nil }
        }
    }
}
