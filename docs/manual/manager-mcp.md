# Give an MCP client access to Manager

> **Being built.** See the [Manager design](../superpowers/specs/2026-12-16-supervisor-manager-design.md). The optional bridge runs on the Studio. Existing [agent MCP server settings](mcp-servers.md) work independently.

Leave this off unless you want another application on the Studio to use Octopod tools. A client starts with no access.

See [When an MCP worker becomes unavailable](manager-mcp-worker-access.md) for what happens if a session loses access or you take over an assignment.

1. Open **Settings** › **Supervisor** › **Manager** › **Advanced** › **MCP** with Manager active.
2. Select a **Git project** and a **Client**. Only projects with provider access are listed. [Review project access in Work](supervisor-manager.md#assign-work). Check the project and any selected assignment before enrolling.
3. Choose an access period from 1 to 24 hours. Select **Enroll MCP client** and confirm the change.
4. Choose **Reveal key once**. Use the client's secret store to supply the value as `MC_OCTOPOD_MCP_KEY` only to the bridge. Never put it in a prompt, project file, command line or shared shell environment. Select **Hide permanently**. If you lose the key, revoke that client and enroll a new one.
5. On the Studio, have the client launch `Octopod.app/Contents/MacOS/octopod-mcp` inside your installed app as a stdio server with no arguments. Use the same app copy as the Studio host. Octopod does not edit the client's settings.

An **External manager** can see structured session status and assignment objectives in the project. Copy an assignment ID from **Work** when the client needs it. The client can ask Manager to check a finished turn for independent review. **Additional control** defaults to **None**. Pick a queued assignment to let the client request its dispatch. Pick a running assignment to allow messages or interrupts on that exact Managed worker. These controls still require Manager policy to allow the action.

A **Development worker** can read its own brief and report progress or a result for the selected running assignment. Its reports appear in **Work** as unverified. A report never completes a task. Neither client type can read conversations, use the Studio terminal, approve requests or change permissions through the bridge.

The Studio accepts up to 16 clients. Each grant allows at most 64 message or interrupt requests. Messages and reports are limited to 1,024 UTF-8 bytes. The latest 16 worker reports are kept.

## Stop access

Select **Revoke access** on the client's row. **Pause** suspends access. **Disable** and **Emergency stop** remove the grants. Changing a worker's ownership also blocks its scoped access. A request already handed to a worker can still take effect. Check the session before retrying a timed-out request.

If a client cannot connect, check that the Studio host and the bridge run from the same app copy. They verify each other before the bridge signs a request. If either check fails or the Studio sends an oversized challenge, the connection closes without running a tool.

Also check that Manager is active, the key is available to the bridge and access has not expired. A moved or replaced checkout needs fresh enrollment. Ordinary Octopod sessions work without the bridge.
If you change or pause a board plan, Manager rejects further MCP messages for that version of the plan. Check the running session before assigning revised work.
