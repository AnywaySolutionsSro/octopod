import Foundation
import MCProtocol

extension ToolCall {
    func observedIn(_ directory: String?) -> ToolCall {
        guard HostEngine.isManagerTest(self) else { return self }
        var call = self
        // An invalid transition is distinct from an output-only row.
        call.foregroundDirectory = directory.flatMap { $0.hasPrefix("/") && $0.utf8.count <= 4096 ? $0 : nil } ?? ""
        return call
    }
}

extension HostEngine {
    func rememberReplayedTest(_ item: TimelineItem, worker: String) {
        guard case .toolCall(let call) = item.kind, Self.isManagerTest(call) else { return }
        var tests: ReplayGate.TestReplay
        if let previous = drive.gate.tests[worker] {
            tests = previous
            tests.last = item
        } else {
            let job = try? managerJournal.read().jobs.first { $0.worker == worker && $0.evidenceAfter != nil }
            tests = ReplayGate.TestReplay(last: item, recordedTool: try? job.flatMap(managerJournal.recordedTestTool))
        }
        if tests.recordedTool?.utf8.elementsEqual(call.toolUseId.utf8) == true { tests.sawRecordedTool = true }
        drive.gate.tests[worker] = tests
    }

    /// A replay can disprove a recorded test, but never start or finish one.
    /// Earlier failures may precede the very run the live host verified.
    func reconcileManagerTests(_ history: [TimelineItem], worker: String, replay: ReplayGate.TestReplay? = nil) {
        let latest = replay.map { [$0.last] } ?? history
        for item in latest.reversed() {
            guard case .toolCall(let call) = item.kind, Self.isManagerTest(call) else { continue }
            do {
                guard let job = try managerJournal.read().jobs.first(where: { $0.worker == worker }) else { return }
                // Codex dates an entire historical turn to its first whole second.
                // Once the recorded test appears, order resolves a tied or earlier timestamp.
                if let boundary = job.evidenceAfter, item.at <= boundary {
                    guard let id = try managerJournal.recordedTestTool(job),
                          (replay?.sawRecordedTool == true && replay?.recordedTool == id) || history.contains(where: {
                              guard case .toolCall(let past) = $0.kind else { return false }
                              return past.toolUseId.utf8.elementsEqual(id.utf8) && Self.isManagerTest(past)
                          }) else { return }
                }
                try managerJournal.clearTestEvidence(job, keeping: Self.successfulManagerTest(call) ? call : nil)
            } catch {
                invalidateUnboundTest(call, worker: worker)
            }
            return
        }
    }

    /// Damaged Manager JSON must not let a previous pass survive a conflicting
    /// test. The worker's registry path is independent of the assignment body.
    private func invalidateUnboundTest(_ call: ToolCall, worker: String) {
        log("manager: could not establish the tested revision")
        guard let checkout = git.registry.record(for: worker)?.path else { return }
        try? managerJournal.invalidateTest(checkout: checkout, unlessMatching: Self.successfulManagerTest(call) ? call : nil)
    }

    static func successfulManagerTest(_ call: ToolCall) -> Bool {
        call.summaryIsWhole == true && call.userModified != true && call.status == .succeeded &&
            !testCommand(call).hasPrefix("make test ")
    }

    /// Called only from the live event stream. A restored history or a claim in a
    /// worker's message cannot manufacture the start or end of a test run.
    func observeManagerTest(_ item: TimelineItem, worker: String) async {
        guard case .toolCall(let call) = item.kind, Self.isManagerTest(call) else { return }
        do {
            if call.status == .running && call.foregroundDirectory == nil { return }
            let state = try managerJournal.read()
            guard let job = state.jobs.first(where: { $0.worker == worker &&
                [.running, .dispatching, .review, .ownerHold].contains($0.phase) }) else { return }
            // A later test invalidates the previous result even while paused or
            // in review. Only an eligible implementation can earn a new receipt.
            try managerJournal.clearTestEvidence(job, keeping: call.status == .succeeded ? call : nil)
            guard call.status != .failed, state.mode == .active, state.owners[worker] == .managed,
                  job.reviewer == nil, [.running, .dispatching].contains(job.phase),
                  job.evidenceAfter.map({ item.at > $0 }) ?? true,
                  let tree = assignmentTree(job), let directory = call.foregroundDirectory,
                  directory.utf8.elementsEqual(tree.path.utf8),
                  call.summaryIsWhole == true, call.userModified != true,
                  !call.toolUseId.isEmpty, call.toolUseId.utf8.count <= 256, !PhoneScope.looksSecret(Self.testCommand(call)),
                  !Self.testCommand(call).hasPrefix("make test ") else { return }
            let sha = try await git.head(of: tree.path)
            guard sha != tree.base, case .success(let status) = await git.status(in: tree.path),
                  status.rawBranch == tree.branch, status.changedFiles == 0,
                  let prefix = status.headSha, sha.hasPrefix(prefix),
                  try await git.head(of: tree.path) == sha,
                  assignmentTree(job) == tree,
                  let fresh = try? managerJournal.read(), fresh.mode == .active,
                  fresh.owners[worker] == .managed, fresh.jobs.contains(where: {
                      $0.id == job.id && $0.attempt == job.attempt && $0.worker == worker && $0.reviewer == nil &&
                          [.running, .dispatching].contains($0.phase)
                  }) else { return }
            try managerJournal.observeTest(job, checkout: tree.path, commit: sha, call: call)
        } catch {
            invalidateUnboundTest(call, worker: worker)
        }
    }

