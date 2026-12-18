import CryptoKit
import Foundation
import MCProtocol
import MCSocket

/// A new same-user connection and a fresh random challenge per request. A
/// signature intercepted on one connection is useless on the next. The key
/// never crosses the socket. Only the host can select a role or grant.
public enum MCPLink {
    public static let program = "octopod-mcp"
    public static let keyName = "MC_OCTOPOD_MCP_KEY"
    public static let socketName = "mcp.sock"
    public static let maxBytes = 65_536
    public typealias Handler = @Sendable (Data, MCPRequest) async -> MCPReply

    struct Proof: Codable {
        let key: Data
        let request: MCPRequest
        let signature: Data

        init(_ request: MCPRequest, challenge: UUID, signingKey: Curve25519.Signing.PrivateKey) throws {
            self.key = signingKey.publicKey.rawRepresentation
            self.request = request
            self.signature = try signingKey.signature(for: Self.content(challenge, request))
        }

        static func content(_ challenge: UUID, _ request: MCPRequest) throws -> Data {
            try Data("octopod-mcp-v1\n\(challenge.uuidString)\n".utf8) + LineCodec.encode(request)
        }

        func verifies(_ challenge: UUID) throws -> Bool {
            let client = try Curve25519.Signing.PublicKey(rawRepresentation: key)
            return try client.isValidSignature(signature, for: Self.content(challenge, request))
        }
    }

    public static func listen(path: String, helper: URL, handle: @escaping Handler) throws -> UnixSocketServer {
        let server = try UnixSocketServer(path: path, idleTimeout: .seconds(10), maxConnections: 8) { connection in
            guard connection.peerMatchesExecutable(at: helper) else { return }
            await connection.setSendTimeout(.seconds(5))
            do {
                let challenge = UUID()
                try await connection.write(LineCodec.encode(challenge))
                guard let line = try await connection.readLine(), line.count <= maxBytes else { return }
                let proof = try LineCodec.decode(Proof.self, from: line)
                guard try proof.verifies(challenge) else { return }
                // EOF or extra input cancels work that has not been handed off.
                await withTaskGroup(of: MCPReply?.self) { group in
                    group.addTask { await handle(proof.key, proof.request) }
                    group.addTask { _ = try? await connection.readLine(); return nil }
                    if let first = await group.next(), let reply = first,
                       let data = try? LineCodec.encode(reply), data.count <= maxBytes {
                        try? await connection.write(data)
                    }
                    group.cancelAll()
                    await connection.close()
                }
            } catch { return }
        }
        try server.start()
        return server
    }

    public static func exchange(
        _ request: MCPRequest, path: String, host: URL, key: Curve25519.Signing.PrivateKey
    ) async throws -> MCPReply {
        try Task.checkCancellation()
        let connection = try await UnixSocketClient.connect(path: path, sendTimeout: .seconds(5))
        do {
            let reply = try await withTaskCancellationHandler {
                guard connection.peerMatchesExecutable(at: host) else { throw SocketError.peerRejected }
                await connection.setReceiveTimeout(.seconds(12))
                guard let line = try await connection.readLine(), line.count <= 64 else { throw SocketError.closed }
                let challenge = try LineCodec.decode(UUID.self, from: line)
                try Task.checkCancellation()
                let proof = try Proof(request, challenge: challenge, signingKey: key)
                try await connection.write(LineCodec.encode(proof))
                guard let line = try await connection.readLine(), line.count <= maxBytes else { throw SocketError.closed }
                return try LineCodec.decode(MCPReply.self, from: line)
            } onCancel: { Task { await connection.close() } }
            await connection.close()
            return reply
        } catch {
            await connection.close()
            throw error
        }
    }
}
