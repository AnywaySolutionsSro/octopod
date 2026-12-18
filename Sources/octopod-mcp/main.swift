import CryptoKit
import Darwin
import Foundation
import MCPBridge

// A client injects the signing key into this process only. No command line
// secrets, configurable socket paths, general control channel or log output.
guard let value = ProcessInfo.processInfo.environment[MCPLink.keyName],
      let data = Data(base64Encoded: value),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data),
      let executable = Bundle.main.executableURL,
      let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
else { exit(1) }
let host = executable.deletingLastPathComponent().appendingPathComponent("Octopod")
let socket = support.appendingPathComponent("Octopod").appendingPathComponent(MCPLink.socketName)
let server = MCPServer { request in
    try await MCPLink.exchange(request, path: socket.path, host: host, key: key)
} write: { data in
    do { try FileHandle.standardOutput.write(contentsOf: data) }
    catch { exit(1) }
}
await server.run(input: .standardInput)
