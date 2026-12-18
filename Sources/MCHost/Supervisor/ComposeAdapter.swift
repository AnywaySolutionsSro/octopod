import CryptoKit
import Foundation
import MCProtocol

/// Operate only a container that Compose has already created. No Compose parser,
/// interpolation, env file, build, dependency start or project code runs during discovery.
struct ComposeAdapter: Sendable {
    typealias Problem = DevelopmentService.Problem
    let runner: any ProcessRunning
    let scanner: InventoryScanner

    private struct Container: Decodable {
        let id, folder, files, name, service, hash, oneoff, started, network: String
        let status: DevelopmentService.Status
        let health: DevelopmentService.Health
        let unsafe: Bool
        let volumes: Int
        let ports: [String: [Binding]]?
        struct Binding: Decodable { let HostIp, HostPort: String }
    }

    /// Keep env, health logs, arbitrary labels, commands and mount paths out of stdout.
    private static let format = #"""
    {"id":{{json .Id}},
    "folder":{{json (index .Config.Labels "com.docker.compose.project.working_dir")}},
    "files":{{json (index .Config.Labels "com.docker.compose.project.config_files")}},
    "name":{{json (index .Config.Labels "com.docker.compose.project")}},
    "service":{{json (index .Config.Labels "com.docker.compose.service")}},
    "hash":{{json (index .Config.Labels "com.docker.compose.config-hash")}},
    "oneoff":{{json (index .Config.Labels "com.docker.compose.oneoff")}},
    "status":{{json .State.Status}},"health":{{with index .State "Health"}}{{json .Status}}{{else}}""{{end}},
    "started":{{json .State.StartedAt}},"volumes":{{len .Mounts}},
    "ports":{{json .HostConfig.PortBindings}},
    "network":"{{range .NetworkSettings.Networks}}{{.NetworkID}}{{end}}",
    "unsafe":{{$bad := false}}{{range .Mounts}}{{if ne .Type "volume"}}{{$bad = true}}{{end}}{{end}}
    {{if or $bad .HostConfig.AutoRemove .HostConfig.Privileged .HostConfig.Devices .HostConfig.CapAdd .HostConfig.PublishAllPorts
    (and (index .Config "StopSignal") (ne .Config.StopSignal "SIGTERM") (ne .Config.StopSignal "SIGINT"))
    (eq .HostConfig.PidMode "host") (eq .HostConfig.IpcMode "host")
    (ne .HostConfig.NetworkMode (printf "%s_default" (index .Config.Labels "com.docker.compose.project")))
    (ne (len .NetworkSettings.Networks) 1)}}true{{else}}false{{end}}}
    """#

    static func validName(_ value: String) -> Bool {
        guard (1...48).contains(value.utf8.count), !SupervisorNotesStore.looksSecret(value) else { return false }
        return value.wholeMatch(of: /[a-z0-9][a-z0-9_-]*/) != nil
    }

    private func docker(_ arguments: [String]) async throws -> Data {
        let home = scanner.home
        guard home.hasPrefix("/"), home != HostEngine.noHome,
              let result = try? await runner.run(
                URL(fileURLWithPath: "/Applications/Docker.app/Contents/Resources/bin/docker"),
                ["--host", "unix://" + home + "/.docker/run/docker.sock"] + arguments, stdin: nil),
              result.status == 0 else { throw Problem.unavailable }
        return result.stdout
    }

    func execute(_ operation: ServiceOperation, target: DevelopmentService.Target) async throws {
        guard Self.hexID(target.container) else { throw Problem.changed }
        // Never allow Docker to escalate a graceful stop to a forced kill.
        let timeout = operation == .start ? [] : ["--timeout=-1"]
        _ = try await docker([operation.rawValue] + timeout + [target.container])
    }

    private static func hexID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func observe(_ service: DevelopmentService, project: StudioResource, at date: Date) async -> DevelopmentService {
        var result = service
        result.checked = date
        result.status = nil
        result.health = nil
        result.started = nil
        result.problem = nil
        do {
            let file = try scanner.composeDefinition(project)
            if let target = service.target, target.definition != file.fingerprint { throw Problem.changed }
            let ids = try await docker(["ps", "--all", "--quiet", "--no-trunc",
                "--filter", "label=com.docker.compose.project=" + service.name,
                "--filter", "label=com.docker.compose.service=" + service.service])
            let id = String(decoding: ids, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.hexID(id) else { throw Problem.ambiguous }
            if let target = service.target, target.container != id { throw Problem.changed }
            let data = try await docker(["container", "inspect", "--format", Self.format, id])
            guard let row = try? JSONDecoder().decode(Container.self, from: data), !row.unsafe,
                  row.oneoff.lowercased() == "false", Self.hexID(row.hash), (0...128).contains(row.volumes)
            else { throw Problem.unsupported }
            guard row.id == id, row.name == service.name, row.service == service.service,
                  row.folder == project.path, row.files == project.path + "/" + file.file else { throw Problem.changed }
            let ports = try Self.publishedPorts(row)
            let target = DevelopmentService.Target(container: id, file: file.file, definition: file.fingerprint,
                                                   configHash: row.hash, ports: ports, volumes: row.volumes)
            if let expected = service.target, expected != target { throw Problem.changed }
            result.started = try Self.startFingerprint(row, receipt: &result.receipt)
            result.target = target
            result.status = row.status
            result.health = row.health
            if row.status == .running { try await checkClients(row, ports: ports) }
        } catch {
            result.problem = error as? Problem ?? .unavailable
        }
        return result
    }

    /// Validate seconds separately so converting to Date cannot round away nanoseconds.
    private static func startFingerprint(_ row: Container, receipt: inout DevelopmentService.Receipt?) throws -> String {
        let format = Date.ISO8601FormatStyle()
        guard let match = row.started.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\.([0-9]{1,9}))?Z/),
              let time = try? format.parse(String(match.1) + "Z"), format.format(time) == String(match.1) + "Z",
              row.status != .running || time.timeIntervalSince1970 > 0 else { throw Problem.unsupported }
        var digits = String(match.2 ?? "")
        while digits.last == "0" { digits.removeLast() }
        func digest(_ fraction: String) -> String {
            let stamp = String(match.1) + (fraction.isEmpty ? "" : "." + fraction) + "Z"
            return SHA256.hash(data: Data(stamp.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let fingerprint = "utc:" + digest(digits)
        // Older pending receipts contain a digest of the original spelling. Upgrade
        // only after observing that same instant. An unknown baseline proves nothing.
        if let prior = receipt, !prior.verified, prior.action != .stop,
           prior.previousStart.wholeMatch(of: /utc:[0-9a-f]{64}/) == nil {
            guard (digits.count...9).contains(where: { width in
                digest(digits + String(repeating: "0", count: width - digits.count)) == prior.previousStart
            }) else { throw Problem.uncertain }
            receipt = .init(id: prior.id, action: prior.action, previousStart: fingerprint)
        }
        return fingerprint
    }

    private static func publishedPorts(_ row: Container) throws -> [Int] {
        let mappings = row.ports ?? [:]
        guard mappings.count <= 16 else { throw Problem.unsupported }
        return try mappings.map { key, values in
            guard key.hasSuffix("/tcp"), values.count == 1, let binding = values.first,
                  binding.HostIp == "127.0.0.1",
                  let port = UInt16(binding.HostPort), port > 0 else { throw Problem.unsupported }
            return Int(port)
        }.sorted()
    }

    private func checkClients(_ row: Container, ports: [Int]) async throws {
        guard Self.hexID(row.network), let peers = try? await docker([
            "network", "inspect", "--format", "{{range $id, $_ := .Containers}}{{println $id}}{{end}}", row.network
        ]) else { throw Problem.unknownClients }
        let ids = String(decoding: peers, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
        guard ids.contains(row.id) else { throw Problem.unknownClients }
        guard ids == [row.id] else { throw Problem.clients }
        guard !ports.isEmpty else { return }
        let args = ["-nP", "-FfnT", "-iTCP:" + ports.map(String.init).joined(separator: ",")]
        guard let output = try? await runner.run(URL(fileURLWithPath: "/usr/sbin/lsof"), args, stdin: nil),
              output.status == 0, let text = String(data: output.stdout, encoding: .utf8) else { throw Problem.unknownClients }
        try Self.verifyListeners(text, ports: ports)
    }

    static func verifyListeners(_ text: String, ports: [Int]) throws {
        let lines = text.split(whereSeparator: \.isNewline)
        let names = lines.filter { $0.hasPrefix("n") }
        let states = lines.filter { $0.hasPrefix("TST=") }
        guard !names.contains(where: { $0.contains("->") }), states.allSatisfy({ $0 == "TST=LISTEN" }) else {
            throw Problem.clients
        }
        guard names.count == ports.count, states.count == ports.count,
              lines.count(where: { $0.hasPrefix("f") }) == ports.count,
              Set(names.map(String.init)) == Set(ports.map { "n127.0.0.1:\($0)" }) else { throw Problem.unknownClients }
    }
}
