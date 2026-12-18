# Supervisor Manager

> This area is being rebuilt. See the [design](../superpowers/specs/2026-12-16-supervisor-manager-design.md) and [implementation plan](../superpowers/plans/2026-12-16-supervisor-manager.md).

## Authority and state

`Sources/MCProtocol/DevelopmentManager.swift` defines `ManagerState`, `ManagerCommand` and `ManagerAssignment`. Clients use `manageSupervisor` and `managerState` only when the host advertises `developmentManager`. A read subscribes the outbox until disconnect. `Sources/MCUI/Model/Supervisor/AppModel+Manager.swift` and `Sources/MCUI/Views/Supervisor/ManagerView.swift` own the controls. Manager starts off.

`ManagerView` uses a single-selection SwiftUI sidebar. Sessions opens first and shows the permission mode and effective supervision for each row. **Edit exceptions** reveals the ownership controls. Work, Memory & updates and Activity stay visible. A collapsed Advanced section contains Authority, Studio, Services, Deploy and MCP. Up and Down move through visible destinations. Right expands Advanced. Left collapses it, returning to Sessions when the selection was inside. The header keeps the mode, interrupted update and emergency controls outside the scrolling detail.

Selecting a pane changes local state only. The sheet owns the assignment and authority drafts. It keeps visited Studio, Services, Deploy and Memory forms mounted to preserve their edits. Inactive forms are disabled and hidden from hit testing and accessibility. The sheet holds the nonsecret `ManagerMCPView.Scope` draft until the Manager revision changes. Leaving MCP removes the view so its `onDisappear` clears the signing key and reveal state. Changing Manager revision or automatic update support invalidates a policy review even while Authority is hidden.

`Sources/MCUI/Views/Supervisor/ManagerWork.swift` presents the current mode and the next step for one [Studio checkout](studio-inventory.md). Off, paused and stopped states point to the existing header action. The assignment editor appears only for an active Manager with an eligible selection. Work keeps assignment history, owner holds, pending approval reminders and health warnings visible independently of project setup.

`Sources/MCHost/Engine/HostEngine+Presence.swift` verifies a proof over the exact command and revision. The Studio uses a separate presence key under the host's manager-approvals directory. The local client must be the same executable with matching code identity. Local pause and stop can only narrow authority. Remote writes require the enrolled laptop proof. Telegram uses the separate [paired transport](telegram.md), exact action previews and expiring callbacks. `HostEngine+Telegram.swift` checks the state revision again, re-reads pending decisions and routes one-time answers through `decide`. Incomplete text, sensitive records, plans, questions and forms do not get an allow button.

`Sources/MCHost/Supervisor/ManagerJournal.swift` reads a bounded JSON row from `manager_state`. It compares revisions, applies mutations and writes the new UUID, owner memory provenance and an activity row inside one SQLite transaction. `manager_activity` records host event labels. No model supplies an approval, user identity or capability. `HostEngine+Manager.swift` validates controls. A global ban dominates project overrides.

## Jobs and sessions

`Sources/MCHost/Engine/HostEngine+Dispatch.swift` serializes scheduler ticks. It admits eligible Git projects and [inventory resources](studio-inventory.md), limits running jobs, and serializes jobs for one project. `BoardStore` saves implementation and review steps. The durable dispatch claim precedes the external session start. An uncertain claim is blocked on restart. The internal assignment ID never comes from an ordinary start request.

`ManagerTask.listEntry` in `Sources/MCProtocol/DevelopmentManager.swift` reads one-based `after=` references in lists only. The host checks every reference against earlier entries before resolving it to a durable assignment ID in the journal transaction. Forward references, duplicates and cycles fail. A queued job keeps its prerequisites in the journal. Both periodic and MCP-triggered dispatch wait for every referenced job to complete review. Missing, blocked or cancelled prerequisites block the child. No repository access or changes propagate along an edge.

