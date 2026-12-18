# Restricted Manager MCP bridge

> **Being built.** See [section 9 of the Manager design](../superpowers/specs/2026-12-16-supervisor-manager-design.md#9-native-actions-and-mcp). [Agent MCP administration](mcp-servers.md) is a separate feature.

See [MCP worker access](manager-mcp-worker-access.md) for live restriction checks and dispatch conditions.

## Endpoint and authentication

`Sources/octopod-mcp/main.swift` is a SwiftPM executable. It reads a base64 Ed25519 signing key from the process-only `MC_OCTOPOD_MCP_KEY` environment variable. The client must inject this from protected storage. The bridge starts no children and reserves stdout for JSON-RPC. The existing `AgentEnvironment` filter removes the `MC_` prefix from host-launched agents.

`Sources/MCUI/Views/Supervisor/ManagerMCPView.swift` generates a fresh key for each enrollment. Only its public part travels in `ManagerCommand.mcp`. The app shows the private value locally after matching the host's public key and client ID. Leaving the view drops the local copy. The native Manager command follows the same presence and state revision checks as other Manager changes. `Sources/MCProtocol/MCPAccess.swift` defines `MCPGrant`, `MCPAccessChange` and `MCPReport`. The Manager journal stores at most 16 grants, each valid up to 24 hours. A missing grant list allows no clients.

`Sources/MCUI/App/HostRuntime.swift` starts the optional `mcp.sock` listener only with an executable helper. Startup failure leaves normal hosting available. Shutdown closes the listener. `Sources/MCPBridge/MCPLink.swift` uses one request per connection to a mode-0600 socket inside the host's mode-0700 directory. Both ends verify the peer user, executable path and code directory hash against their sibling executable. `Sources/MCSocket/UnixSocketClient.swift` uses the peer audit token for the live code check.

The listener issues a fresh challenge only after verifying the helper. A rejected helper gets no challenge and the host handler never runs. The listener can close before the helper finishes checking the host, so the helper may observe either `peerRejected` or `closed`. The helper sends no proof if the host check fails or the challenge line exceeds 64 bytes before the newline. Otherwise it decodes the UUID and signs a domain separator, the challenge and a canonical `MCPRequest`. This interface accepts no raw `ClientMessage`. It never uses the control socket.

## Tool registry

`Sources/MCPBridge/MCPServer.swift` negotiates the 2025-11-25 MCP revision and waits for `notifications/initialized`. It supports `ping`, `tools/list`, `tools/call` and `notifications/cancelled`. Input and output lines are capped at 64 KiB. Eight simultaneous tool calls are allowed. Socket writes time out after five seconds without progress. Host reads time out after ten seconds and bridge reads after twelve. Cancellation closes the connection and suppresses a late response. It cannot undo a driver action already sent.

`Sources/MCPBridge/MCPTool.swift` defines the tool names, inputs, descriptions, scopes and required authority. Both sides validate exact argument names and types. `Sources/MCHost/Engine/HostEngine+MCPBridge.swift` validates enrollment and binds it to the folder and Git directory identities. `Sources/MCHost/Engine/HostEngine+MCPTools.swift` checks the key, expiry, active mode, project membership, identity, inventory and live session bindings on every request. Project clients only see that project's unrestricted structured sessions. No session text or terminal data is returned.

| Tool | Required arguments | Effect |
|---|---|---|
| `list_sessions` | None | First 100 session IDs, agents, status and assignment IDs |
| `get_session_status` | `session_id` | One session's metadata |
| `get_assignment` | `assignment_id` | Objective and phase |
| `request_review` | `assignment_id` | Checks a running assignment with an idle or finished Managed worker through the native dispatcher |
| `start_session` | `assignment_id` | Requests dispatch of the explicitly enrolled queued assignment |
| `send_message` | `session_id`, `request_id`, `text` | Sends plain text to the enrolled idle worker after rechecking the board revision and step link |
| `interrupt_session` | `session_id`, `request_id` | Interrupts the enrolled working session |
| `get_brief` | None | Returns the worker's own objective |
| `report_progress`, `submit_result` | `text` | Stores an unverified claim for the owner |

Workers get only the last three tools, scoped to one assignment and current worker. The latest 16 claims appear separately from verification. Manager clients get the first four tools, subject to policy. Dispatch, messages and interrupts require explicit additional grants. The two dispatch requests use `HostEngine.dispatchManager(only:)` and cannot run the general approval loop. A targeted dispatch rechecks `mcpDispatchAllowed` before binding a session, after checkout, before driver launch and before sending the initial prompt. Controls require automatic delegation authority. Review also requires automatic review authority. Moving a session away from Managed revokes its bound clients. Pending decisions block messages and interrupts.

Text arguments have a 1,024-byte limit. Messages reject slash commands, file mentions, shell commands and suspected secrets. The host checks the active driver and authorization again after marking the message's author. It claims each control request UUID before sending, up to 64 per grant. It never retries a driver effect automatically. Manager activity contains host-authored operation names and IDs, never submitted text. The adapter does not publish enrollment, owner confirmations, permission editing, shell or file tools.

`Tests/MCHostTests/Supervisor/MCPBridgeTests.swift` uses transient keys, isolated data, test processes, scripted workers and temporary sockets. Run `swift test --disable-automatic-resolution --filter MCPBridgeTests`.
