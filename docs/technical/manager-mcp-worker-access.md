# MCP worker eligibility

> **Being built.** See the [Manager design](../superpowers/specs/2026-12-16-supervisor-manager-design.md#9-native-actions-and-mcp) and the [bridge protocol](manager-mcp.md).

`Sources/MCHost/Engine/HostEngine+MCPBridge.swift` checks the current implementation worker before granting worker access, messages or interrupts. `Sources/MCHost/Engine/HostEngine+MCPTools.swift` checks the binding again for each request. The project, session ID and agent must match the running assignment. The worker must be Managed and use `.rules`. An assigned reviewer prevents these operations.

The session table omits live restrictions. Both checks use `HostEngine.flagged(_:)` to include warnings from the active driver. The project session list and status calls also omit restricted sessions.

At each targeted dispatch check, the host requires an active Manager, the same enrolled manager client and a current job in the expected project. A start can proceed while queued or dispatching. A review can proceed while running or dispatching. The original worker must still match and be free of live restrictions. The native dispatcher also checks the assignment, session, worktree and policy.

`ManagerState.claimMCPRequest(_:for:)` compares the whole grant inside the journal transaction, including prior request IDs. A stale copy cannot overwrite another claim. Queued and uncertain sends both consume their request IDs.

`Tests/MCHostTests/Supervisor/MCPBridgeTests.swift` exercises these paths with scripted agents, an in-memory journal, transient signing keys and the test process on temporary Unix sockets.