`ManagerOffer.proposalCommand` treats a final `/list` block as a single proposal. A malformed header with surrounding whitespace cannot fall back to its last command. Both clients resolve project names before displaying the complete preview. `ManagerTask.distinct` compares project, worker and objective independent of ordering constraints. `HostEngine+Telegram.swift` reads `/job` status directly from the journal without a provider call. `/status` reserves space for all 32 IDs and bounds titles by UTF-16 length.

`Sources/MCHost/Supervisor/Board/BoardStore.swift` reads an assignment goal by ID. The dispatcher records the board revision and advances it with each session link. Linking and completion compare the expected revision inside the write transaction. An intervening manual edit invalidates the assignment. A changed plan cannot be marked done by the older worker.

`HostEngine+Sessions.swift` binds ownership and rechecks the claim across driver startup. A worker runs under rules in a worktree. A reviewer runs in plan mode, comparing its base and candidate revisions. Manager checks the branch, clean status, reviewer verdict and recorded test calls. The test check recognizes a limited set of command summaries. It does not attest a test environment, deployment or CI run.

### Automatic session supervision

`ManagerState.control(of:)` requires an enabled Manager and an unrestricted structured Claude or Codex session. `ManagerJournal.load` sets `managesAllModes` for current and upgraded journals. An older Studio omits that field, so the client keeps its Plan and Rules limitation. A current Studio supervises all four modes without changing agent permissions. An explicit `owners` entry wins after these checks. Missing entries inherit Managed unless a live or held assignment needs its own binding. Pause and stop keep the mode visible but prevent automatic action. Disable removes managed bindings, retains Manual and Assisted exceptions and holds unfinished jobs.

`ManagerJournal.load` sets `automaticSessions` in memory for current and legacy journals. An older Studio wrote Assisted for both owner choices and ordinary starts. The host preserves both. Loading or creating an ordinary session neither enrolls it nor writes an ownership entry. `Sources/MCHost/Engine/HostEngine+AlfredHealth.swift` projects inherited modes into the outgoing `owners` map for older clients. A newer client receiving no `automaticSessions` flag from an older host treats missing entries as Manual.

`ManagerView.sessions` and confirmed Telegram `/transfer` use `ManagerCommand.transfer`. A transfer cannot create an assignment, admit a checkout or resume `ownerHold`. `Sources/MCHost/Engine/HostEngine+Grants.swift` still requires a stored Managed binding for standing grant controls when Manager is active. Inherited supervision supplies no such binding. Approval automation reuses `PhoneScope.mayApprove` for narrow routine test commands. It cannot change a permission mode.

`HostEngine.managerOwnerInput` preserves ordinary supervision on owner messages and interrupts. An intervention on a managed assignment moves the worker or reviewer to Assisted, or Manual when ineligible. `ManagerState.transfer` suspends its active job and removes the session’s MCP grants when leaving managed control. See [review and recovery](alfred-review-recovery.md).

## Services

