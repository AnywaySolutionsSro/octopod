import Foundation
import MCProtocol

/// The stdio-facing protocol machine. One reader can continue accepting
/// cancellation while up to eight tool requests wait on the Studio.
public actor MCPServer {
    public static let version = "2025-11-25"
    public typealias Exchange = @Sendable (MCPRequest) async throws -> MCPReply
    public typealias Write = @Sendable (Data) -> Void
    private enum Phase { case new, negotiated, ready }
    private var phase = Phase.new
    private var outstanding = [JSONValue: Task<Void, Never>]()
    private let exchange: Exchange
    private let write: Write
    private var buffer = Data()

    public init(exchange: @escaping Exchange, write: @escaping Write) {
        self.exchange = exchange
        self.write = write
    }

    /// Discard the rest of an overlong line without buffering it. An
    /// unterminated tail at EOF is never a request.
    public func run(input: FileHandle) async {
        do {
            for try await byte in input.bytes {
                if byte == 10 {
                    receive(buffer)
                    buffer.removeAll(keepingCapacity: true)
                } else if buffer.count < MCPLink.maxBytes {
                    buffer.append(byte)
                }
            }
        } catch { outstanding.values.forEach { $0.cancel() } }
        await drain()
    }

    func drain() async {
        for task in outstanding.values { await task.value }
    }

    private static func validID(_ value: JSONValue) -> Bool {
        switch value {
        case .string(let s): s.utf8.count <= 256
        case .number(let n): n.isFinite && n.rounded() == n && abs(n) <= 9_007_199_254_740_991
        default: false
        }
    }

    func receive(_ line: Data) {
        guard line.count < MCPLink.maxBytes, let json = try? LineCodec.decode(JSONValue.self, from: line) else {
            return error(.null, -32700, "Invalid or oversized JSON")
        }
        guard case .object(let envelope) = json, envelope["jsonrpc"] == .string("2.0"),
              let method = envelope["method"]?.stringValue, envelope["result"] == nil, envelope["error"] == nil else {
            return error(.null, -32600, "Invalid request")
        }
        guard let id = envelope["id"] else {
            if method == "notifications/initialized", phase == .negotiated {
                phase = .ready
            } else if method == "notifications/cancelled", let target = envelope["params"]?["requestId"] {
                outstanding[target]?.cancel()
            }
            return
        }
        guard Self.validID(id), outstanding[id] == nil else { return error(.null, -32600, "Invalid request ID") }
        guard case .object(let params) = envelope["params"] ?? .object([:]) else {
            return error(id, -32602, "Invalid parameters")
        }
        if method == "initialize" {
            guard phase == .new, let revision = params["protocolVersion"]?.stringValue, !revision.isEmpty,
                  case .object = params["capabilities"], params["clientInfo"]?["name"]?.stringValue != nil,
                  params["clientInfo"]?["version"]?.stringValue != nil else {
                return error(id, -32602, "Invalid initialization")
            }
            phase = .negotiated
            // A client that offered another version must accept this version or disconnect.
            return result(id, .object([
                "protocolVersion": .string(Self.version), "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string(MCPLink.program), "version": .string("1")])
            ]))
        }
        if method == "ping" { return result(id, .object([:])) }
        guard phase == .ready else { return error(id, -32002, "Initialize first") }
        let request: MCPRequest
        switch method {
        case "tools/list":
            guard params.keys.allSatisfy({ $0 == "_meta" }) else { return error(id, -32602, "Invalid parameters") }
            request = .discover
        case "tools/call":
            guard params.keys.allSatisfy({ ["_meta", "name", "arguments"].contains($0) }),
                  let name = params["name"]?.stringValue, let tool = MCPTool(rawValue: name),
                  case .object(let values) = params["arguments"] ?? .object([:]) else {
                return error(id, -32602, "Unknown tool or invalid parameters")
            }
            let arguments = values.compactMapValues(\.stringValue)
            guard arguments.count == values.count, tool.valid(arguments) else {
                return error(id, -32602, "Invalid tool arguments")
            }
            request = .call(tool, arguments)
        default: return error(id, -32601, "Method not found")
        }
        guard outstanding.count < 8 else { return error(id, -32000, "Too many pending calls") }
        outstanding[id] = Task {
            defer { outstanding.removeValue(forKey: id) }
            guard !Task.isCancelled else { return }
            let reply = try? await exchange(request)
            guard !Task.isCancelled else { return }
            switch reply {
            case .tools(let tools): result(id, .object(["tools": .array(tools.map(\.schema))]))
            case .text(let text): toolResult(id, text: text, failed: false)
            case .uncertain:
                toolResult(id, text: "Delivery uncertain. Check the session before retrying.", failed: true)
            case .refused:
                if case .discover = request { error(id, -32001, "Access refused") }
                else { toolResult(id, text: "Access refused or target unavailable.", failed: true) }
            case nil: error(id, -32000, "Studio unavailable. Check the effect before retrying.")
            }
        }
    }

    private func toolResult(_ id: JSONValue, text: String, failed: Bool) {
        result(id, .object(["content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                            "isError": .bool(failed)]))
    }

    private func result(_ id: JSONValue, _ value: JSONValue) {
        if let data = try? LineCodec.encode(JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": value])),
           data.count <= MCPLink.maxBytes {
            write(data)
        } else { error(id, -32603, "Result too large") }
    }

    private func error(_ id: JSONValue, _ code: Double, _ message: String) {
        let reply = JSONValue.object([
            "jsonrpc": .string("2.0"), "id": id,
            "error": .object(["code": .number(code), "message": .string(message)])
        ])
        if let data = try? LineCodec.encode(reply) { write(data) }
    }
}
