import Foundation
import MCProtocol

/// The complete external tool surface. Both discovery and execution use this
/// registry. The host independently verifies the signature, scope and live target.
public enum MCPTool: String, Codable, CaseIterable, Sendable {
    case list = "list_sessions"
    case status = "get_session_status"
    case assignment = "get_assignment"
    case review = "request_review"
    case start = "start_session"
    case send = "send_message"
    case interrupt = "interrupt_session"
    case brief = "get_brief"
    case progress = "report_progress"
    case result = "submit_result"

    public var role: MCPGrant.Role {
        switch self {
        case .brief, .progress, .result: .worker
        default: .manager
        }
    }

    public var control: MCPGrant.Control? {
        switch self {
        case .start: .start
        case .send: .send
        case .interrupt: .interrupt
        default: nil
        }
    }

    public var authority: ManagerCapability? {
        switch self {
        case .review: .review
        case .start, .send, .interrupt: .delegate
        default: nil
        }
    }

    var description: String {
        switch self {
        case .list: "List structured session IDs, assignment IDs and status in the enrolled project."
        case .status: "Read a structured session's status without its conversation."
        case .assignment: "Read the objective and phase of one assignment."
        case .review: "Ask Manager to check an assignment for independent review. This does not approve it."
        case .start: "Request dispatch of the enrolled, queued assignment. Manager checks capacity and policy."
        case .send: "Send plain text to the enrolled idle worker. Use a fresh request UUID, never retry an uncertain send."
        case .interrupt: "Interrupt the enrolled working session. Use a fresh request UUID, never retry an uncertain interrupt."
        case .brief: "Read your own assignment's objective."
        case .progress: "Report progress on your own assignment for the owner to check."
        case .result: "Submit a claim for verification. This does not mark the assignment complete."
        }
    }

    var fields: [String] {
        switch self {
        case .list, .brief: []
        case .status: ["session_id"]
        case .assignment, .review, .start: ["assignment_id"]
        case .send: ["session_id", "request_id", "text"]
        case .interrupt: ["session_id", "request_id"]
        case .progress, .result: ["text"]
        }
    }

    public func valid(_ arguments: [String: String]) -> Bool {
        guard arguments.count == fields.count else { return false }
        return fields.allSatisfy { field in
            guard let value = arguments[field] else { return false }
            switch field {
            case "text": return (1...1024).contains(value.utf8.count)
            case "session_id": return (1...128).contains(value.utf8.count)
            default: return UUID(uuidString: value) != nil
            }
        }
    }

    var schema: JSONValue {
        var properties = [String: JSONValue]()
        for field in fields {
            var definition: [String: JSONValue] = ["type": .string("string"), "minLength": .number(1)]
            switch field {
            case "text": definition["maxLength"] = .number(1024)
            case "session_id": definition["maxLength"] = .number(128)
            default: definition["format"] = .string("uuid")
            }
            properties[field] = .object(definition)
        }
        return .object([
            "name": .string(rawValue), "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"), "properties": .object(properties),
                "required": .array(fields.map(JSONValue.string)), "additionalProperties": .bool(false)
            ])
        ])
    }
}

public enum MCPRequest: Codable, Sendable, Equatable {
    case discover
    case call(MCPTool, [String: String])
}

public enum MCPReply: Codable, Sendable, Equatable {
    case tools([MCPTool])
    case text(String)
    case refused, uncertain
}