`ManagerCommand.service` uses the [Compose adapter](studio-inventory.md#compose-adapter). It requires a locally managed checkout and explicit owner actions. `Sources/MCHost/Engine/HostEngine+DevelopmentServices.swift` persists the claim before dispatch and compares observed state with the intended result.

## Suggestions

`Sources/MCHost/Supervisor/SupervisorRunKind.swift` selects
`claude-sonnet-5-5` for chat, Doctor, briefings and on-demand ideas.
Summaries and scheduled ideas use `claude-haiku-5-5`. Local directory
and package review replies bypass the provider and spend gate.

`Sources/MCHost/Supervisor/AlfredStudioRequest.swift` recognizes questions
about the Studio, the Home feed and package families. It calls
`SupervisorAppAccess.health` for current vitals. A missing or stale sample
does not hide package findings. `SuggestionStore.allVisible` applies
Home’s reporting, dismissal, mute and snooze filters before pagination.
The host counts ideas from the same idea query as Home. It groups the
rest across the full feed. A failed read is distinct from an empty feed.
Asking for status does not invoke scheduled maintenance or a package installer.

`Sources/MCHost/Supervisor/AlfredAppContext.swift` assembles an immutable
host snapshot per ordinary global turn. It reads projects, sessions with
runtime restrictions, pending counts, the visible feed, Manager state and
check activity. Vitals may be reused for 15 seconds. The health query
waits up to 650 ms in ordinary chat or three seconds for a Studio report.
`SupervisorService+Global.swift` adds a fenced projection of up to 4096
UTF-8 bytes to app and Telegram chat. It prioritizes the last selection
in up to 24 current session rows. Turn-local folder numbers group the rows.
Panel chat adds screened folder names. Telegram adds names only for current
provider admissions in scope. IDs, titles and transcript text stay out of
this projection. The panel can request more details through the existing
read tools. Doctor uses its own diagnostic context. Local exchanges are
recorded atomically and omitted from later provider history.

`Sources/MCHost/Engine/HostEngine+SessionDirectory.swift` joins open sessions
to visible projects and resolves follow-ups before provider dispatch.
`SupervisorService.panelChoice` binds a selection to the subscribing client
that received the reply, its global message ID and the Manager revision.
The next message must follow that reply within five minutes. The resolver
checks the displayed session bindings again before preparing a review.
The panel and Telegram keep separate choices. The raw instruction and the
list never serve as model history.

Host-routed directory and Studio reports also work from Doctor.
`Sources/MCUI/Model/Supervisor/AppModel+Manager.swift` accepts typed
`updateReview` and `sessionReview` fields on a live awaited answer there.
Model-generated offers in Doctor and reviews restored from history stay inert.
`Sources/MCUI/Model/Supervisor/AppModel+SupervisorPanel.swift` requests
Manager state before a message if the panel opened without it or reconnected.
Both requests use the same interactive lane. The client still checks the
revision on each live review.

`Sources/MCHost/Supervisor/AlfredSuggestions.swift` starts a requested
sweep through `InitiativeLoop.startRefresh`. It shares the scheduled
tick lock, runs configured checks serially at utility priority, persists
their results and pushes changed feeds. Shutdown cancels the sweep.
Project requests use the existing on-demand ideas and budget path. For
Telegram, `SupervisorService+Runs.swift` retains the originating resource
until the run ends and rechecks management, identity, provider admission
and exclusions before launch, before the turn and at each reservation.
Scheduled ideas still use the quiet-time and daily budget rules. Both
paths push the updated Home feed after storing ideas. Session decisions
and ownership changes from the panel use the existing decision and
transfer handlers after a revision-bound session review.

The chat tool definitions share a 20 KiB limit. `SuggestionTools.swift`
lists the available categories in its guidance and validates the kind and
page when the tool runs. `HostErrorTableTests.swift` classifies unmatched
sessions, missing session access and ambiguous approvals as plain refusals.

The `studioReviews` host feature advertises a full-feed review. Only the
requesting subscriber receives `ThreadMessage.updateReview` with the live
reply. It is absent from stored history. `AppModel+Manager.swift` accepts
that attachment only while waiting for an answer and reconstructs the
batch from its typed rows. `ManagerUpdateConfirmation` shows the report
and commands, checks the local page and revision and requires a click.

Full-feed reviews use the `all:` digest prefix. The host rebuilds that
family from all pages. Home’s visible-page menu keeps its original digest.
Both still require an exact match. Each individual lookup can find a
package past the first 50 rows. Tests in
`Tests/MCHostTests/Supervisor/AlfredStudioRequestTests.swift` put both
casks beyond the first page of a 131-item feed and change the feed before
confirmation. `Tests/MCUITests/AlfredControlTests.swift` covers the live sheet.

`Sources/MCProtocol/ManagerOffer.swift` recognizes a small proposal grammar in a chat's last line. An offer only populates a preview. `ManagerUpdates.swift` hashes the ordered set of kinds, IDs, names, versions and command arguments. `Sources/MCHost/Engine/HostEngine+Updates.swift` regenerates the selection from the visible feed, consumes the confirmed revision once, checks authority before each action and serializes each package through `UpdateRunner`. New items are never folded into an approved batch. Changed or missing facts are refused.

`Sources/MCHost/Initiative/UpdateRunner.swift` rebuilds the executable and arguments from a fixed table and a fresh check. The ordinary update path continues to reject casks. The manager path also checks the copy command, a known application bundle and Docker backend processes when applicable. It never sends passwords. Unknown applications require manual work. Results go to the feed and manager journal. A zero exit code means the package command succeeded. Interruption never replays a batch automatically.

For a confirmed batch, `HostEngine+Updates.swift` checks `maintenanceAllowed` before and after the preview. It saves one `ManagerUpdateClaim` before each package check. After the package and app checks, it verifies that the same claim is still present and that the batch can still run. A failed claim write prevents the command. A missing or changed claim prevents the host from recording a result against another operation. A failed result write stops the batch and leaves the claim for inspection. Shutdown blocks new work and the final notification. The host still tries to record the outcome of an installer that already started.

`Sources/MCHost/Engine/HostEngine+Shutdown.swift` closes new launches for initiative checks, package updates and Compose before setting `drive.stopping`. In `Sources/MCHost/Initiative/CheckProcessRunner.swift`, `ProcessGroups` serializes this cutoff with the synchronous spawn call. Even a command that passed preflight must pass the launch check. The runner also checks whether `killAll()` already closed the group set. The separate PID lock lets an admitted child register after the cutoff. If `killAll()` ran during spawn, registration fails and the runner kills the child’s group immediately.

## Tests

`Tests/MCUITests/ManagerViewTests.swift` and its extensions exercise the native sidebar in offscreen windows. `Tests/MCUITests/ManagerWorkTests.swift` checks project selection, authenticated folder checks and admission, stale clicks and proofs, exclusions, assignment readiness and keyboard navigation. Set `MC_SNAPSHOT_OUT` to a scratch directory to inspect the light and dark laptop renders. The ownership picker shows the effective mode from `ManagerState.control(of:)`. Disabled rows explain the drive, restriction, agent or permission check. The picker sends the same authenticated transfer command.

Use `ManagerStateTests`, `ManagerExecutionTests`, `ManagerBriefingTests`, `TelegramTests`, `UpdateRunnerTests` and `AlfredBatchTests`. Tests use scratch SQLite stores, fixture repositories, stub drivers and scripted package managers. The batch tests supply the running-app check. The host uses `NSRunningApplication` on the main actor. Keep real agent processes, accounts and bot delivery in the [owner checks](../notes/live-checks.md).

See [GitHub Actions deployment adapter](deployment.md) for workflow enrollment, dispatch and run reconciliation.

## Corrections and initiative

[Review and recovery](alfred-review-recovery.md) covers restart, policy changes and ownership checks. `HostEngine+Dispatch.swift` reads the full SHA via `GitService.head(of:)`. The Git status field is a display prefix. A new review must match the pinned commit. A failed review can request two further corrections from the same idle driver. The host claims each request before the send, retains earlier reviewer IDs and stops if delivery is uncertain. `continueJob` explicitly reclaims an owner hold and authorizes review. An assignment never grants a wider driver permission mode.

`Tests/MCHostTests/Supervisor/ManagerExecutionTests.swift` drives that limit with three local commits and three distinct stub reviewers in a temporary Git repository. The timeout case checks that a later dispatch cannot repeat a correction whose delivery was uncertain.

`Sources/MCHost/Engine/HostEngine+Initiative.swift` selects new ideas and recommendations from the visible feed. It skips business decisions, started proposals and unsafe prompts. It requires a verified project with provider access and Notify or Autonomous for both initiative and delegation.

`HostEngine+Inventory.swift` keeps `StudioResource.providerSince` only across uninterrupted provider admission for the same resource ID. Selection, the atomic Manager claim and worker handoff join `supervisor_ideas.run_id` to an ideas run for the same project. Its `supervisor_runs.started_at` must fall between provider admission and idea creation. This timestamp precedes context gathering, so a delayed response cannot carry old context into a replacement checkout. A missing run or admission date blocks delegation from the feed. A scan or admission can establish a date for future requests.

`HostEngine+Dispatch.swift` defers automatic suggestions before board planning while owner jobs are queued or active. Housekeeping, service or deployment work, package updates, outstanding update claims, background tasks and sessions outside idle, done, interrupted or errored also defer them. `initiativeCurrent` checks again during launch, excluding the new worker itself. At capacity, only a completed automatic job with no references from prerequisites can make room. Reviews and corrections continue the existing assignment so a waiting task on the same project cannot deadlock it.

`HostFeature.ideaAssignments` enables the native Delegate menu. It and Telegram’s `/idea` use `ManagerCommand.assignIdea` with the exact visible title and detail, project, worker and idea ID. These owner selections use `ManagerAssignment.ownerIdea` independently of automatic `initiative`. `ManagerJournal` checks the stored proposal against the feed selection and commits the assignment and the last 256 claim IDs together. `HostEngine+Sessions.swift` reserves the unique proposal start before first prompt delivery, including direct card and thread starts. A lost delivery response leaves the receipt in place. Only the original worker binds that start. Reviewers and corrections validate the worker’s receipt without claiming a second start.

## Alfred’s identity and memory

[Memory editor state](alfred-memory-editor.md) describes the client’s scope and receipt checks.

The name Alfred is presentation text. The protocol, preferences and stored thread roles keep their Supervisor identifiers. `Sources/MCHost/Supervisor/SupervisorPrompts.swift` defines the identity across global, project, briefing and Doctor prompts. Ordinary chats in the app and Telegram share brief examples of dry, fact-based replies, even with Manager off. Doctor and automated runs omit those examples. The host generates literal confirmations, receipts, budgets and emergency responses without model input.

`ManagerMemory.voiceProfile` supplies fixed instructions and a plain-language flag when Manager is active and Learn is allowed. Plain mode suppresses the examples, callback preferences and local project asides. `Sources/MCHost/Supervisor/AlfredProjects.swift` bases asides on actual session counts and status. Each channel skips the next aside after showing one. `/projects` always uses literal wording.

`ManagerOffer.ownerMemory` recognizes short owner statements and direct voice feedback. Only known styles in `Sources/MCHost/Supervisor/ManagerMemory.swift` enter system instructions. Humour, detail, candour, callbacks and incident detail are independent. Reset removes only recognized voice choices. Text from model offers still requires confirmation. No learned text confers authority.

With active management and Learn forbidden, `Sources/MCUI/Model/Supervisor/AppModel+SupervisorPanel.swift` retains recognized owner edits and direct memory commands locally. `AppModel+Manager.swift` also refuses a proposed memory before opening its review. Unrecognized ordinary text is still chat.

The panel checks the `/remember` and `/rememberfor` verbs before parsing a payload. A disabled Manager, Doctor mode or invalid argument cannot turn a local memory command into a provider request.

`Sources/MCHost/Supervisor/SupervisorPrompts.swift` asks Alfred to use evidence for shared references and to distinguish a saved preference from a scheduled commitment. `AlfredRecallTests` checks the prompt assembled for a fake provider. It also checks that changing incident detail leaves the ordinary voice, saved agreement and authority intact. Automatic notices and approval wording are independent of this profile.

`Sources/MCProtocol/AlfredMemory.swift` adds optional digest-keyed metadata to `ManagerState`. The journal restores older global records from `manager_memory`. A correction and its predecessor reference, pin state and date commit with the new state revision. Removing text deletes its metadata and retrieval row. The activity ledger contains event labels only. Thread history remains independent.

`ManagerMemory` stores a bare revision UUID in `manager_memory.source` for a global entry. A project entry adds the project UUID and an identity digest. Retrieval checks the entire value. If an older encoder drops `memoryDetails`, `restoreLegacy` can reconstruct only global entries with bare UUIDs.

`ManagerMemory.words` keeps a short list of two-letter development terms and maps C++ and C# to separate search terms. Routine request words such as “can you check” add no overlap. `ManagerOffer.ownerMemory` requires a letter or digit after a statement prefix. Voice conflict checks run before a correction removes its target. Only a scoped global plain-voice entry can suppress a verified callback preference.

Retrieval requires an active Manager and Learn permission. For a scoped record, recheck the project path, inventory ID, filesystem identity, parent exclusions and provider admission. Rank overlapping words, pins, agreements, scope and corrections, breaking ties by date. Wrap up to five entries in the untrusted fence with source revisions and a 90-day review warning. Telegram’s `/askproject` binds the question to the resolved inventory ID, path, identity and provider admission time. `SupervisorService+Global.swift` restricts the project name list to that admission. `ManagerMemory.prompt` checks it again before retrieval. It passes no file root, host reads or app history to the model. The same scope check applies in project chat and the panel. The UI in `Sources/MCUI/Views/Supervisor/AlfredMemorySection.swift` uses the ordinary presence-bound manager command path. Telegram binds edits to the previewed revision.

`Sources/MCHost/Supervisor/SupervisorService+Global.swift` asks managed chat to propose a new global agreement as `/remember Agreement ·` followed by one short sentence. The host does not add the prefix to owner commands, corrections or existing entries. `AlfredRecallTests` checks the requests sent to a fake provider for Telegram follow-ups after confirmation, correction and a restart with the same database.

`ManagerMemory.topics` checks for recap cues such as “what”, “remind” and “have any”. `mentionsOwnerMemory` checks adjacent words such as “we agree”, “I prefer” and “my preferences” in the original token sequence. This keeps “Which do you prefer?” from retrieving the owner’s preferences as a category. With both cues present, retrieval ignores “again”, “were”, “any” and “which”. It ignores “save” only when both “which” and “did” occur. A standalone recap matches the category. A question with a specific topic uses the topic words instead. Any overlap outranks pins with no overlap. The original score and date break ties within each group. `ManagerState.memoryScope(for:)` checks inventory identity as well as ID so a replacement checkout cannot lend its name to an older memory.

Telegram previews are bound to one manager revision. Direct owner `/updates` commands always open a fresh preview. Only `maintainDevelopment` starts automatic installs, with the full health checks. A model-proposed action keeps the preview requirement. When a pending session decision requires attention, the urgent notifier bypasses quiet hours and omits the raw arguments. Only the exact preview can approve a request.

## Execution boundaries

`Sources/MCHost/Drive/LiveTimeline.swift` retains the in-process directory observation when copying a tool call to change status or token count. Timeline storage and the wire representation omit it. Only live driver transitions count as evidence.

- A sidebar entry never grants provider access. `HostEngine+Inventory.swift` revalidates the directory and Git identity on each admission check. `HostEngine+Manager.swift` validates a whole `assignList` inside one transaction, accepting 1–12 distinct tasks against the 32-job queue. Jobs have separate worktrees and no implicit dependencies between jobs.
- `Sources/MCUI/App/AppCoordinator.swift` shares one startup task with immediate saves. The independent service applies drafts through its admin channel. Embedded settings wait for the in-process host to acquire ownership before applying a draft.
- `HostEngine+Compose.swift` validates input, deduplicates messages and checks proof before handing a managed worker back to the owner. Telegram sends omit any pending shell output. Normal direct sends still attach it. Telegram control tickets bind session ID, name, title, agent, project, checkout, permission mode, status and last activity.
- `HostEngine+Dispatch.swift` requires a complete top-level Bash or Shell test summary. A correction starts a new evidence interval, clears the previous approval and refuses feedback with mentions or command prefixes. Review approval under Ask is specific to the candidate shown. A successful tool call remains weaker evidence than proof of a tested tree.
- Automatic test approval defaults to Ask. With explicit authority it also requires a live in-checkout request, the existing phone eligibility checks and a fixed runner command. `Sources/MCHost/Drive/ApprovalBroker.swift` marks a re-asked undecided request as human-only. Local unverified clients cannot issue an allow or a standing grant on a host with Studio confirmation configured.
- `HostEngine+DriveEvents.swift` sends live test tool transitions to `HostEngine+TestEvidence.swift`. The host checks the launch directory, registered worktree, branch and clean HEAD before accepting the start and end observations. `manager_test_runs` records the assignment, attempt, checkout, commit, tool and command. Replayed history cannot create a receipt. A linked review and a matching test receipt are both required. The driver reports tool execution. These observations cannot prove which files the subprocess read or that nothing changed transiently between them.
- `Sources/MCHost/Agents/Codex/AppServer/CodexEventMapper+Items.swift` records the command's own `cwd` and requires a final zero exit code. Streamed output cannot restart a test. `Sources/MCHost/Agents/Claude/Stream/ClaudeEventMapper+Tools.swift` checks the init directory against the first stdout line from an exact `/bin/pwd -P && ` prefix and rejects explicit or automatic background work. `ToolCall.foregroundDirectory` is package-only and omitted from `CodingKeys`. This check grants no additional permission to run shell commands.
- If Manager JSON is unreadable, a direct owner input leaves a `manager_interventions` marker in the session database. Recovery changes the revision and applies a hold only to an affected managed assignment before accepting new work. The next successful edit persists the hold and removes the marker.
- `RequestLanes.swift` puts pause, emergency stop and client or target revocation on the decision lane so a network preflight cannot keep them behind it. Pause and stop only narrow authority and survive unrelated revision changes. A stop interrupts working and waiting sessions under management.
- `Sources/MCHost/Supervisor/ManagerJournal.swift` saves the mode and `manager_grant_block` in the same stop or disable transaction, independent of the grant revision and audit tables. `Sources/MCHost/Engine/HostEngine+Manager.swift` reports a failed stop write separately. Once the stop commits, it requests interruption of controlled sessions even if a grant write fails. `HostEngine+Telegram.swift` uses the same bulk revoke for `/revoke` and for `/stop` with Manager off.
- After `revokeStandingGrants` verifies `/revoke` and awaits the grant broadcast, `HostEngine.applyTelegramEmergency` reads `ManagerMode`. A pause or resume during the broadcast can change the result. During polling and startup recovery, `Sources/MCHost/Telegram/TelegramBridge.swift` passes the result to `TelegramJournal.acknowledgeEmergency`. The saved reply reports the mode from that later check or says it was unavailable if the Manager journal was unreadable. A failed revoke leaves the request in the inbox without a success reply. A safety stop still requires a readable Manager journal.
- `Sources/MCHost/Supervisor/Grants/GrantStore.swift` records the block before bulk revocation, including with Manager off. It keeps the earliest pending cutoff and latest change across retries. A bulk revoke records missed expiries through that cutoff in pages at their original times, then revokes all remaining grants, including future-dated ones. Only revocations count toward the result. The overlap check for a new grant excludes recorded expiries even after clock rollback. Updates, audit entries, verification and clearing both pending markers share a transaction. An unsuccessful write leaves the recorded block in place across restart. A single revoke never clears it. Retry with **Revoke all**, `/revoke` or another emergency stop.
- `Sources/MCUI/App/HostRuntime.swift` reads fresh settings on the engine actor. `HostEngine.applyStudioConfig` in `Sources/MCHost/Engine/HostEngine.swift` checks the saved and running switches. It verifies revocation before writing an enabled switch, without suspending between the read and write. If verification fails, Settings gets a failed save. A reload that found grants newly enabled on disk restores just that switch to off. A stopped runtime refuses saves. `SupervisorService.reconfigure` skips the already verified enablement and revokes on other switch changes before suspending. Turning grants off stays possible on failure. Idle sweeps leave the revision alone.
- `Sources/MCHost/Supervisor/SupervisorService+Grants.swift` reads the grant revision before awaiting the project lookup. The give transaction checks it again. Both single and bulk revocations verify the revision write and preserve the maximum `supervisor_grant_revocation.changed_at`. A laptop confirmation's whole second must exceed that time plus `PresenceGate.maxSkew` (30 seconds). Grant evaluation after the budget lookup, use accounting and `grantMayAct` check the stored mode and pending markers. Pause preserves quotas and expiry. A stopped Manager cannot resume with revocation pending.
- `HostEngine+Updates.swift` saves the current item, batch digest and authority before invoking the runner. A policy edit cancels further commands. The final state transition saves the result and releases the hold together. Recovery never replays a claim. A confirmed `acknowledgeUpdate` can release an interrupted claim with no active runner. Unresolved Compose receipts survive inventory changes and prevent forgetting.
- `HostEngine+Initiative.swift` checks scheduled ideas and `BudgetPolicy.admit` for unattended work. Before a worker, reviewer or correction receives a prompt, it checks the current project, assignment and authority after the budget lookup. The idea must still be visible and yield the same objective. Existing quota limits still apply to provider calls.

## Development health

`Sources/MCHost/Engine/HostEngine+AlfredHealth.swift` runs from the minute tick with a 15-minute throttle and a re-entry guard. `HostRuntime` lends the engine a weak reference to the existing monitor. `HealthMonitor.managerReading` reuses a reading up to 30 seconds old or samples once. The check rejects stale samples and changed authority after actor suspension. An incomplete reading, high load, pressure, low disk, setup trouble or a critical project incident holds automatic installation. [Project checks](project-health.md) use the current inventory, including locally managed repositories.

`Sources/MCProtocol/AlfredHealth.swift` carries a bounded report for the Manager sheet. `reportingHealth` adds it to authenticated replies and broadcasts. The journal stores no readings. An inventory change or leaving active mode clears the cached observation. Telegram `/health` reads the last check. Morning and evening notices append recent counts. Critical findings use the urgent channel. Major upgrades use the regular channel. `MaintenanceReceipts` persists only SHA-256 digests and timestamps in a separate SQLite table for seven days. It suppresses duplicates across restarts without changing a signed state revision. [Health alerts and briefings](alfred-alerts.md) wait for the local Telegram queue to accept each notice. Delivery can still fail after that handoff. The report remains available.

Only the distinct `ManagerCommand.automaticUpdates` command signed for Notify or Autonomous sets `routineUpdates`. `HostFeature.automaticUpdates` advertises support. A legacy `.policy(.updates, ...)` clears any opt-in, including a stored Telegram preview. Older states decode without that grant. See [the runner and version checks](routine-updates.md). The host checks a fresh batch and reserves the version pair before one attempt. Pausing, an invalidated preview or interruption can defer that pair for seven days. The owner can still review it directly. A claim without a live runner prompts inspection. A shared receipt key prevents a repeated alert after a failure or restart. An unreadable or truncated suggestion feed marks the report incomplete and blocks the maintenance tick. No health report authorizes repository edits.

The pending approval path uses `HostEngine.approveManagerTest` on arrival and during reconciliation. Existing session rules run first. The remaining requests require a managed or assisted session, a current admitted checkout, an eligible working directory, a plain allowlisted command and explicit test authority. Anything outside that subset still reaches the owner. This path does not depend on a paired Telegram bridge. `HostEngine+Deciding.swift` rechecks eligibility against the held request before consuming it and limits fresh approvals to one use. `ApprovalBroker.answer` rejects replay of a stored rule.

In the shared conversation, `AppModel+SupervisorPanel.swift` uses `panelContextProject` for direct, non-voice preferences. A missing admission keeps the draft. A scoped review binds the resource ID to the revision. An explicit global memory proposal names its scope. The correction editor retains text during authentication and rejects a replaced source.
