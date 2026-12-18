# When an MCP worker becomes unavailable

> **Being built.** See the [Manager design](../superpowers/specs/2026-12-16-supervisor-manager-design.md#9-native-actions-and-mcp) and [MCP client setup](manager-mcp.md).

If Codex reports that it does not trust a project folder, the bridge hides that session from the project list and status calls. A restricted session cannot receive new worker access, messages or interrupts through MCP. A pending review also stops at the next check.

Check the session in Octopod. Worker access requires a running assignment with the same agent and session, **Managed** ownership and **Rules engine** mode. An independent reviewer must not have taken over the assignment. A cancelled, completed or held assignment cannot launch another worker or reviewer through the bridge.

A request already sent to a worker can still take effect. If delivery is uncertain, check the session before sending anything else.
