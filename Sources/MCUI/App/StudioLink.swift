import Foundation
import MCHost
import MCProtocol
import MCSocket

/// One bounded request per connection. Both directions require the same uid and
/// executable. No relay, no generic engine messages, no payload logging or retries.
public struct StudioLink: Sendable {
    private let path: String
    private let executable: String

    init(paths: HostPaths, executable: String) {
        path = paths.root.appendingPathComponent("studio.sock").path
        self.executable = executable
    }

    enum Request: Codable, Sendable {
        case health, load, reload, clients, phone, readiness
        case away(AwayMode?)
        case resilience(ResilienceConfig)
        case save(HostSettingsDraft)
        case telegram(TelegramRequest)
    }

    enum Reply: Codable, Equatable, Sendable {
        case ok, failed
        case away(AwayMode)
        case clients([ClientDevice])
        case phone(PhoneApprovals.TestOutcome)
        case readiness([ReadinessItem])
        case saved(HostConfig)
        case telegram(TelegramResponse)
    }

    private struct Envelope: Codable {
        let build: String
        let request: Request
    }

    @MainActor
    func listen(_ runtime: HostRuntime) throws -> UnixSocketServer {
        let build = HostRuntime.appBuild
        let server = try UnixSocketServer(path: path, maxConnections: 8) { connection in
            guard connection.peerExecutable == executable, connection.peerRunsSameCode,
                  let line = try? await connection.readLine(),
                  let envelope = try? LineCodec.decode(Envelope.self, from: line),
                  envelope.build == build else { return }
            await connection.setSendTimeout(.seconds(5))
            let reply = await runtime.answer(envelope.request)
            try? await connection.write(LineCodec.encode(reply))
        }
        try server.start()
        return server
    }

    @MainActor
    func call(_ request: Request) async -> Reply? {
        guard let connection = try? await UnixSocketClient.connect(path: path, sendTimeout: .seconds(5)) else { return nil }
        let reply = await exchange(request, on: connection)
        await connection.close()
        return reply
    }

    @MainActor
    private func exchange(_ request: Request, on connection: LineConnection) async -> Reply? {
        guard connection.peerExecutable == executable, connection.peerRunsSameCode else { return nil }
        let envelope = Envelope(build: HostRuntime.appBuild, request: request)
        if case .phone = request { await connection.setReceiveTimeout(.seconds(120)) }
        else if case .telegram = request { await connection.setReceiveTimeout(.seconds(90)) }
        else { await connection.setReceiveTimeout(.seconds(15)) }
        do {
            try await connection.write(LineCodec.encode(envelope))
            guard let line = try await connection.readLine() else { return nil }
            return try LineCodec.decode(Reply.self, from: line)
        } catch { return nil }
    }
}

extension HostRuntime {
    func answer(_ request: StudioLink.Request) async -> StudioLink.Reply {
        // Service requests require completed startup, including the power policy.
        guard runningEngine != nil, let keepAwake else { return .failed }
        switch request {
        case .health: return .ok
        case .away(let mode):
            if let mode, !(await keepAwake.setAway(mode)) { return .failed }
            return .away(await keepAwake.away)
        case .load:
            guard let config = try? HostConfig.load(from: paths.config, home: home) else { return .failed }
            return .saved(config)
        case .telegram(let request): return .telegram(await telegram(request))
        case .reload: return await reloadConfig() ? .ok : .failed
        case .phone: return .phone(await testPhone())
        case .clients: return .clients(await clients())
        case .readiness: return .readiness(await serviceReadiness())
        case .resilience(var config):
            config.relaunchAfterCrash = false
            do { try config.save(to: paths.resilienceConfig) } catch { return .failed }
            await setKeepAwake(config.keepAwake)
            return .ok
        case .save(let draft):
            guard draft.problem == nil, let saved = await applySettings(draft) else { return .failed }
            return .saved(saved)
        }
    }
}
