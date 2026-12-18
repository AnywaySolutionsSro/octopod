import CryptoKit
import Darwin
import Foundation
import MCProtocol
import Testing
@testable import MCHost

private extension HostEngine {
    func useServiceFixture(_ runner: any ProcessRunning) { serviceRunner = runner }
}

private actor FixtureDocker: ProcessRunning {
    enum Fault {
        case none, offline, duplicate, swapped, unsafe, wrongFolder, config, publicPort, network, peer, noListeners, noPorts
        case blankStart, malformedStart, zeroStart, networkFailure, unbound, tooManyPorts, oneOff
        case paddedStart, offsetStart, laterNanosecond, neverStarted
    }

    let path: String
    let container = String(repeating: "a", count: 64)
    var started = 0
    var running = false
    var busy = false
    var lost = false
    var effects = [[String]]()
    var calls = 0
    var fault = Fault.none
    var beforeInspection: (@Sendable () async throws -> Void)?
    var afterCommand: (@Sendable () async throws -> Void)?

    init(_ path: String) { self.path = path }
    func clients(_ busy: Bool) { self.busy = busy }
    func loseReply() { lost = true }
    func fail(_ fault: Fault) { self.fault = fault }
    func setRunning() { started += 1; running = true }
    func onInspect(_ block: @escaping @Sendable () async throws -> Void) { beforeInspection = block }
    func onCommand(_ block: @escaping @Sendable () async throws -> Void) { afterCommand = block }

    func run(_ executable: URL, _ args: [String], stdin: Data?) async throws -> ProcessResult {
        calls += 1
        func ok(_ text: String) -> ProcessResult {
            ProcessResult(status: 0, stdout: Data(text.utf8), stderr: Data("private diagnostics".utf8))
        }
        #expect(stdin == nil)
        if executable.path == "/usr/sbin/lsof" {
            #expect(args.contains("-iTCP:5432"))
            if fault == .noListeners { throw ProcessRunnerError.timedOut }
            return ok("p1\nf3\nn127.0.0.1:5432\nTST=LISTEN\n" + (busy ? "f4\nn127.0.0.1:5432->127.0.0.1:33333\nTST=ESTABLISHED\n" : ""))
        }
        #expect(executable.path == "/Applications/Docker.app/Contents/Resources/bin/docker")
        #expect(args.first == "--host")
        #expect(args[1].hasPrefix("unix://"))
        let command = Array(args.dropFirst(2))
        if command.first == "ps" {
            #expect(command.contains("label=com.docker.compose.project=sample"))
            #expect(command.contains("label=com.docker.compose.service=db"))
            switch fault {
            case .offline: return ProcessResult(status: 1, stdout: Data("secret".utf8), stderr: Data())
            case .duplicate: return ok(container + "\n" + container)
            case .swapped: return ok(String(repeating: "d", count: 64))
            default: return ok(container + "\n")
            }
        }
        if command.starts(with: ["network", "inspect"]) {
            switch fault {
            case .networkFailure: throw ProcessRunnerError.timedOut
            case .network: return ok("")
            case .peer: return ok(container + "\npeer")
            default: return ok(container + "\n")
            }
        }
        #expect(command.last == container)
        if command.starts(with: ["container", "inspect"]) {
            if let block = beforeInspection {
                beforeInspection = nil
                try await block()
            }
            #expect(!command.joined().contains(".Config.Env"))
            var row: [String: Any] = [
                "id": container, "folder": path, "files": path + "/compose.yaml",
                "name": "sample", "service": "db", "hash": String(repeating: "b", count: 64),
                "oneoff": "False", "status": running ? "running" : "exited", "health": running ? "healthy" : "",
                "started": "2026-01-01T00:00:0\(started)" + (running ? ".123456789Z" : "Z"), "unsafe": false, "volumes": 1,
                "ports": ["5432/tcp": [["HostIp": "127.0.0.1", "HostPort": "5432"]]],
                "network": running ? String(repeating: "c", count: 64) : "",
                "unexpected": "private environment"
            ]
            switch fault {
            case .unsafe: row["unsafe"] = true
            case .wrongFolder: row["folder"] = "/other"
            case .config: row["hash"] = String(repeating: "e", count: 64)
            case .publicPort: row["ports"] = ["5432/tcp": [["HostIp": "0.0.0.0", "HostPort": "5432"]]]
            case .noPorts: row["ports"] = [:] as [String: String]
            case .unbound: row["ports"] = NSNull()
            case .tooManyPorts:
                row["ports"] = Dictionary(uniqueKeysWithValues: (7000...7016).map {
                    ("\($0)/tcp", [["HostIp": "127.0.0.1", "HostPort": String($0)]])
                })
            case .oneOff: row["oneoff"] = "True"
            case .blankStart where running: row["started"] = ""
            case .malformedStart where running: row["started"] = "unknown"
            case .zeroStart where running: row["started"] = "0001-01-01T00:00:00Z"
            case .paddedStart where running:
                row["started"] = started == 1 ? "2026-01-01T00:00:01Z" : "2026-01-01T00:00:01.000000000Z"
            case .offsetStart where running: row["started"] = "2026-01-01T02:00:01+02:00"
            case .laterNanosecond where running: row["started"] = "2026-01-01T00:00:01.000000001Z"
            case .neverStarted where !running:
                row["status"] = "created"
                row["started"] = "0001-01-01T00:00:00Z"
            default: break
            }
            return ok(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
        }
        effects.append(command)
        if lost { throw ProcessRunnerError.timedOut }
        running = command.first != "stop"
        if running { started += 1 }
        if let block = afterCommand {
            afterCommand = nil
            try await block()
        }
        return ok(container)
    }
}

struct DevelopmentServiceTests {
    private func checkout(_ tree: SourceTree) throws -> StudioResource {
        let repo = try tree.folder("work/sample", git: true)
        try tree.file("work/sample/.git/HEAD")
        try tree.folder("work/sample/.git/objects")
        try tree.file("work/sample/compose.yaml")
        let scanner = InventoryScanner(home: tree.path)
        var scanned = scanner.scan(roots: [repo.path], previous: .init())
        let item = try #require(scanned.resources.first)
        try scanner.apply(.admit(item.id, provider: false), to: &scanned)
        return scanned.resources[0]
    }

    private func preview(_ host: EngineHarness, tree: SourceTree) async throws -> (FixtureDocker, ManagerState) {
        let project = try checkout(tree)
        let docker = FixtureDocker(project.path)
        await host.engine.useProjectHome(tree.path)
        await host.engine.useServiceFixture(docker)
        let journal = await host.engine.managerJournal
        let active = try journal.edit(expected: nil, event: "fixture", at: .now) {
            $0.mode = .active
            $0.inventory = StudioInventory()
            $0.inventory?.resources = [project]
        }
        let command = ServiceCommand.inspect(project: project.id, name: "sample", service: "db")
        return (docker, try await host.engine.updateService(command, revision: active.revision))
    }

    @Test(arguments: [false, true])
    func shutdownDuringInspectionPreventsEnrollmentAndDispatch(enrolled: Bool) async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let engine = host.engine
        let id = try #require(seen.services?.first?.id)
        let ready = enrolled ? try await engine.updateService(.enroll(id), revision: seen.revision) : seen
        let request = enrolled ? ServiceCommand.run(id, .start) : .enroll(id)
        await docker.onInspect { await engine.shutdownSessions() }
        await #expect(throws: ManagerIssue.stale) {
            try await engine.manage(.service(request), revision: ready.revision)
        }
        #expect(try await engine.managerJournal.read() == ready)
        #expect(await docker.effects.isEmpty)
    }

    @Test func shutdownRefusesAnOutstandingServiceCardBeforeCallingDocker() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let ready = try await host.engine.updateService(.enroll(id), revision: seen.revision)
        let start = "/service \(id.uuidString.prefix(8)) start"
        guard case .preview(_, let card) = await host.engine.handleTelegram(.chat(start)) else {
            Issue.record("Missing start preview")
            return
        }
        let calls = await docker.calls
        await host.engine.shutdownSessions()
        guard case .text(let reply) = await host.engine.handleTelegram(.confirm(card)) else {
            Issue.record("Missing refusal")
            return
        }
        #expect(reply == ManagerIssue.unavailable.rawValue)
        #expect(await docker.calls == calls)
        #expect(try await host.engine.managerJournal.read() == ready)
    }

    @Test func shutdownAfterServiceDispatchLeavesTheClaimForRefreshOnRestart() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let engine = host.engine
        let id = try #require(seen.services?.first?.id)
        let ready = try await engine.updateService(.enroll(id), revision: seen.revision)
        let calls = await docker.calls
        await docker.onCommand {
            let claim = try await engine.managerJournal.read()
            #expect(claim.services?.first?.receipt?.verified == false)
            await engine.shutdownSessions()
        }
        let pending = try await engine.updateService(.run(id, .start), revision: ready.revision)
        // Only ps, inspect and start. Do not launch another check during shutdown.
        #expect(await docker.calls == calls + 3)
        let receipt = try #require(pending.services?.first?.receipt)
        #expect(!receipt.verified)
        #expect(pending.services?.first?.problem == .uncertain)
        let restored = try EngineHarness(sharedStore: host.store)
        defer { restored.cleanup() }
        await restored.engine.useProjectHome(tree.path)
        await restored.engine.useServiceFixture(docker)
        await #expect(throws: ManagerIssue.invalid) {
            try await restored.engine.updateService(.run(id, .start), revision: pending.revision)
        }
        let checked = try await restored.engine.updateService(.refresh(id), revision: pending.revision)
        #expect(checked.services?.first?.receipt?.id == receipt.id)
        #expect(checked.services?.first?.receipt?.verified == true)
        #expect(checked.services?.first?.problem == nil)
        #expect(await docker.effects == [["start", docker.container]])
    }

    @Test func inspectionAlreadyUnderwayCanVerifyAnActionAfterRevocation() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let engine = host.engine
        let id = try #require(seen.services?.first?.id)
        let ready = try await engine.updateService(.enroll(id), revision: seen.revision)
        await docker.onCommand {
            await docker.onInspect {
                let claim = try await engine.managerJournal.read()
                _ = try await engine.manage(.policy(.services, .forbidden, project: nil), revision: claim.revision)
                await engine.shutdownSessions()
            }
        }
        let checked = try await engine.updateService(.run(id, .start), revision: ready.revision)
        #expect(checked.authority(.services) == .forbidden)
        #expect(checked.services?.first?.receipt?.verified == true)
        #expect(checked.services?.first?.problem == nil)
        #expect(try await engine.managerJournal.read() == checked)
        #expect(await docker.effects == [["start", docker.container]])
    }

    @Test(arguments: [false, true])
    func aDefinitionReplacedDuringInspectionCannotAuthorizeEnrollmentOrDispatch(enrolled: Bool) async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let state = enrolled ? try await host.engine.updateService(.enroll(id), revision: seen.revision) : seen
        let file = tree.root.appendingPathComponent("work/sample/compose.yaml")
        await docker.onInspect {
            // Even the same contents must not let a replacement file inherit approval.
            try Data("x".utf8).write(to: file, options: .atomic)
        }
        let request = enrolled ? ServiceCommand.run(id, .start) : .enroll(id)
        await #expect(throws: ManagerIssue.stale) {
            try await host.engine.updateService(request, revision: state.revision)
        }
        let current = try await host.engine.managerJournal.read()
        #expect(current.revision == state.revision)
        #expect(current.services?.first?.enrolled == enrolled)
        #expect(await docker.effects.isEmpty)
    }

    @Test(arguments: [FixtureDocker.Fault.blankStart, .malformedStart, .zeroStart])
    private func anInvalidStartTimeCannotVerifyAReceipt(_ fault: FixtureDocker.Fault) async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let enrolled = try await host.engine.updateService(.enroll(id), revision: seen.revision)
        await docker.fail(fault)
        let state = try await host.engine.updateService(.run(id, .start), revision: enrolled.revision)
        let service = try #require(state.services?.first)
        #expect(service.receipt?.verified == false)
        #expect(service.problem == .uncertain)
        #expect(service.summary.contains("Start · unconfirmed"))
        #expect(!service.permits(.stop))
        await #expect(throws: ManagerIssue.restricted) {
            try await host.engine.updateService(.forget(id), revision: state.revision)
        }
        await docker.fail(.none)
        let reconciled = try await host.engine.updateService(.refresh(id), revision: state.revision)
        #expect(reconciled.services?.first?.receipt?.verified == true)
        #expect(await docker.effects == [["start", docker.container]])
    }

    @Test func paddingAStartTimeDoesNotProveARestart() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let enrolled = try await host.engine.updateService(.enroll(id), revision: seen.revision)
        await docker.fail(.paddedStart)
        let running = try await host.engine.updateService(.run(id, .start), revision: enrolled.revision)
        let result = try await host.engine.updateService(.run(id, .restart), revision: running.revision)
        let pending = try #require(result.services?.first)
        #expect(pending.started == running.services?.first?.started)
        #expect(pending.receipt?.verified == false)
        #expect(pending.problem == .uncertain)
        await docker.fail(.offsetStart)
        let offset = try await host.engine.updateService(.refresh(id), revision: result.revision)
        #expect(offset.services?.first?.problem == .unsupported)
        #expect(offset.services?.first?.receipt?.verified == false)
        await docker.fail(.laterNanosecond)
        let verified = try await host.engine.updateService(.refresh(id), revision: offset.revision)
        #expect(verified.services?.first?.receipt?.verified == true)
        #expect(await docker.effects.count == 2)
    }

    @Test(arguments: ["2026-01-01T00:00:01Z", "2026-01-01T00:00:01.000000000Z", "2026-01-01T02:00:01+02:00"])
    func legacyRestartNeedsAMatchingBaselineBeforeReconciliation(_ stamp: String) async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let oldHash = SHA256.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
        let token = UUID()
        let journal = await host.engine.managerJournal
        let legacy = try journal.edit(expected: seen.revision, event: "fixture", at: .now) { state in
            state.services?[0].enrolled = true
            state.services?[0].status = .running
            state.services?[0].started = oldHash
            state.services?[0].problem = .uncertain
            state.services?[0].receipt = .init(id: token, action: .restart, previousStart: oldHash)
        }
        await docker.fail(.paddedStart)
        await docker.setRunning()
        let checked = try await host.engine.updateService(.refresh(id), revision: legacy.revision)
        let service = try #require(checked.services?.first)
        #expect(service.receipt?.id == token)
        #expect(service.receipt?.verified == false)
        #expect(service.problem == .uncertain)
        let wire = try LineCodec.encode(ServerMessage.managerState(checked))
        guard case .managerState(let decoded) = try LineCodec.decode(ServerMessage.self, from: wire) else {
            Issue.record("Expected a Manager state snapshot")
            return
        }
        #expect(decoded.services?.first == service)
        #expect(!String(decoding: wire, as: UTF8.self).contains(stamp))
        await docker.fail(.laterNanosecond)
        let later = try await host.engine.updateService(.refresh(id), revision: checked.revision)
        #expect(later.services?.first?.receipt?.verified == stamp.hasSuffix("Z"))
        #expect(await docker.effects.isEmpty)
    }

    @Test func inspectionRejectsUntrustedOrAmbiguousMetadata() async throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let item = try checkout(tree)
        let docker = FixtureDocker(item.path)
        let adapter = ComposeAdapter(runner: docker, scanner: InventoryScanner(home: tree.path))
        let draft = DevelopmentService(project: item.id, name: "sample", service: "db")
        let first = await adapter.observe(draft, project: item, at: .now)
        #expect(first.canEnroll)
        #expect(!first.observedEffect)
        await docker.fail(.neverStarted)
        let created = await adapter.observe(draft, project: item, at: .now)
        #expect(created.canEnroll && created.status == .created)
        let cases: [(FixtureDocker.Fault, DevelopmentService.Problem)] = [
            (.offline, .unavailable), (.duplicate, .ambiguous), (.swapped, .changed),
            (.unsafe, .unsupported), (.wrongFolder, .changed), (.config, .changed), (.publicPort, .unsupported),
            (.network, .unknownClients), (.peer, .clients), (.noListeners, .unknownClients),
            (.networkFailure, .unknownClients), (.tooManyPorts, .unsupported), (.oneOff, .unsupported)
        ]
        await docker.setRunning()
        for (fault, problem) in cases {
            await docker.fail(fault)
            let checked = await adapter.observe(first, project: item, at: .now)
            #expect(checked.problem == problem)
            #expect(!checked.canEnroll)
            #expect(checked.summary.hasSuffix(problem.message))
            let wire = String(decoding: try JSONEncoder().encode(checked), as: UTF8.self)
            #expect(!wire.contains("private diagnostics"))
            #expect(!wire.contains("private environment"))
            #expect(!wire.contains("secret"))
        }
        await docker.fail(.noPorts)
        let isolated = await adapter.observe(draft, project: item, at: .now)
        #expect(isolated.summary.contains("Local TCP none"))
        #expect(isolated.canEnroll)
        await docker.fail(.unbound)
        let unbound = await adapter.observe(draft, project: item, at: .now)
        #expect(unbound.canEnroll)
        #expect(unbound.target?.ports == [])
        let file = tree.root.appendingPathComponent("work/sample/compose.yaml")
        try FileManager.default.moveItem(at: file, to: tree.root.appendingPathComponent("other"))
        try tree.link("work/sample/compose.yaml", to: tree.path + "/other")
        let swapped = await adapter.observe(first, project: item, at: .now)
        #expect(swapped.problem == .changed)
        #expect(await docker.effects.isEmpty)
    }

    @Test func unreadableAndPartialDefinitionsCannotBeInspected() async throws {
        let tree = try SourceTree()
        defer { tree.cleanup() }
        let item = try checkout(tree)
        let docker = FixtureDocker(item.path)
        let draft = DevelopmentService(project: item.id, name: "sample", service: "db")
        var scanner = InventoryScanner(home: tree.path)
        let file = item.path + "/compose.yaml"
        try #require(chmod(file, 0o200) == 0)
        #expect(throws: DevelopmentService.Problem.changed) { try scanner.composeDefinition(item) }
        try #require(chmod(file, 0o600) == 0)
        try Data(count: 262145).write(to: URL(fileURLWithPath: file))
        #expect(throws: DevelopmentService.Problem.changed) { try scanner.composeDefinition(item) }
        try Data(count: 262144).write(to: URL(fileURLWithPath: file))
        #expect(try scanner.composeDefinition(item).file == "compose.yaml")
        scanner.read = { handle, _ in try handle.read(upToCount: 1) }
        #expect(throws: DevelopmentService.Problem.changed) { try scanner.composeDefinition(item) }
        scanner.read = { _, _ in throw CocoaError(.fileReadUnknown) }
        let adapter = ComposeAdapter(runner: docker, scanner: scanner)
        let checked = await adapter.observe(draft, project: item, at: .now)
        #expect(checked.problem == .unavailable)
        #expect(checked.target == nil)
        #expect(checked.summary.hasSuffix("Check Docker Desktop and its local socket, then refresh."))
        #expect(await docker.effects.isEmpty)
    }

    @Test func theServiceRunnerCannotInheritDockerSettings() async throws {
        let host = try EngineHarness()
        defer { host.cleanup() }
        await host.engine.configureDevelopmentServices()
        let runner = try #require(await host.engine.serviceRunner as? CheckProcessRunner)
        #expect(runner.directory.path == HostEngine.noHome)
        #expect(runner.environment == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": HostEngine.noHome,
                                       "DOCKER_CONFIG": HostEngine.noHome])
        #expect(runner.outputLimit == 64 * 1024)
        #expect(runner.timeout == .seconds(20))
    }

    @Test func anUnverifiedServiceKeepsTheOriginalCheckoutIdentity() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let project = try #require(seen.inventory?.resources.first)
        let id = try #require(seen.services?.first?.id)
        let enrolled = try await host.engine.updateService(.enroll(id), revision: seen.revision)
        await docker.loseReply()
        let pending = try await host.engine.updateService(.run(id, .start), revision: enrolled.revision)
        #expect(pending.services?.first?.receipt?.verified == false)
        await #expect(throws: ManagerIssue.uncertainService) {
            _ = try await host.engine.updateInventory(.forget(project.id), revision: pending.revision)
        }
        let fileManager = FileManager.default
        let saved = tree.root.appendingPathComponent("saved").path
        try fileManager.moveItem(atPath: project.path, toPath: saved)
        let replacement = try checkout(tree)
        #expect(replacement.identity != project.identity)
        let scan = InventoryCommand.scanFolder(project.path)
        let blocked = try await host.engine.updateInventory(scan, revision: pending.revision)
        #expect(blocked.inventory?.resources.first?.id == project.id)
        #expect(blocked.inventory?.resources.first?.status == .unavailable)
        #expect(blocked.inventory?.resources.first?.provider == false)
        #expect(blocked.services?.first?.receipt == pending.services?.first?.receipt)
        let excluded = try await host.engine.updateInventory(.exclude(project.id), revision: blocked.revision)
        #expect(excluded.inventory?.resources.first?.status == .excluded)
        try fileManager.moveItem(atPath: project.path, toPath: tree.root.appendingPathComponent("other").path)
        try fileManager.moveItem(atPath: saved, toPath: project.path)
        let back = try await host.engine.updateInventory(.include(project.id), revision: excluded.revision)
        let restored = try await host.engine.updateInventory(.admit(project.id, provider: false), revision: back.revision)
        await docker.setRunning()
        let reconciled = try await host.engine.updateService(.refresh(id), revision: restored.revision)
        #expect(reconciled.services?.first?.receipt?.verified == true)
        let forgotten = try await host.engine.updateInventory(.forget(project.id), revision: reconciled.revision)
        #expect(forgotten.inventory?.resources.isEmpty == true)
    }

    @Test func uncertainReceiptBlocksRetriesUntilReconciled() async throws {
        let h = try EngineHarness()
        let tree = try SourceTree()
        defer { h.cleanup(); tree.cleanup() }
        let item = try checkout(tree)
        let docker = FixtureDocker(item.path)
        await h.engine.useProjectHome(tree.path)
        await h.engine.useServiceFixture(docker)
        let journal = await h.engine.managerJournal
        let active = try journal.edit(expected: nil, event: "fixture", at: .now) {
            $0.mode = .active
            $0.inventory = StudioInventory()
            $0.inventory?.resources = [item]
        }
        let inspect = ManagerCommand.service(.inspect(project: item.id, name: "sample", service: "db"))
        let seen = try await h.engine.manage(inspect, revision: active.revision)
        let id = try #require(seen.services?.first?.id)
        let enrollment = try await h.engine.manage(.service(.enroll(id)), revision: seen.revision)
        let start = ManagerCommand.service(.run(id, .start))
        await docker.loseReply()
        let lost = try await h.engine.manage(start, revision: enrollment.revision)
        #expect(lost.services?.first?.problem == .uncertain)
        #expect(lost.services?.first?.receipt?.verified == false)
        let pending = try await h.engine.manage(.service(.refresh(id)), revision: lost.revision)
        #expect(pending.services?.first?.problem == .uncertain)
        await #expect(throws: ManagerIssue.invalid) { _ = try await h.engine.manage(start, revision: pending.revision) }
        await docker.setRunning()
        let reconciled = try await h.engine.manage(.service(.refresh(id)), revision: pending.revision)
        #expect(reconciled.services?.first?.receipt?.verified == true)
        let current = try #require(reconciled.services?.first)
        #expect(current.permits(.stop) && !current.permits(.start))
        #expect(current.confirmation(.stop).contains("interrupts"))
        #expect(current.confirmation(.start).contains("code"))
        await docker.setRunning()
        let stale = try await h.engine.manage(.service(.run(id, .stop)), revision: reconciled.revision)
        #expect(stale.services?.first?.problem == .stale)
        let ready = try await h.engine.manage(.service(.refresh(id)), revision: stale.revision)
        await docker.onInspect {
            _ = try journal.edit(expected: ready.revision, event: "deny", at: .now) {
                $0.rules["services"] = .forbidden
            }
        }
        await #expect(throws: ManagerIssue.stale) {
            _ = try await h.engine.manage(.service(.run(id, .stop)), revision: ready.revision)
        }
        let denied = try journal.read()
        await #expect(throws: ManagerIssue.restricted) {
            _ = try await h.engine.manage(.service(.run(id, .stop)), revision: denied.revision)
        }
        #expect(await docker.effects.count == 1)
        let forgotten = try await h.engine.manage(.service(.forget(id)), revision: denied.revision)
        #expect(forgotten.services?.isEmpty == true)
    }

    @Test func namesAndListenerEvidenceFailClosed() throws {
        for text in ["", "-all", "a;rm", "a/b", "a.b", "bad\nname", String(repeating: "a", count: 49)] {
            #expect(!ComposeAdapter.validName(text))
        }
        #expect(ComposeAdapter.validName("my_db-123"))
        #expect(throws: DevelopmentService.Problem.unknownClients) { try ComposeAdapter.verifyListeners("", ports: [80]) }
        #expect(throws: DevelopmentService.Problem.clients) {
            try ComposeAdapter.verifyListeners("f4\nn127.0.0.1:80\nTST=ESTABLISHED", ports: [80])
        }
    }

    @Test func malformedOrUnreviewedCommandsNeverReachDocker() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let item = try #require(seen.services?.first)
        let journal = await host.engine.managerJournal
        let inspect = ServiceCommand.inspect(project: item.project, name: item.name, service: item.service)
        await #expect(throws: ManagerIssue.invalid) {
            try await host.engine.updateService(inspect, revision: seen.revision)
        }
        await #expect(throws: ManagerIssue.stale) {
            try await host.engine.updateService(.refresh(UUID()), revision: seen.revision)
        }
        let enrolled = try await host.engine.updateService(.enroll(item.id), revision: seen.revision)
        await #expect(throws: ManagerIssue.invalid) {
            try await host.engine.updateService(.enroll(item.id), revision: enrolled.revision)
        }
        let paused = try await host.engine.manage(.pause, revision: enrolled.revision)
        await #expect(throws: ManagerIssue.unavailable) {
            try await host.engine.updateService(.refresh(item.id), revision: paused.revision)
        }
        let full = try journal.edit(expected: paused.revision, event: "fixture", at: .now) { state in
            state.mode = .active
            state.services = (0..<16).map { DevelopmentService(project: item.project, name: "demo", service: "db-\($0)") }
        }
        await #expect(throws: ManagerIssue.full) {
            try await host.engine.updateService(inspect, revision: full.revision)
        }
        #expect(try journal.read().revision == full.revision)
        let adapter = ComposeAdapter(runner: docker, scanner: InventoryScanner(home: tree.path))
        let pinned = try #require(item.target)
        let abbreviated = DevelopmentService.Target(container: String(pinned.container.prefix(12)), file: pinned.file,
            definition: pinned.definition, configHash: pinned.configHash, ports: pinned.ports, volumes: pinned.volumes)
        await #expect(throws: DevelopmentService.Problem.changed) {
            try await adapter.execute(.start, target: abbreviated)
        }
        #expect(await docker.effects.isEmpty)
    }

    @Test func aMissingJournalEntryCannotClaimAnOperationEvenWithTheOriginalRevision() async throws {
        let host = try EngineHarness()
        let tree = try SourceTree()
        defer { host.cleanup(); tree.cleanup() }
        let (docker, seen) = try await preview(host, tree: tree)
        let id = try #require(seen.services?.first?.id)
        let enrolled = try await host.engine.updateService(.enroll(id), revision: seen.revision)
        let journal = await host.engine.managerJournal
        await docker.onInspect {
            // Simulate damage to the in-memory journal while metadata is in flight.
            var damaged = try journal.read()
            damaged.services = nil
            let body = String(decoding: try JSONEncoder().encode(damaged), as: UTF8.self)
            try journal.store.withDatabase { try $0.execute("UPDATE manager_state SET body=?", [.text(body)]) }
        }
        await #expect(throws: ManagerIssue.stale) {
            try await host.engine.updateService(.run(id, .start), revision: enrolled.revision)
        }
        #expect(try journal.read().services == nil)
        #expect(await docker.effects.isEmpty)
    }

    @Test func telegramPreviewsAreScopedToOneServiceAndRevision() async throws {
        let h = try EngineHarness()
        let tree = try SourceTree()
        defer { h.cleanup(); tree.cleanup() }
        let item = try checkout(tree)
        let docker = FixtureDocker(item.path)
        await h.engine.useProjectHome(tree.path)
        await h.engine.useServiceFixture(docker)
        let journal = await h.engine.managerJournal
        try journal.edit(expected: nil, event: "fixture", at: .now) {
            $0.mode = .active
            $0.inventory = StudioInventory()
            $0.inventory?.resources = [item]
        }
        let inspect = "/inspectservice \(item.id.uuidString.prefix(8)) sample db"
        guard case .preview(_, let read) = await h.engine.handleTelegram(.chat(inspect)) else {
            Issue.record("Missing inspect preview")
            return
        }
        #expect(try journal.read().services == nil)
        _ = await h.engine.handleTelegram(.confirm(read))
        let row = try #require(try journal.read().services?.first)
        let prefix = "/service \(row.id.uuidString.prefix(8)) "
        guard case .preview(let enrollment, let enroll) = await h.engine.handleTelegram(.chat(prefix + "enroll")) else {
            Issue.record("Missing enrollment preview")
            return
        }
        #expect(enrollment.contains("compose.yaml"))
        _ = await h.engine.handleTelegram(.confirm(enroll))
        guard case .preview(let summary, let start) = await h.engine.handleTelegram(.chat(prefix + "start")) else {
            Issue.record("Missing start preview")
            return
        }
        #expect(summary.contains("sample / db"))
        #expect(await docker.effects.isEmpty)
        _ = await h.engine.handleTelegram(.confirm(start))
        _ = await h.engine.handleTelegram(.confirm(start))
        #expect(await docker.effects.count == 1)
        #expect(try journal.read().services?.first?.receipt?.verified == true)
    }

    @Test func ownerBindsOneExistingContainerAndCanRevokeIt() async throws {
        let h = try EngineHarness()
        let tree = try SourceTree()
        defer { h.cleanup(); tree.cleanup() }
        let repo = try tree.folder("work/sample", git: true)
        try tree.file("work/sample/.git/HEAD")
        try tree.folder("work/sample/.git/objects")
        try tree.file("work/sample/compose.yaml")
        let docker = FixtureDocker(repo.path)
        await h.engine.useProjectHome(tree.path)
        await h.engine.useServiceFixture(docker)
        let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
        #expect(active.authority(.services) == .ask)
        let scan = try await h.engine.manage(.inventory(.scanFolder(repo.path)), revision: active.revision)
        let item = try #require(scan.inventory?.resources.first)
        let inspect = ManagerCommand.service(.inspect(project: item.id, name: "sample", service: "db"))
        await #expect(throws: ManagerIssue.restricted) {
            _ = try await h.engine.manage(inspect, revision: scan.revision)
        }
        let managed = try await h.engine.manage(.inventory(.admit(item.id, provider: false)), revision: scan.revision)
        let seen = try await h.engine.manage(inspect, revision: managed.revision)
        let preview = try #require(seen.services?.first)
        #expect(!preview.enrolled)
        let start = ManagerCommand.service(.run(preview.id, .start))
        await #expect(throws: ManagerIssue.invalid) { _ = try await h.engine.manage(start, revision: seen.revision) }
        let approved = try await h.engine.manage(.service(.enroll(preview.id)), revision: seen.revision)
        #expect(approved.services?.first?.enrolled == true)
        let running = try await h.engine.manage(start, revision: approved.revision)
        await #expect(throws: ManagerIssue.stale) { _ = try await h.engine.manage(start, revision: approved.revision) }
        #expect(running.services?.first?.summary.contains("healthy") == true)
        #expect(!String(decoding: try JSONEncoder().encode(running), as: UTF8.self).contains("private diagnostics"))
        await docker.clients(true)
        let stop = ManagerCommand.service(.run(preview.id, .stop))
        let blocked = try await h.engine.manage(stop, revision: running.revision)
        #expect(blocked.services?.first?.summary.contains("clients") == true)
        #expect(await docker.effects.count == 1)
        await docker.clients(false)
        let ready = try await h.engine.manage(.service(.refresh(preview.id)), revision: blocked.revision)
        let restarted = try await h.engine.manage(.service(.run(preview.id, .restart)), revision: ready.revision)
        let stopped = try await h.engine.manage(stop, revision: restarted.revision)
        #expect(await docker.effects == [
            ["start", docker.container], ["restart", "--timeout=-1", docker.container], ["stop", "--timeout=-1", docker.container]
        ])
        try Data("changed".utf8).write(to: repo.appendingPathComponent("compose.yaml"))
        let changed = try await h.engine.manage(start, revision: stopped.revision)
        #expect(changed.services?.first?.summary.contains("changed") == true)
        #expect(await docker.effects.count == 3)
        let excluded = try await h.engine.manage(.inventory(.exclude(item.id)), revision: changed.revision)
        #expect(excluded.services?.isEmpty == true)
    }
}