    static let directoryProbe = "/bin/pwd -P && "

    static func testCommand(_ call: ToolCall) -> String {
        guard call.name == "Bash", call.summary.hasPrefix(directoryProbe) else { return call.summary }
        return String(call.summary.dropFirst(directoryProbe.count))
    }

    static func isManagerTest(_ call: ToolCall) -> Bool {
        guard call.parentToolUseId == nil, ["Bash", "Shell"].contains(call.name) else { return false }
        let command = testCommand(call)
        return PhoneScope.isTestRun(command) || command == "scripts/check.sh"
    }
}

extension ManagerJournal {
    private func testTable(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS manager_test_runs (
                job TEXT PRIMARY KEY, attempt INTEGER NOT NULL, checkout TEXT NOT NULL, sha TEXT NOT NULL,
                tool TEXT NOT NULL, command TEXT NOT NULL, passed INTEGER NOT NULL
            ) STRICT
            """)
    }

    fileprivate func recordedTestTool(_ job: ManagerAssignment) throws -> String? {
        try store.withDatabase { db in
            try testTable(db)
            return try db.query("SELECT tool FROM manager_test_runs WHERE job=? AND attempt=?",
                                [.text(job.id.uuidString), .int(Int64(job.attempt))]) { try $0.text(0) }.first
        }
    }

    func clearTestEvidence(_ job: ManagerAssignment, keeping completion: ToolCall? = nil) throws {
        try store.withDatabase { try clearTestEvidence(job, keeping: completion, in: $0) }
    }

    /// Deferred owner interventions are recovered inside the store queue.
    func clearTestEvidence(_ job: ManagerAssignment, keeping completion: ToolCall? = nil, in db: SQLiteDatabase) throws {
        try testTable(db)
        if let completion {
            try db.execute("DELETE FROM manager_test_runs WHERE job=? AND (tool<>? OR command<>?)",
                           [.text(job.id.uuidString), .text(completion.toolUseId), .text(completion.summary)])
        } else {
            try db.execute("DELETE FROM manager_test_runs WHERE job=?", [.text(job.id.uuidString)])
        }
    }

    func invalidateTest(checkout: String, unlessMatching call: ToolCall?) throws {
        try store.withDatabase { db in
            try testTable(db)
            try db.execute("""
                DELETE FROM manager_test_runs
                WHERE checkout=? AND (tool IS NOT ? OR command IS NOT ?)
                """, [.text(checkout), call.map { .text($0.toolUseId) } ?? .null, call.map { .text($0.summary) } ?? .null])
        }
    }

    func observeTest(_ job: ManagerAssignment, checkout: String, commit: String, call: ToolCall) throws {
        try store.withDatabase { db in
            try testTable(db)
            let values: [SQLValue] = [.text(job.id.uuidString), .int(Int64(job.attempt)), .text(checkout),
                                       .text(commit), .text(call.toolUseId), .text(call.summary)]
            if call.status == .running {
                try db.execute("INSERT OR REPLACE INTO manager_test_runs VALUES (?, ?, ?, ?, ?, ?, 0)", values)
            } else if call.status == .succeeded {
                try db.execute("""
                    UPDATE manager_test_runs SET passed=1
                    WHERE job=? AND attempt=? AND checkout=? AND sha=? AND tool=? AND command=?
                    """, values)
            }
        }
    }

    /// There is one live result per job. A cold worker has no cached tool to compare.
    func hasTestEvidence(_ job: ManagerAssignment, checkout: String, commit: String, tool: String?,
                         command: String? = nil) throws -> Bool {
        try store.withDatabase { db in
            try testTable(db)
            let rows = try db.query("""
                SELECT tool, command FROM manager_test_runs
                WHERE job=? AND attempt=? AND checkout=? AND sha=? AND passed=1 AND tool<>''
                """, [.text(job.id.uuidString), .int(Int64(job.attempt)), .text(checkout), .text(commit)]) {
                    (tool: try $0.text(0), command: try $0.text(1))
                }
            guard let latest = rows.first else { return false }
            return (tool.map { latest.tool.utf8.elementsEqual($0.utf8) } ?? true) &&
                (command.map { latest.command.utf8.elementsEqual($0.utf8) } ?? true)
        }
    }
}
