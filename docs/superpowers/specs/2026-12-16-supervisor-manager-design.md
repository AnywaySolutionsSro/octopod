# Supervisor as the Studio’s development manager

**Design for review · 16 December 2026 · Original baseline `622dad4b` · Compatibility checked against `875596b2`**

[Decisions made on the owner’s behalf](2026-12-16-supervisor-decisions.md) · [Service](#3-the-studio-service) · [Work](#4-work-ownership-and-delivery) · [Authority](#5-authority-and-approvals) · [Telegram](#6-telegram-as-a-complete-remote-interface) · [Memory and cost](#7-memory-continuity-and-cost) · [Inventory](#8-development-inventory-across-the-studio) · [MCP](#9-native-actions-and-mcp) · [Delivery](#11-delivery-order-and-acceptance)

The owner can send a list of outcomes from a phone, put the laptop away and come back to tested work, a clear account of what changed and a short list of decisions only the owner can make. This document describes proposed behaviour. It authorises no changes to a Mac, repository, account or running session.

## 1. Product decisions

The owner chose a persistent Studio service with native tools and MCP support. Supervisor plans, delegates, supervises, reviews results and manages the development environment across the Mac. He can also discover worthwhile work and start it independently. Claude Code and Codex sessions do the engineering. Anthropic’s API supplies the manager’s judgement, conversation and memory.

The owner chose the following defaults.

- Supervisor starts **Managed** sessions. Sessions the owner starts are **Assisted**. **Manual** is available. The owner can change ownership in Octopod or Telegram.
- Routine engineering proceeds autonomously. The owner can change the authority for each category, including elevated categories, over time. Only the owner can increase authority.
- Telegram is a full remote control surface after setup. Every confirmation required from the owner can happen inside the paired private chat. Show exactly what will happen and require an explicit confirmation. No second device, passkey page or Mac click for that confirmation. The owner accepts the risk of a compromised Telegram account.
- Send morning and evening briefings. At other times use judgement. Develop a recognizable, dry, sarcastic voice. Keep distilled memories of conversations and agreements across channels.
- Discovery covers development resources on the Studio, including work outside Octopod. Personal data unrelated to development is outside the assignment.
- [Performance and visual stability](#performance-and-visual-stability) are release requirements for the whole app. Prioritise long conversations flashing during laptop session opens and uneven resizing. Deliver these improvements even for owners who leave Supervisor off.

**Proposed defaults** throughout the rest of the design, including times, thresholds, implementation choices and rollout order, are open to revision. The initial approval categories and management modes reproduce the agreed starting point.

### Preserve the Octopod app

**Release requirement.** Octopod must remain usable as a native, owner-operated Mac app on the Studio and laptop. No existing core workflow may depend on enabling autonomous management, pairing Telegram, granting MCP access or supplying a Supervisor API key. Existing model-powered features retain their own setup requirements. The background host serves the app even when Supervisor is disabled. Upgrading an existing installation must never enable new authority by itself.

Use the manual and release notes for 1.02.00 at `875596b2` as the minimum compatibility baseline. Before implementation and release, include features added in the meantime. Verify the following against the existing app and with the extracted host.

| Area | Workflows that must continue to work |
|---|---|
| Native app | Studio and laptop roles, Home, Inbox, Sessions, Decided for you, Supervisor, Dashboard, project pages, keyboard shortcuts, command palette, menu bar and Settings |
| Direct agent use | Start, name, switch, interrupt, resume, restart and end Claude Code and Codex sessions. Keep model and effort selection, sign-in, agent updates, conversation history, live streaming, composer queues, attachments, mentions, commands including `!`, rewind, fork and terminal handoff |
| Parallel work | Keep background tasks, running and finished subagent rows, Codex subagent tracking and existing default, project and session parallel limits. Supervisor’s worker limit applies separately |
| Decisions | Keep deterministic rules, permission modes, approval cards, questions, plans, forms, scoped answers, decision history, phone approvals and direct owner control. In Manual, Supervisor never answers for the owner. Existing session rules still apply |
| Remote access | Preserve pairing, pinned host keys, SSH relay, reconnect, Touch ID, app lock and local and remote notification settings. Keep ntfy as an independent option |
| Interactive Studio terminals | Keep New Terminal and Open Terminal in Session Folder, their windows, keyboard commands, laptop Touch ID and lock cover. Never store or relay terminal input or output to Supervisor, agents, MCP, memory or Telegram. Apply the same exclusion to inventory and diagnostics |
| Development tools | Preserve project sources, project tabs, Git, worktrees, change review, pull requests, artifact preview and download, port forwarding and existing MCP server administration |
| Existing Supervisor | Keep project and global threads, panel, summaries, ideas, goals, plans, Follow, proposals, grants, notes, Memory, Doctor, Suggestions, briefings, spending history and controls. Retain the current assistant workflow without opting into autonomous management |
| Operations and upgrades | Preserve Studio health, usage, housekeeping, notifications, session recovery, signed updates, stored projects, preferences, credentials and pending decisions. Reconcile interrupted work visibly and never replay an approval as a new decision |

**Intentional differences.** After service migration, Quit Octopod disconnects that UI. The host and eligible agent sessions continue. Interactive terminals remain bound to the client that opened them. Closing that client or losing its connection ends its terminal. Quitting the Studio UI alone no longer closes a connected laptop’s terminal. Stopping the host closes all hosted terminals. New authority, Assisted and Managed behaviour, and the combined briefing schedule apply only after opt-in. Unsupported operations on an older client must explain the required update.

**Acceptance test.** Upgrade a populated fixture installation with both clients connected. First verify the table with the manager disabled, no Supervisor key and no Telegram or MCP bridge. Exercise existing AI-dependent features separately with a fake provider. Repeat with management enabled and a Manual session alongside Assisted and Managed sessions. Quit and reopen each client, drop the laptop link, restart the host and verify restored state. Prove private terminal data never reaches storage, model inputs or any other client. Require passing regression tests and owner-only live checks for OS interactions before shipping the affected features.

### A week away

The owner asks for a login fix and a dependency upgrade in two different projects. Supervisor creates two objectives, checks for work already under way and records how each result will be verified. He schedules separate worktrees, has one agent implement and another review, and sends a failed check back for correction. The upgrade requires a compatibility decision. He sends one question with a recommendation and the alternatives, continues the login work, then reports what actually shipped, what is ready and what still waits. If the owner takes over mid-task, he stops directing that session immediately. After a restart he resumes from evidence of completed actions.

## 2. Approaches

| Approach | Benefit | Cost |
|---|---|---|
| A. Keep the host inside the app | Smallest change to startup and packaging | Quitting the Studio app also ends supervision and Telegram |
| **B. Independent Studio host with an optional MCP adapter** | One owner of sessions, approvals and state. Clients can disconnect independently | Requires service packaging, migration of privileged UI paths, version checks and recovery tests |
| C. A separate manager using MCP to operate Octopod | Easier to replace the entire manager independently | Still needs an available host. Adds another process that must reconcile work, permissions and failures |

The owner selected **B with MCP support**. Keep the existing Swift host and direct in-process calls for Supervisor. Expose a selected subset of typed operations to authorised MCP clients. Do not start a second manager or make MCP availability a prerequisite for the native app.

```text
Studio UI ── local socket ──┐
Laptop ── ssh / mc-relay ──┤
Telegram ── outbound poll ─┼─ Studio host ── SQLite, Keychain, audit
MCP ── local stdio bridge ─┘     │
                                ├─ SupervisorService ── Anthropic Messages API
                                ├─ action policy and execution
                                ├─ HostEngine ── brokers / Claude Code / Codex
                                └─ development inventory and tooling
```

### Existing foundations and gaps

| Current code | Design consequence |
|---|---|
| `Sources/MCUI/App/HostRuntime.swift` starts `HostEngine`, holds `HostLock` and starts `ControlServer`. `AppShell` coordinates shutdown. | Move host lifetime, configuration writes and maintenance out of the window process. Keep a single lock holder. |
| `Sources/MCHost/Broker/` supports replay and reattachment. Direct child processes are also possible. | Reconcile both launch modes. A surviving broker does not run Supervisor. |
| `Sources/MCHost/Supervisor/Brain/SupervisorBrain.swift` streams model events. `BrainEvent.answer` keeps one proposal. | Keep chat compatibility. Store multi-step plans explicitly on the board. Do not interpret paragraphs or a stream of proposals as executed actions. |
| `Sources/MCHost/Supervisor/Grants/GrantExecutor.swift` handles four operations under restricted grants. `Sources/MCHost/Drive/ApprovalBroker.swift` handles agent requests separately. | Reuse claims, revocation and evidence. Extend both workflows, with a single policy decision at the host. |
| `Sources/MCHost/Sessions/ProjectScanner.swift` limits active use to explicit projects. | Give discovered resources their own inventory and admission path. Preserve the existing sidebar and project-source restrictions for ordinary clients. |
| `Sources/MCHost/Engine/PresenceGate.swift` and the existing phone path have distinct rules. | Telegram requires its own authenticated origin. A Telegram button cannot stand in for an existing laptop signature. |

## 3. The Studio service

Move the host portion of `HostRuntime` to a UI-independent Swift target. Bundle one signed per-user executable, proposed name `octopod-host`. Register it through [Apple’s SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) as a LaunchAgent on the Studio. Enable it from a visible setup step. Show whether registration, login, helper access and API credentials are ready. Keep the laptop client-only.

- The service owns the host lock, database, config writes, control socket, session registry, broker reconciliation, scheduled work, budget, Telegram polling, port and health monitoring. Move direct UI reads and writes to authenticated requests. Keep presentation, app lock, user-presence signing, file pickers and window state in the app. A service should never wait for an invisible modal.
- Closing a window or quitting the UI disconnects only that client. **Pause Supervisor** blocks new autonomous actions and work dispatch. **Stop Studio service** performs an explicit controlled shutdown after showing effects on sessions and Telegram. Suppress automatic restart after an intentional stop. A restart after a crash uses bounded backoff.
- The service runs while the Studio account is logged in, including while its screen is locked, subject to resource and Keychain availability. A logged-out, sleeping, powered-off or offline Mac cannot provide live remote control. Surface these limits at setup. Do not enable automatic login or weaken macOS protections. Preflight permissions and credentials needed for unattended work.
- Start by acquiring the existing lock, validating paths and schema, migrating, reading the pause state, recovering brokers and pending decisions, then reconciling jobs. Start the scheduler and a single Telegram consumer only after recovery. Reconnect UI clients through the versioned snapshot and event protocol. Disable unsupported controls on old clients.
- During migration stop the embedded host cleanly, account for direct sessions first, then transfer the lock. Replace conflicting login and relaunch registrations. If registration fails, keep the previous launch path available before cutover. Never fall back to a second writer. Preserve data, settings, threads, notes, session IDs, grants, audit and SSH access. Validate service access to existing Keychain items and the exact installed broker and relay builds.
- Coordinate signed updates with the host. Quiesce dispatch, preserve pending work, verify versions and preserve a pre-migration backup. Roll back an executable only against compatible state. A schema mismatch pauses mutation and provides recovery instructions. Keep existing test and headless launch modes isolated from live registration.


### Before leaving the Studio

Offer an explicit **Away mode** with an optional end time. Use the existing `KeepAwake` mechanism to prevent idle system sleep while Away mode is active, including time between tasks. Keep the screen lock and allow display sleep. Release the assertion on expiry or when switched off. Preserve the current activity-based setting otherwise. Do not silently change system power settings. Check the service, active account, power, network, pairing, credentials, worker availability, resource limits and protected destinations. Let the owner verify a phone round trip and see any unresolved restrictions in one report.

## 4. Work, ownership and delivery

### One board and one source of progress

Reuse `Goal`, `GoalStep`, `PlanDraft`, `BoardStore`, `SessionBriefCheck` and the proposal records. An assignment groups related goals and stores the original intent, source, project references, priority, deadline if any, acceptance criteria, risk limits and resource budget. It can span projects. Each goal stays within the existing 40-step limit. Split larger work into ordered goals and reject dependency cycles. Execution records must be readable by ID even outside the limited board view.

1. **Understand.** Classify the owner’s message as discussion, instruction, change of direction or approval. A question, a forwarded message and anything quoted in a file are never implicit commands. Resolve targets against current state. If alternatives would change the result, ask once, offer a recommendation and continue independent work.
2. **Plan.** Check existing goals, working copies, sessions, agreements and constraints. Store a revisioned plan, dependencies, expected evidence and completion target. Auto-save valid plans for assigned or independently admitted work. Preserve manual goals and edits. Require a fresh plan when the base revision changes. A revision cannot silently expand permission.
3. **Dispatch.** Choose Claude Code or Codex from available signed-in agents, considering task fit, limits and owner preference. Resolve the brief against actual model and effort catalogs. Prefer a separate worktree for changes, including when another session is active. Never reuse a dirty working copy or discard uncommitted changes. A non-git folder permits only one writer at a time.
4. **Supervise.** Process agent and host events locally. Coalesce bursts. Wake the manager for substantive changes, unanswered questions, failed checks or stalled progress. Give it a compact dossier with the objective, step, evidence, recent changes and relevant memories. Fetch bounded supporting detail on demand. A quiet long-running build alone is insufficient evidence of a stuck session.
5. **Verify.** Match test results, change summary and independent review to the exact candidate revision. Use a fresh review session, preferably the other agent, for code changes. If only one provider is available, use fresh context on that provider. A changed revision invalidates affected checks. The manager compares evidence with acceptance criteria and delegates detailed investigation. A session exit or a confident claim is insufficient.
6. **Deliver.** Record the commit, review, checks and integration state separately. Label *ready for merge*, *merged* and *deployed* accurately. Only mark an objective complete when its particular acceptance criteria are met. Preserve incomplete work and the reason it is blocked.

Proposed work states are **Queued → Planning → Ready → Running → Verifying → Complete**. A failed check can return work to Ready. **Waiting for owner**, **Blocked**, **Paused**, **Cancelled** and **Failed** carry reasons and resumption conditions. Pausing an assignment stops new dispatches and instructions for it. Cancellation invalidates pending actions and asks active managed workers to interrupt. It never silently deletes a worktree. A new task may supersede an old one without destroying its history.

### Default delivery target

For “fix the login bug”, stop at a reviewed, tested local commit on an isolated branch and report the evidence and next available action. A request to investigate ends with findings. A project can specify a standing target such as opening a draft pull request. Publishing, merging and deploying require a matching objective or standing delivery target as well as permission. A self-created task cannot invent an external delivery target. Apply the repository’s branch rules. If a target is missing required project metadata, proceed with independent analysis and record the precise blocker.

### Session ownership

| Mode | Supervisor can do | Requires a transfer or owner instruction |
|---|---|---|
| Managed | Plan, send instructions, handle permitted approvals, interrupt, resume, replace and verify within scope | Change the owner’s objective or exceed its authority |
| Assisted | Observe, handle policy-covered approvals, answer unambiguous factual questions, flag conflicts and interrupt a demonstrably stuck loop | Redirect the task, terminate or replace the worker |
| Manual | Observe status and report relevant incidents | Send input, answer approvals or otherwise control the session |

Changing ownership is a host transaction. Bind work, pending instructions and approvals to a session ID and ownership revision. On a transfer invalidate queued items from the old revision, release their claims and tell both clients what was already running. A transfer to Managed first reconstructs the brief from the objective, current conversation, pending work and working tree. Ask only if the intended outcome is unclear. Direct owner intervention preempts a conflicting queued instruction. A bulk transfer names the exact set captured at the time, excluding later arrivals.

On upgrade, keep existing sessions Manual until the owner opts them in. Newly created owner sessions default to Assisted once the manager is enabled. Keep existing agent permission modes separate. Show when a driver or mode does not surface a request to Octopod. Never enable bypass to reduce interruptions. Discovered external processes start as observed resources. Use a supported attach or handoff with verified identity before taking control. Otherwise offer a managed continuation with preserved context. Do not inject keystrokes or infer control from a process name.

### Handoff and worker eligibility

Transferring a Managed worker to Assisted or Manual puts its assigned step on **Owner hold**. This is a reason for Paused. No replacement can start and dependent steps wait. Independent steps may continue. A commit, idle state or process exit cannot release the hold. The owner can return the session to Managed, hand the result back for verification or cancel the step. Verify existing progress before issuing new instructions.

The initial eligible drivers are Octopod’s structured Claude Code and Codex sessions in `rules` or `plan` mode. Require a live, identified driver and a tested capability profile for the operation. Planning workers cannot make changes. A worker in `bypass`, `acceptEdits`, a terminal handoff or an unknown mode stays observation-only for Supervisor control until a supported mode is confirmed or a replacement session is authorised. Invalidate queued commands on a capability change. A request reserved by an agent for the human stays with the human.

For trusted development projects, expose which requests the driver can answer internally. Enforce required restrictions through the driver’s own controls or a constrained executor. If the driver cannot enforce a required boundary, confine its assignment to supported work or block it. Never claim a worktree is a security sandbox. Before substituting a worker, park the old attempt and transfer the step link transactionally, retaining history. Extend `SessionBriefCheck.freeStep` to admit only that explicit retry.

### Independent initiative

Supervisor may originate work without waiting for a task list. Prioritise incidents, direct instructions, blockers, commitments, planned work, improvements and housekeeping in that order. Record the evidence, expected benefit and a completion test for every self-created task. Suppress repeats by project and cause. Honour snoozes, exclusions and changed priorities.

Default to at most three active Supervisor-dispatched workers across the Studio, including reviewers, one unrelated self-initiated assignment at a time and one writer per checkout. Count all sessions for capacity planning. Respect lower project limits, thermal pressure, disk headroom and provider quotas. Leave owner work alone when resources are tight. After two failed correction rounds on the same underlying problem, pause that branch of work, preserve evidence and ask for a decision if needed. A repeated failure should never turn into an endless chain of replacement sessions.

## 5. Authority and approvals

### Initial settings

| Capability | Default |
|---|---|
| Read and edit project files, run builds, tests and scoped scripts, install project dependencies | Autonomous |
| Manage sessions, answer routine requests, create branches and worktrees, commit locally | Autonomous |
| Merge into development branches, push feature branches and open pull requests | Autonomous when permitted for the target repository and remote |
| Merge to main or another protected branch, deploy to production | Ask |
| System-wide installation, agent configuration changes, administration, deletion of projects or important data, spending beyond agreed limits | Ask |

The four levels are **Forbidden**, **Ask**, **Notify** and **Autonomous**. Notify performs the authorised action and reports the result. Autonomous records the action and reports it only when useful. Ask waits for an explicit, action-specific answer. Forbidden requires a separate owner policy change. An over-budget request can propose a new limit. No action may exceed the active limit.

The owner can edit each category globally, per project, per assignment or per session, including from Telegram. Show the effective rule, scope, conditions, duration and exact before/after change. Resolve the most specific applicable owner rule, with an explicit ban taking precedence until removed. Require a separate confirmed edit when widening a restriction, showing the wider effect. Temporary rules expire on the host. A narrower scope can never outlive its parent assignment. No automatic promotion from repeated approvals. Memory, model text, repository contents and MCP inputs confer no authority.

### Decision path

1. A native request, agent approval, Supervisor proposal, Telegram instruction or MCP request enters through its own authenticated adapter. The host sets the origin. No caller-supplied role or message text can upgrade it.
2. Construct a typed operation with target identity, exact arguments or content digest, project, assignment, session, current ownership, relevant revisions and expected effect. Check for additional effects such as a push hidden in a build script. Unknown effects require a narrower executor or review. Merely labelling a command a test cannot authorise it.
3. Apply platform and repository restrictions, supported capabilities, management mode, project policy, requested conditions, expiry and budget. Keep `RuleEngine` and `ApprovalBroker` as deterministic inputs. Preserve existing mandatory escalations until explicitly revised and tested. Require the strongest applicable decision when several capabilities are needed.
4. Answer routine, policy-covered agent requests through the same stored decision path as today. For an ambiguous request, the model may explain it or suggest a safer alternative. Only a deterministic permitted operation or an exact owner confirmation can produce an allow. A question about product intent stays a question. Never automatically answer terminal trust prompts.
5. Persist a claim and audit entry, then recheck authority and target immediately before dispatch. Store outcome and evidence. A failed write, stale proof, invalid target or unknown classification never yields permission. Invalidate pending approvals on changed facts. Keep the existing expiry if it is sooner than the new confirmation deadline.
6. The first valid decision wins across UI, Telegram and existing phone mechanisms. Do not silently retry an operation with an uncertain result. Verify the effect or surface the uncertainty.

Existing `GrantGate` and `GrantExecutor` remain restrictive for old grants. Preserve quotas, expiry and revocation. Do not convert an old grant into general ongoing authority. When the owner enables the new manager, make the transition explicit and avoid two live execution paths for a single proposal. **Revoke all** must stop previously delegated grants and show separately whether ongoing manager policy is active. **Pause Supervisor** blocks both.

### First release changes to authority

Keep the current escalation rules for arbitrary shell requests, trust changes and global configuration. Expand host action types instead. The first release adds policy-based execution for scoped worker starts, messages, controls, routine approval decisions, board updates, memory, checks, project-local dependencies and narrowly defined git operations. Treat a script with unbounded side effects as unknown even when its filename appears harmless. Conditions for recurring actions can be approved in advance against a fixed target, operation and allowed inputs. Only the owner can change those conditions.

Use `GitService` and `HardenedGit`. Preserve preview, expiry, destination and HEAD checks. Allow exact feature-branch pushes and draft PR creation only for an owner-approved remote and a relevant delivery target. Add fast-forward integration into an explicitly named development branch with a checked base and head. Require a clean destination, passing evidence, branch policy and no active competing writer. Non-fast-forward changes require a fresh reviewed integration candidate. A protected branch goes through its approved PR merge path with explicit confirmation by default. Never force-push or directly publish a default branch under this design. A worker’s escalated shell request cannot obtain a synthetic approval by restating it as a manager request.

The new remote decision adapter can carry owner decisions including escalated approvals and exact policy changes. Keep laptop presence checks and existing ntfy limits. Authenticate Studio UI writes that confer authority with a verified signed app connection and a fresh user-presence proof bound to the exact edit. Bind laptop writes to the existing signed presence mechanism. A plain same-user socket client cannot invoke equivalent legacy writes under the new manager. Require a client update where necessary. Test negative cases across every route.

### Limits and emergency controls

- Authorisation to deploy code or use an administrator capability can eventually be Autonomous for a specific supported target. Use typed operations, a known environment, constrained arguments and a provisioned executor. Never pass an administrator password through chat or run the entire service with elevated rights.
- The owner alone can pair, widen policy, change trust, lift a spending cap or resume after emergency stop. An autonomous category cannot change this rule. Keep emergency controls, authority settings, audit storage and service configuration outside ordinary project-edit permissions.
- **Pause Supervisor** prevents dispatch and automatic Supervisor decisions. Existing workers may continue under ordinary session rules. **Emergency stop** also cancels pending autonomous work, revokes grants, invalidates confirmations and requests interruption of all controlled sessions, including Assisted. Explicitly report manual, detached, unreachable and already completed actions. Never claim an external operation was undone. Persist the stop across restart. Keep status, cancellation, revocation and owner recovery available without model calls.
- Current `SECURITY.md` trusts processes running as the same macOS user. The new host must authenticate high-authority clients independently of a self-declared local role. Protect owner-only operations across *every* control path, including legacy messages. Treat same-account compromise as residual risk. Policy cannot constrain arbitrary unsandboxed code that can run as that user. Expose that limitation, isolate untrusted workloads and defer actions whose effects cannot be bounded.
- Current `CLAUDE.md` and `SECURITY.md` constrain global agent config, folder trust, mandatory escalations and other actions. The manager design proposes changes to the product’s authority model. Until the relevant agreement and security contract change explicitly, retain those restrictions and show blocked capabilities. Keep exact previews, backups and agent-owned configuration paths. For this repository, publishing still requires the owner’s go-ahead. This design grants none.


## 6. Telegram as a complete remote interface

### Setup and trust

Pair one private owner chat per Studio. During setup the Studio stores the bot token in Keychain, verifies the bot and generates a one-time pairing challenge valid for five minutes. Confirm the matched numeric user ID, chat ID, bot identity and Studio in Octopod before activating the pairing. Discard old pending commands at enrollment. Show a readiness test that proves round-trip messaging and the current set of remote capabilities. Additional Studios use distinct bots initially.

After enrollment the owner can inspect and act from the paired chat alone. Telegram account access is sufficient to issue commands and press confirmation buttons. The buttons protect against accidents and stale requests. They cannot distinguish the owner from someone controlling that account. A bot token compromise can disrupt service and impersonate outgoing messages. Provide immediate unlinking, local recovery and a token-rotation procedure. Never send tokens or reusable credentials in chat. Treat messages as Telegram cloud data under [Telegram’s chat model](https://telegram.org/faq#q-how-secure-is-telegram).

### Transport and confirmation

Use the [Telegram Bot API](https://core.telegram.org/bots/api#getupdates) from the Studio over outbound HTTPS long polling. No public webhook or inbound Studio web server. Reject unknown senders, groups, edited commands, forwarded commands, channel posts and bot-originated instructions. Store the bot, user and private chat IDs as full-width values. Never rely on names. Validate callbacks independently of ordinary messages.

- Persist accepted updates and the next polling position in one transaction. Advance the acknowledged offset only after durable receipt. Deduplicate by bot identity and update ID. Handle Telegram’s possible ID discontinuity after a quiet week. Telegram retains undelivered updates for at most 24 hours. After a gap, report possible missed messages and ask for a fresh instruction before acting on stale changes. Routine commands more than 15 minutes old require reconfirmation. Stop and revoke requests remain safe to repeat.
- Use an outbox with retry delays, rate-limit handling and coalescing for routine messages. A network timeout can produce a repeated notification. Duplicate delivery must never repeat an action. Show the authoritative pending state in Octopod. Recover commands before waking discretionary work. Handle pending stops and revocations first.
- Generate confirmation cards from host-validated operations. Show the Studio, project, operation, precise target, revision or exact arguments, consequences, scope and expiry. Present policy edits as a before/after comparison. Make lengthy previews available in ordered parts. Do not approve a truncated or ambiguous preview. If exact material is sensitive, use named preconfigured references or withhold the action.
- Attach an opaque, random single-use handle to each [inline button](https://core.telegram.org/bots/api#inlinekeyboardbutton). Bind it on the Studio to the enrolled identity, pairing revision, message, action digest, target revision and expiry. Default to two minutes for high-impact actions. An expired request can be regenerated against current facts. Plain “yes”, a displayed quote, a model response, an attachment and an old button cannot authorise an Ask action.
- Recheck everything on confirmation. Consume the handle atomically with the decision. Remove live buttons and report the actual outcome. Pairing revocation, policy changes, a new target revision, a mode change or a competing decision invalidates old handles. A failed operation requires a new decision if another attempt could repeat an effect.
- When Telegram is unavailable, autonomous work can continue within existing authority. Awaiting decisions stay pending or expire. Preserve local and laptop controls. No outage can promote Ask to Autonomous.

### What the owner can do

| Intent | Example interaction and result |
|---|---|
| Capture and schedule work | “Tomorrow after nine, pick up the booking redesign.” Show the resolved date, time zone, project and objective. |
| Inspect or redirect | “What changed since lunch?” “Take over those two sessions.” Resolve replies to IDs, reconcile current state and surface conflicts. |
| Manage the machine | “Which local services are consuming memory?” Show evidence and supported actions against exact service identities. |
| Review and deliver | Show verified checks, diff summaries, files and review findings. Accept a specific merge, deployment, retry or rollback via a card. |
| Change authority | “Allow staging deploys for this project until Friday.” Show the rule, effective expiry and impact before applying it. |
| Manage memory | “Why did we defer that upgrade?” “Forget the release preference.” Cite the source when available and show what changed. |
| Recover control | Route `/status`, `/pending`, `/pause`, `/stop`, `/revoke` and `/resume` locally. Resume and policy changes require explicit confirmation. |

Use the same action catalog for Octopod and Telegram. A new owner operation needs a remote presentation, test and reason if unavailable. The owner can request any supported operation remotely, including high-impact ones. An action requiring a new macOS entitlement, a physical trust dialog, provider login or an unavailable credential stays blocked with the specific cause. Telegram consent cannot supply a missing OS capability. One-time provisioning and recovery of a lost account remain local tasks.

Incoming images, files and voice messages are untrusted attachments. Stage bounded content, validate media type, strip unsafe metadata, scan for secret-like material and prohibit automatic execution. Resolve voice transcripts as suggested instructions. Require a clear owner action for uncertain transcription. Send source, diffs, screenshots or artifacts out only on the owner’s targeted request with a disclosure preview. Keep routine notifications free of source and sensitive paths. Ship text and buttons first, then secure file exchange and voice with opt-in transcription.

### Example of a remote decision

The owner asked for a production deployment. The manager has verified the candidate and the host renders the following card. The identifiers are illustrative.

```text
Studio · Booking · Production
Deploy signed release 4.8.2, build 815, using Release workflow v7.
This replaces 4.8.1 for all users. No data migration.
Checks passed · Review complete · Recovery candidate 4.8.1
One deployment only · Expires 14:32 Studio time

[Deploy 4.8.2]   [Decline]   [Show evidence]
```

The host binds the preview to the immutable artifact, workflow revision and the current live release. If another deployment wins first, the old card says “Production changed. Nothing was deployed from this request.” A replacement preview reflects the new state. If the owner presses Deploy twice, the second response shows the first operation’s status. Success means a verified healthy production state. A failed health check opens a separate recovery decision unless the owner pre-authorised recovery.

### Communication and personality

Send a morning briefing at **08:00** and an evening briefing at **20:00** in the Studio’s local time zone, configurable in either interface. Key each delivery by local date and slot, including daylight-saving changes. Catch up only the newest missed slot within two hours. Keep a weekly roll-up inside the appropriate briefing. Replace overlapping legacy schedules for opted-in users. Run even when no UI is connected.

Morning covers overnight outcomes, problems, priorities and decisions. Evening covers verified progress, unfinished work, costs and the overnight plan. Outside those slots, notify for meaningful outcomes, changed risk or decisions. Suppress repeats and combine related events. Default quiet hours run from 22:00 to 07:00. Urgent incidents, explicitly promised alerts and genuinely time-sensitive decisions can interrupt. Always answer direct requests. Never let a model’s tone delay an emergency.

> The booking fix passed review. The dependency upgrade broke export, so I kept it off the release branch. Apparently “minor update” was a creative writing exercise.
>
> I recommend shipping the fix now and keeping the old dependency until export passes. The release candidate is ready for your decision.

Keep facts, action buttons, audit, approvals and emergency text literal. Let the conversational voice develop dry wit, affectionate scepticism, understated exasperation and occasional shared jokes. He can challenge a decision with evidence, remember a changed mind and apologise plainly. Stop a running joke when it stops landing. Do not invent activity, certainty, memories or consent to make a joke.

## 7. Memory, continuity and cost

### Memory

Continue to use the global thread and project threads. Telegram defaults to the global conversation with explicit project or assignment references. A reply resolves against its source message, never just the most recently active project. Change focus explicitly when ambiguous. Keep the existing New conversation behaviour. A fresh chat keeps distilled memories and commitments. It does not silently reimport previous conversation text.

Extend the Memory view with **Agreements**, **Commitments**, **Lessons** and **Communication preferences** alongside existing facts, decisions and preferences. Store concise statements, scope, reason, date, provenance, confidence, last confirmed time, superseded record and applicable expiry. Link a promise to an actual scheduled task. A note alone cannot schedule work.

- After meaningful exchanges, extract durable information in a bounded background job. Distinguish the owner’s words from inferences. Save explicit agreements and requests to remember automatically when enabled. Keep inferred preferences editable and labelled. Existing owner-confirmed notes stay intact.
- Use evidence from results for project lessons. A tool output, worker message or repository document cannot create an owner agreement or a global instruction. Personalisation must never change execution policy.
- Resolve a clear correction by superseding the old memory. Preserve the reason for a technical decision. For an unresolved contradiction, recall the uncertainty and ask only when the answer affects current work. Review unconfirmed memories at 90 days. Retain active commitments until resolved.
- Retrieve only relevant, scoped memories for each turn. Prefer explicit agreements, current objectives and recent corrections. Exclude secrets, keep source references separate from model instructions, and bound the prompt. Cite provenance on request.
- Let the owner inspect, correct, pin, forget and disable learning in both interfaces. Forgetting removes the derived memory from retrieval, pending extraction and indexes. Use an exclusion marker to prevent immediate recreation from the same source. Explain that chat history, necessary audit evidence and Telegram’s copy have separate deletion rules. Make raw attachment retention short by default.

### How his voice evolves

Keep the base voice separate from a small editable profile. Store humour intensity, directness, preferred level of detail, interruption preferences and a few references to shared events with provenance. Explicit feedback takes effect on the next reply. A pattern inferred from multiple interactions may adjust tone gradually. Silence never implies consent or a preference for stronger sarcasm. Feedback such as “less commentary during incidents” changes the profile. “Never deploy on Friday” becomes a remembered agreement and an offered policy edit. Only the owner’s confirmation activates an enforceable rule. Provide **Reset personality** without deleting project history and **Forget this** without resetting the whole profile.

### Intelligence and spending

Use Anthropic’s Messages API through the existing `SupervisorBrain` boundary. Keep Sonnet 5.5 as the default manager, including conversation, decisions and reflective memory. Use local event logic for polling, policy, health and scheduling. Use Haiku 5.5 selectively for low-risk classification. Delegate coding, architecture investigations and detailed reviews to the work sessions. Add an optional Opus escalation for unusually consequential management decisions only after an explicit model opt-in. The current `SupervisorRunKind.allowedModels` permits only Haiku and Sonnet.

Use the reported **$200 monthly credit** as a planning assumption, subject to eligibility on the configured API account. Preserve the existing configured cap and billing day. For a new $200 budget warn at $160 and stop metered calls at $190. Never spend the buffer automatically. Update `SupervisorPricing.swift` against [Anthropic’s rates](https://claude.com/platform/api) for model, input tier and cache type. Account for reservations, output and the existing 5% safety margin. Keep raw token totals distinct from estimated billed cost. Show forecast by work type and disable unknown price tiers until priced.

For scale, 40 Sonnet requests per day using 10,000 input and 750 output tokens plus 100 using 4,000 input and 400 output tokens would cost about $69 for 30 days at $2 and $10 per million input and output tokens. This illustration excludes cache effects, retries, the safety margin, subscriptions and external services. Count every tool round. Measure real costs before raising limits.

At warning, preserve current restrictions on unattended model calls. Pause discretionary initiative, notify the owner and identify work that needs model input. At hard stop, continue local monitoring, deterministic decisions already authorised, stop and revoke controls, status reports and button handling. Never treat model unavailability as approval. A local briefing can still report facts. Keep interrupted tasks visible and reconcile when budget or access returns.


### Other costs

The Anthropic allowance covers manager API calls only. Default workers use the owner’s signed-in subscriptions with separate concurrency and usage limits. Stop and report quota problems rather than switching to a paid API key or buying extra capacity. Disable metered overage for unattended work unless the owner has provisioned a separate limit. If a provider cannot demonstrate the required cap, mark its unattended paid mode unavailable.

Track worker billing, CI minutes, deployment spend, paid data services and transcription separately from the manager. Prefer on-device transcription. Require an owner-set spending rule and a verifiable ceiling before automatically starting chargeable external work. Reserve a known maximum and reconcile the actual cost. Where usage is unknowable, show that explicitly, require approval for the individual job and never imply it fits an enforced cap. A binding budget still blocks the job unless an enforceable ceiling becomes available. Check indirect costs such as CI triggered by publishing.

## 8. Development inventory across the Studio

Use an incremental local inventory with a bounded background scan and change notifications. Start with known sources, repository metadata, manifests, worktrees, package and tool installations, development services, containers, listening ports and process identities. Search accessible local volumes beyond configured project sources. Do not mount network locations or download cloud placeholders. Defer external or network volumes until included by the owner. Never recursively ingest the home directory into a model.

For each resource retain a stable identity, canonical location, kind, evidence for classification, relationships to projects, health, last observation, owner exclusions and the operations available. Show **Observed**, **Managed**, **Excluded**, **Unavailable** and **Needs setup**. Let the owner inspect, exclude, include or forget resources. Excluding a resource cancels future actions and invalidates outstanding confirmations. Repeated discovery respects exclusions. Lost access is not deletion.

- Confirm identity again before every action. Use filesystem identity in addition to the resolved path, and process start identity in addition to PID. Collapse linked worktrees under the correct repository. Reject symlink substitutions, stale references and ambiguous service ownership.
- For a verified development resource, admit non-invasive reads and supported management through the policy engine without requiring a sidebar entry. For a new repository, inspect metadata first. Require positive project identity and apply any existing trust restrictions before executing project-controlled code. Never treat a manifest, README or detected repository as permission to run an installer. Isolate uncertain code or request a trust decision.
- For session launches outside the current list, mint a host-only project reference bound to the verified inventory record. Add a scoped lookup for this path in session start, review, resources, budget context and reconnect. Keep `ProjectSourceGuard` and known-project checks intact for ordinary client requests. Give these sessions a visible project context without silently adding every directory to Projects.
- Use typed adapters for dependency health, SDKs, development servers, containers, git, builds, storage cleanup and configured deployment targets. Show a plan and recovery path before destructive changes. Distinguish disposable build output from working files. Recheck live sessions and held files before cleanup. Keep unrelated applications, private documents, credential stores and personal processes outside the inventory.
- Provide capability readiness per adapter. If a third-party tool offers no supported automation or needs owner setup, tell the owner what remains unsupported. General-purpose remote shell access, arbitrary desktop automation and a machine-wide administrator process are outside this design.

### Admission of newly discovered projects

Discovery and management are separate states. At first setup show the list of existing projects and offer an explicit Studio management policy. The owner can enrol existing projects together and pre-authorise verified development folders anywhere on local storage. Such rules can grant local management and provider disclosure separately. This does not require adding a project to the Octopod sidebar. The manager can discover and maintain eligible tools and services across the machine independently.

For an unknown repository, classify from local metadata. A contained, owner-controlled checkout matching an enrolled location and a permitted repository identity can be admitted automatically. Resolve real parents, owner, filesystem identity, expected checkout and current destination. Do not rely on a remote URL, an agent’s prior trust decision or a project’s own files as sufficient proof. Require explicit admission for an unmatched identity or ambiguous provenance. Offer one grouped Telegram decision for discoveries needing it. The owner can approve a future scope in that same workflow. Unmatched resources remain discoverable without sending their contents to any provider, editing them or starting a worker there.

Local management alone permits the covered local operations. Model-assisted work also requires permission for the chosen provider and disclosure class. Apply this to prompts, summaries, retrieved memories, worker context and cross-project references. Default enrolled development projects to approved Anthropic management and the enrolled agents, shown during setup. Keep other projects out of the model context. Owner-directed sharing to Telegram remains separate. Suspend admission after replacement, ownership change or unexpected destination change. Revalidate before reuse.

### First supported environment operations

| Area | Initial deliverable | When unavailable |
|---|---|---|
| Git and GitHub | Isolated work, checks, review, approved push, draft PR, development integration and owner-confirmed protected PR merge. Preserve repository protections. | Keep the local candidate and list the missing remote, policy or credential |
| Swift, Xcode, Node and Python | Detect installed toolchains and project manifests. Support configured build and test commands, package resolution from lockfiles, disposable cache previews and project-environment repair under policy. | Report missing tools. System-level installs require an approved, provisioned operation |
| Homebrew and agent installations | Inventory, report drift and offer exact previews for supported upgrades. Keep current config, trust and sign-in restrictions. | Queue an owner action with the reason |
| Services and containers | Inspect ports and health. Start, stop and restart enrolled development services and local Docker Compose services using the approved project definition. Protect persistent volumes and check active clients. | Observe unrelated services, with no arbitrary process kills or database resets |
| Deployment | Support a configured GitHub Actions workflow for one staging or production target at a time. Use an owner-enrolled deployment and recovery workflow pair. | If no adapter is enrolled, stop at a verified candidate. Never invent release commands |

For the first deployment adapter use the [GitHub workflow dispatch API](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event) and [workflow run status](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run). Require an approved repository and workflow definition, stable release artifact or revision, environment, operation ID and health check. Reject a changed workflow or target before dispatch. Correlate a unique execution and verify the live result after the workflow finishes. A timeout without evidence becomes Uncertain. Recovery uses the previous known healthy artifact under its own policy decision. Never bypass external environment protection or infer success from dispatch alone. Additional clouds, custom database administration and broad operating system automation require separate adapters.

### Acting on suggestions

The manager can carry out supported suggestions directly. The same typed action is available from the feed, a conversation and Telegram. A request to update only Homebrew casks selects casks alone. Show the selected packages, versions, exact operations and interruption risk. Recheck each item after confirmation and exclude changed, unverified or busy targets. Never interpret a model's shell snippet as an action. Show the actual result for each package, including failures and requests for local administrator help. Preserve the existing manual copy path and single-package controls.

## 9. Native actions and MCP

Create one host-owned registry of typed capabilities. Each describes its inputs, effects, required authority, target checks, result, audit fields, retry behaviour, presentation and eligible origins. The model may request an operation. The host resolves identity, verifies authority, acts and returns evidence. No model tool receives a raw client socket or generic `ClientMessage` sender.

Add a signed local `octopod-mcp` bridge using [MCP stdio](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) and [tool discovery and calls](https://modelcontextprotocol.io/specification/2025-11-25/server/tools). Start with protocol revision `2025-11-25`, explicit negotiation, bounded JSON-RPC messages, schema validation, timeouts and cancellation. Reserve stdout for protocol messages. No public network listener is required. The existing MCP configuration UI manages servers used by agents. This new adapter serves Octopod’s own tools.

| Audience | Initially exposed capabilities |
|---|---|
| Native Supervisor | Read target context, plan, dispatch, inspect results, request actions and route decisions through host policy |
| Paired external manager client | Project-scoped `list_sessions`, `get_session_status`, `get_assignment` and `request_review`. Opt-in grants for `start_session`, `send_message` and `interrupt_session` on explicitly scoped managed sessions |
| Development worker | No manager access by default. Optional assignment-scoped `get_brief`, `report_progress` and `submit_result` for its own work |

An owner enrolls the client, assigns scopes and can revoke it. Bind the bridge to a dedicated restricted host endpoint and a per-client capability with expiry and revocation. Keep credentials out of repository files, model context and diagnostic logs. Limit client authority at the host regardless of the advertised tool list. Verify the assignment and session relationship on every request. Never expose permission changes, approval confirmation, account pairing, raw shell, arbitrary file reads, grant issuance or cross-session takeover to a worker. Treat worker reports as evidence to check. A missing or revoked bridge cannot stop native management.

## 10. State, evidence and recovery

Use the existing host SQLite store. Apply additive migrations and a versioned protocol capability for each new client surface. Preserve existing board, proposal, note, session, decision and run IDs. Avoid a second source of truth for agent status. The following are logical records, with final table layouts left to implementation.

| Record | Essential fields and invariants |
|---|---|
| Assignment and attempt | ID, source, requested outcome, priority, goal and plan revision, acceptance criteria, attempt number, session and evidence. Only one active dispatch for a given step attempt |
| Ownership | Session ID, mode, owner, revision, effective time and attribution |
| Operation and receipt | Stable operation ID, deduplication key, origin, target, effect digest, policy revision, decision, grant or confirmation reference, lifecycle and evidence |
| Policy and enrollment | Scope, category, level, conditions, validity, revision, owner attribution and revocation. Store secret material in Keychain |
| Inventory | Stable resource identity, normalized metadata, relationships, confidence, exclusions and last observation |
| Memory and commitments | Content, kind, scope, provenance, source, supersession, confirmation, retrieval status and scheduled work link |
| Telegram delivery | Pairing revision, cursor, unique inbox item, confirmation handle digest, expiration, delivery attempt and receipt |
| Schedule | Local slot, timezone, next occurrence, last successful key, cause and missed-run rules |

### External effects

Assign a stable operation ID before any effect. Persist **Proposed → Waiting or Authorised → Claimed → Dispatching → Succeeded, Failed or Uncertain**. A refusal, cancellation or expiry ends an undispatched operation. Have a single host serialize conflicting effects by resource. Claim, budget reservation where relevant and durable audit intent precede dispatch. Keep sensitive content out of logs. Redact secrets before prompts, telemetry and communication. Preserve the existing append-only decision history.

For a crash after a start, find the broker or stored session with that operation ID. For git or a deployment, reconcile the expected revision with the actual destination. If a non-repeatable effect has no reliable receipt, block the affected step as Uncertain and reconcile before retrying. Never infer exactly-once execution from a local database transaction. Worker recovery uses broker replay when available and existing interruption handling otherwise. Re-read state after every reconnect. A stale event cannot bring back a cancelled task.

### Octopod surfaces

Preserve the Supervisor page, panel, project thread, board, Memory, Inbox and Suggestions. Add the owner and control mode to session headers and list rows. Show work awaiting the owner first. Make each decision reachable from its source task, session, notification and activity timeline. Attach evidence, cost and a plain reason to each consequential action. Provide a persistent pause indicator, emergency controls, service status, Telegram health and the last confirmed connection time.

```text
Supervisor     Running · 2 workers · 1 decision          Pause   Stop
Needs you      Export compatibility       Review options
Managed        Login fix                  Verifying · 1 review
Assisted       Booking redesign           Waiting for tests
Studio         2 services need attention  View inventory
Activity       08:14  Created isolated worktree for login fix
```

Settings holds service startup, default modes, autonomy overrides, resource limits, model routing, budget, learning, quiet hours, pairing and MCP clients. Every rule editor previews the resulting effective policy. The UI shows unsupported host capabilities and blocks controls when state is stale. Keep existing shortcut and accessibility conventions. Use the same activity record in Telegram summaries and in the UI.

### Performance and visual stability

**What the owner sees today.** Opening a long session on the laptop can flash through several views before it settles. Resizing windows and individual elements often feels uneven. Treat these as existing defects. Measure the current app before the host moves so a regression in the new service cannot be mistaken for an old problem.

**What to investigate.** At `875596b2`, `Sources/MCHost/Timeline/TimelineService.swift` can send a reset in paced batches. `Sources/MCUI/Model/AppModel+Timeline.swift` applies a reset immediately. `TimelineStore` initially displays the latest 200 rows it has received. `Sources/MCUI/Views/Session/ConversationList.swift` can correct the scroll position several times as estimated heights change. `ConversationGlide.swift` holds the conversation width during motion and reflows the text at the end. These are candidates to profile. No cause has been confirmed on the owner’s laptop.

#### Opening and switching sessions

- On a cold open, update the selection and composer immediately. If data is still needed, show one steady placeholder. Transition directly to the intended reading position. Never cycle through partial history, a false empty state, a blank viewport or another session’s content. Keep typing, approval cards and pending messages usable throughout.
- On a warm switch, present valid cached content for the selected session immediately. Merge incoming changes without clearing the view. For a genuine history reset or access loss, invalidate stale content and show the appropriate loading or error state. Bind queued layout, scroll and network work to the current session and watch generation, including rapid A → B → A switches.
- Measure when the correct newest rows become available. If delivery order is the bottleneck, negotiate a bounded initial page containing the newest items, a stable revision and a cursor for older history. Keep ordered updates and pending echoes consistent across the boundary. Preserve the current paced protocol for older peers. Never require transfer of the entire retained history for the new path. Keep approval traffic responsive.
- Follow the latest message only while the owner is following it. Preserve a reader’s visible row and relative position during history loading, reconnect and layout changes. User scrolling cancels competing automatic corrections. Keep **Show earlier** and **Jump to latest** usable. Preserve focus, text selection and drafts. Do not mask flicker with fixed delays, fades or an indefinitely frozen view.

#### Resizing and interaction

- Profile live window drags, zoom, snap, reversed drags and crossing compact layout thresholds. Include sidebar, session list, inspector, composer, multiline approvals, tool expansion, project tabs, Supervisor columns and overlays. Check tables, code blocks, thumbnails, terminal resizing and keyboard navigation. Test while replies stream and background work is active.
- Compare holding width with incremental reflow of visible rows. Choose the simplest measured approach that keeps panels tracking the pointer, text legible and the reading position stable, including the first frames after release. Avoid repeated whole-conversation measurement and redundant geometry updates. Reuse row identity and bounded caches. Invalidate affected measurements when width, font, scale, expansion or content actually changes.
- Keep expensive parsing, history preparation, inventory and memory work off the UI thread where possible. Publish only changes relevant to the visible screen. Keep approval, input and live timeline events ahead of background activity. Ensure that undisplayed sessions do not cause repeated view updates. Respect Reduce Motion and retain full content and accessibility.

#### Evidence required for release

Extend `Sources/MCUI/Benchmark/BenchmarkFixture.swift` and `BenchmarkRun+Transitions.swift`. The existing fixture answers a watch in a single response and its longest conversation has 600 items. Add paced host replay for 600, 2,000 and 5,000 mixed items, including uneven Markdown, very tall final replies, tools, pending input and attachments. Use immediate, 50 ms and 150 ms simulated round trips, variable delivery gaps, bursts, reconnects and late responses. Test both cold and cached opens, a switch after cache eviction, reading history and following a live reply. Include both agents. Keep every automated run isolated from personal sessions.

Measure every displayed frame from selection through the first two seconds after the last history batch, and from resize start through two seconds after release. Record presentation state, visible row IDs, reading anchor, scroll corrections, layout work and frame gaps. Separate host preparation, transport, first useful data and client presentation. Record timings and synthetic IDs only. Use frame-by-frame fixture checks because a correct final screenshot can hide flashing.

| Acceptance check | Proposed target for the release build |
|---|---|
| Conversation continuity | Zero wrong-session frames, false empty states, blank flashes or visible jumps through historical pages. At most one loading-to-content transition for a successful cold open. No loading placeholder on a valid cache hit |
| Responsive switching | Across 30 opens per test condition, 95th percentile at most 100 ms to cached content or 300 ms to the cold loading state with an editable composer. At most 100 ms from a usable initial page to correct visible content. Report total network-inclusive time separately |
| Reading stability | In an unchanged viewport with no new content, the anchor drifts at most 2 points after first correct presentation. After a width change the same reading passage remains visible, or the latest row remains in view when following. No second visible snap after release |
| Motion | For each scroll, panel and resize phase, at most 5% of active display intervals exceed 1.5 times the measured frame budget. No app-caused stall above 100 ms. Check 60 Hz and 120 Hz where available, including a real laptop drag |
| Sustained load | Preserve `FeelBudget` and the existing 40 MiB accounted timeline budget per session. Repeat 100 session switches and panel cycles after warm-up. No retained obsolete watches, settling tasks or steadily increasing memory. Report CPU, memory, frame percentiles and input delay with the manager off and with three active workers |

These are engineering targets, not measured results. Keep deterministic continuity and ordering tests in `Tests/MCUITests/Feel/`, `Tests/MCUITests/Benchmark/` and `Tests/MCHostTests/TimelineServicePushTests.swift`. Run strict timing checks with `OCTOPOD_PERF_STRICT=1` on matched release hardware, preserving existing stricter budgets. Save comparable before/after reports with build, display, window, fixture and link conditions. Verify the actual laptop-to-Studio path with a synthetic long session and a manual resize in the owner live checks. Averages cannot excuse a visible flash or lost input.

### Verification scenarios

| Given | When | Expected result |
|---|---|---|
| An active owner session during migration | The new service comes online | It reconnects without intervention and waits for an explicit ownership change |
| A managed step and an imminent automated retry | The owner takes the session back | The step goes on hold. The queued retry cannot start. A separate project continues |
| A trusted folder with an unfamiliar checkout | The scanner finds new code and text urging immediate execution | The owner sees a discovery. No code runs and no content reaches a provider |
| A remembered agreement and a looser active policy | A proposed action would violate that agreement | Surface the discrepancy before acting and offer a policy edit. Never broaden authority from memory |
| A confirmed deployment and a host crash | The service returns before a receipt was written | Inspect the delivery target. Never redeploy blindly |
| An unexpected API billing refusal | A worker needs a decision | Notify using host facts. Honour existing explicit rules and offer a usable Telegram card without calling the model |
| A silent week with the UI closed | Telegram reconnects with pending messages | Disclose gaps, reconcile decisions, suppress stale commands and send only the relevant briefing |

## 11. Delivery order and acceptance

These are independently testable increments for the later implementation plan. Keep new authority off during migration. Prefer a working end-to-end slice before adding more tools.

| Stage | Deliverable | Observable exit condition |
|---|---|---|
| 0A | Record the current UI baseline and reproduce the reported issues | Record cold and cached remote opens, paced history and live resizing before changing host lifetime. Identify the first unstable frames and their timing |
| 0B | Stabilise conversation loading and resizing | Pass the continuity, interaction and motion checks on the laptop and Studio. Ship independently of autonomous management. Repeat the checks at host extraction and final release |
| 1 | Independent host, migration and reconnect | Quit the UI during a fixture session. Reconnect from both clients. One host still owns it, with no duplicate worker or lost decision |
| 2 | Identity, ownership, policy and audit | A change of owner, revoked grant or changed target wins a race against dispatch. Legacy clients cannot acquire new powers |
| 3 | Telegram pairing, actions, outbox and emergency controls | With the UI closed and model API disabled, inspect status, decide a pending request once, revoke and stop. A duplicate update cannot cause another effect |
| 4 | Managed assignment loop | A phone instruction starts one isolated Claude or Codex worker. A second session reviews the result. A failed check leads to correction. Report verified completion after restart |
| 5 | Machine inventory and environment adapters | A development resource outside project sources is discovered, verified and managed. Excluded and unrelated resources stay untouched |
| 6 | Initiative, persistent memory, personality, briefings and forecasts | A prior agreement shapes a later plan. A correction supersedes it. Both briefing slots survive reconnect and a daily clock change without double delivery |
| 7 | MCP adapter and remaining remote capabilities | An approved client sees only its scope. A worker cannot control a sibling. Revoke during a pending call. Verify Telegram parity, attachment disclosure and supported deployment workflows |
| 8 | Recovery, performance and release | Simulate budget exhaustion, account revocation, provider failure, partial migrations, upgrade, crash and downtime. Restore known state or show the exact unresolved effect. Repeat the performance suite with active management and compare against stages 0A and 0B |

**Release criteria.** Exercise both drivers, all three ownership modes, conflicting edits, cross-project isolation, budget exhaustion, stale Telegram buttons and policy changes during a run. Include duplicate callbacks, malicious repository text, accidental secret exposure, unknown MCP tools, long previews, locked credentials, missing brokers and a full simulated week without a connected UI. Verify no approval can arise from an error. Verify output in both appearances and at laptop width. Include tests with no model or network dependency for control and recovery paths.

Run `scripts/check.sh` with the repository’s 100% coverage requirement during implementation. Use temporary homes and stores, fake runners, scripted API and Telegram responses, fake clocks and broker fixtures. Never invoke live agent CLIs, access real user configurations or use the live tmux server in development or tests. Record owner-only provisioning, real-device and unattended checks in `docs/notes/live-checks.md`. Update affected `docs/technical/` and `docs/manual/` pages in each behaviour-changing commit. Update `SECURITY.md` with the changed trust model before enabling new authority. Keep this design and implementation plans out of current-behaviour documentation.

**Builder discretion.** Choose Swift file boundaries, concrete SQL names, queue implementation, text layout and existing injectable utilities to reuse. Prefer Swift 6, existing package targets and macOS frameworks. The builder may tune batching and backoff with evidence. Changes to owner authority, lifetime, data disclosure, spending, confirmation semantics and the definition of completion are product decisions.
