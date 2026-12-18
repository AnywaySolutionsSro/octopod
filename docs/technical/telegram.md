# Telegram control

`Sources/MCUI/App/HostRuntime.swift` creates one `TelegramBridge` after
engine recovery. Only `Sources/Octopod/OctopodApp.swift` supplies live
Telegram Keychain access to the standard host. The test and headless
factories leave it off. `Sources/MCUI/Views/TelegramSettings.swift`
uses local `TelegramRequest` and `TelegramResponse` through the coordinator.
The laptop protocol carries neither the token nor setup actions.

## Transport and storage

* `Sources/MCHost/Telegram/TelegramAPI.swift` uses outbound HTTPS POST
  requests to the fixed Bot API host. The token is in the request URL.
  `TelegramAPI.init` trims surrounding whitespace and newlines, then checks
  the entire token before constructing any request. A successful `getMe`
  must return a bot with a positive 64-bit ID matching the token prefix.
  `TelegramHTTPS.sender` uses `URLSessionExchanger.makeConfiguration` and
  `NoRedirects` for ephemeral requests without cookies, caching or redirects.
  It reads at most 4 MiB per response. Only HTTP 200 can succeed. HTTP 401,
  404 and negative API replies indicate refusal. HTTP 408, 5xx and transport
  errors indicate an unreachable service. A 429 uses a positive `retry_after`
  or a 15-second fallback. Other statuses and malformed replies fail closed.
  Setup messages never include a request URL, response text or raw error.
  `TelegramSettings` clears the secure field on submit and keeps it available
  alongside any verification error.
* `Sources/MCHost/Telegram/TelegramBridge.swift` checks `getMe`, generates
  a five-minute challenge in memory and verifies the private chat round trip.
  Local confirmation binds the matched numeric identities and a fresh UUID.
  A tail poll skips pending updates. Only then does pairing store the token
  in a device-only Keychain item and write the journal. A failed message
  check, Keychain write or journal write reports its own step. If the
  journal write fails, the token remains in Keychain until the user unlinks.
  The bridge checks bot identity on
  every cycle and accepts only messages after activation.
* `Sources/MCHost/Telegram/TelegramJournal.swift` stores the pairing, cursor,
  recent update IDs, inbox, confirmation digests and outbox together in
  an atomically replaced `telegram.json` in the private host folder. Pending
  messages and actions can contain sensitive text. Exclude the file from
  diagnostics. Unlink removes it. The saved offset excludes earlier batches.
  `received` deduplicates IDs within the current batch. After six quiet days
  the poll uses offset zero to accept a new sequence, including reused IDs.
  After a day without a successful poll, `receive` queues a gap warning,
  invalidates confirmations and saves `freshAfter`. It rejects ordinary
  instructions in that poll and any later page dated at or before recovery.
  Stops run first, followed by revocations, then pauses. Each clears queued
  confirmations, including callbacks already accepted in that batch.
* Under the host lock, `HostRuntime.start()` calls
  `TelegramBridge.recoverEmergencies(in:apply:)` after engine recovery,
  before starting the control socket, maintenance or session auto-resume.
  This step also runs on a headless host. A recorded stop suppresses auto-resume
  for this startup. An absent journal means no pending receipts.
* If the journal cannot be read or an emergency cannot be acknowledged,
  recovery calls `HostEngine.applyTelegramEmergency(.stop)` to stop management
  and verify grant revocation. Once this succeeds, the native host starts
  with auto-resume suppressed. The bridge leaves the file in place, reports
  the recovery problem in Settings and accepts local unlinking. It does
  not poll or accept a new pairing until unlink succeeds. If the safety stop
  itself fails, startup still refuses admission before maintenance starts.
* Stop and revoke stay in the durable inbox until
  `HostEngine.applyTelegramEmergency` succeeds and the acknowledgement
  is saved. These idempotent commands can run again after interruption.
  Each poll cycle retries them before touching Keychain or the network.
  One separate worker handles ordinary requests serially, so a slow request
  cannot block polling for a new emergency.
* In automatic mode, a successful poll identity check and each durable
  journal write call `TelegramBridge.wakeSender`. One sender drains eligible
  deliveries while `getUpdates` waits. It checks the verified token against
  Keychain, defers to emergency and pause receipts and honours retry deadlines
  and quiet hours. Later cycles retry deferred work. Manual cycles send one
  part inline. Stopping cancels the workers and changes the generation,
  invalidating in-flight receipts and late callbacks even on the same pairing.
  `TelegramReply.deferred` clears the ordinary claim without queuing a
  receipt. The asynchronous answer or error uses the direct reply callback.
* `TelegramJournal.Posting` lives in the bridge while a POST is in flight.
  The poll still journals incoming update IDs. It holds one authenticated
  tap with the exact pending handle and text in memory. A verified echo
  with the same message ID consumes that tap and queues the immutable action
  in the write that removes the delivery. No reusable card is created.
  Expiry, invalidation, a failed echo or a restart discard the pending tap.
  An implicit acceptance of an answer in flight waits in the ordinary inbox.
  The sender wakes the worker when the POST settles. The usual verified
  message order and host revision checks still apply. Polling continues
  and a stop, revocation or pause takes priority over either response.
* Claiming an ordinary command removes it from the inbox and records an uncertain
  outcome before calling the engine. Recovery reports an interrupted ordinary
  command without repeating it. A callback needs the exact sender, private chat,
  bot-authored message, random handle and unexpired two-minute card.
  `TelegramMessage.direct` rejects replies, quotes, edits, forwards and
  messages via bots. Pairing and delivery require the exact text echoed
  by the paired bot in the private chat. `Card.binding` binds the final
  message text, immutable action and pairing revision with SHA-256.
  A callback supplies only the button message. The bridge cannot recheck
  earlier parts at this point. It rejects a text mismatch without consuming
  the handle. A legacy card without a binding fails closed.
  Consuming the handle and queuing the immutable action share one write.
  `Sources/MCHost/Engine/HostEngine+Telegram.swift` rechecks the action
  against current state. No client-supplied protocol message enters this path.
* `TelegramJournal.safe` screens incoming chat and outgoing text for length,
  hidden characters, private paths and credential patterns. It applies
  `LogRedaction` and `ConfigRedactor` to text and scans decoded URLs for
  credentials and webhook paths. Decision UUIDs work outside links.
  At startup `recheckQueuedText` applies the current checks to stored chat
  instructions and unsent messages. A single unsafe part removes the
  whole remaining preview. The next journal write persists the changes.
  A withheld preview has no button. Delivery retries preserve the queue
  and honour rate limits. The outbox holds up to 256 slots, evicting routine
  notices first. Repeated routine messages coalesce. A briefing replaces
  the prior queued briefing and expires after two hours. Other routine
  notices expire after one day. Direct replies and decision notices bypass
  quiet hours and stay bound to the pairing revision. An unsent decision
  notice expires after 15 minutes, independently of the underlying decision.
* `TelegramJournal.previewParts` screens the whole summary before splitting
  at line boundaries. At most six numbered messages share a reference and
  expiry. Each rendered message passes the usual 4,000 UTF-16 unit check.
  `Delivery.followUps` keeps the unsent parts in one outbox slot. Only the
  last part has an action. `TelegramBridge.deliver` advances the slot after
  a verified send to the paired chat. If Telegram reports success with an
  unexpected echo, the bridge saves `Delivery.echoRetryAfter` on that part.
  Other replies can pass while it waits 15 seconds. The retry uses a
  fresh handle. A second mismatch drops the slot and any remaining parts,
  even across restarts. Neither mismatched send registers a card. Network
  errors and rate limits retain the separate queue-wide `retryAfter`.
  A retry or restart can repeat the current part. A removed slot cannot
  restore a callback after a stop.

Run `swift test --disable-automatic-resolution --filter 'TelegramTests|ManagerViewTests/telegram|ManagerTelegramRoutingTests|ManagerBriefingTests|HostRuntimeTests'`.
`Tests/MCUITests/ManagerControlTests.swift` exercises the secure field, retry
and explicit confirmation with an isolated window.
`Tests/MCUITests/HostRuntimeTests.swift` exercises offline recovery before
auto-resume, native control with damaged Telegram state, and refusal when the
local safety stop fails.
`Tests/MCHostTests/TelegramTests.swift` uses a fake HTTPS peer, a recording
Keychain backend, a temporary folder and a controlled clock. The simulated
week runs 14 `SupervisorService.managerNotices` slots, fails the Bot API
and restarts the bridge after each slot. Recovery covers ID reuse, stale
buttons, duplicate commands and a second backlog page after another restart.
A separate test connects the bridge to a host with a stub worker. It keeps
a decision pending across a simulated week, rejects the expired approval
and verifies that a fresh denial reaches the worker.

## Studio projects, open sessions and ownership

`Sources/MCHost/Supervisor/AlfredProjects.swift` matches short single-line
questions as a whole. `Sources/MCHost/Engine/HostEngine+TelegramActivity.swift`
uses the match before provider dispatch. `HostEngine.knownProjects()` gives
the current explicit list, including non-Git folders. `Store.sessions()`
supplies working, waiting and idle counts by project path. Other open
folders appear separately. An active-only request drops projects without
open sessions. Hidden and excluded paths, including descendants, are omitted.
`AlfredProjects` checks the original and resolved paths for both projects and
sessions. It resolves excluded roots too. `HostEngine.resolved` follows links
in the longest existing ancestor even when a session folder is missing.
Sensitive components in either spelling withhold the label.
The session view and
`/sessions` include IDs, names and `ManagerState.control(of:)` on flagged rows.
Project summaries show at most 24 folders. Session summaries group up to 35
rows by project with newest activity first per folder. A 3,440 UTF-16 unit
row budget leaves room for headings and hints. “More sessions” reads live
rows in the original order, so activity cannot move a row across pages.
Changed membership invalidates the page. Numbers restart on each page.
Scoped pages retain their candidate IDs and any pending action. A partial
clarification list requires a number on the displayed page.
Both screen labels for length, sensitive names and Telegram safety.
The session list prefers a screened user title, then the internal name.
Sensitive folders withhold the label. Tasks and transcripts stay out of lists.
These reads require no inventory admission and never enter the global thread.

`/projects` adds a separate list of assignment IDs.
`Sources/MCHost/Engine/HostEngine+Telegram.swift` uses the existing
`managerProjects` admission check and the same 12-character SHA-256 path
prefix as `/assign`, `/list` and `/policy`. The two lists have independent
offsets on a shared page. Each request recomputes up to 24 folder rows and
10 IDs per page. A next-page hint gives the exact command, such as
`/projects 2`. Only positive decimal pages of up to four digits are parsed.
The page must exist before either offset is calculated. `AlfredActivity.match`
reserves the exact `/projects` verb before the length and newline checks
for natural questions. Invalid arguments and read errors stay local in
Telegram and ordinary panel chat. `TelegramJournal.safe` checks the joined reply.
If that final check fails, `AlfredProjects.reply` replaces the entire page,
including assignment IDs, with a fixed message directing the owner to Projects.

Ownership help explains automatic management for unrestricted structured
Claude and Codex sessions in every permission mode. `/transfer` remains a
separate confirmed action. `Sources/MCHost/Engine/HostEngine+Telegram.swift`
filters restricted decisions out of `/pending` and checks `flagged` again
in `telegramDecision` for both a preview and its confirmation.

## Existing sessions from plain language

`Sources/MCHost/Supervisor/AlfredSessionRequest.swift` parses the owner's
message. `Sources/MCHost/Engine/HostEngine+SessionDirectory.swift` matches
project, agent, ID, session name and user title against visible open rows.
The panel and Telegram share this resolver and their own confirmation paths.
Joining registered projects by full path includes empty folders on request.
Only a single complete match can advance to an action preview.
Multiple candidates yield a numbered question. Session status also uses
numbered rows. Only the displayed IDs are candidates for an ordinal reply.

The host retains one in-memory context for the next message, with a
five-minute lifetime, Manager revision, displayed ID order, optional pending
instruction, per-row binding and `TelegramBridge.Exchange` ID. A synchronous list must reach
the paired chat and pass the same bot echo and message order checks as
a deferred reply. A restart, new pairing or intervening request breaks the
reference. Selection resolves live rows again. A name must still refer to
the same candidates. An ordinal rechecks its one displayed binding.
The host binds a follow-up to the project, checkout, agent, title and
conversation even after a confirmed command. Activity alone can change.
Confirmation separately checks the exact state seen at preview time.
The bridge queues an early chat message until delivery verification finishes.
An expired clarification returns a local error. Agent shorthand such as
“the Codex one” does not strip “One” from a project or session name.

`HostEngine+Telegram.swift` uses `telegramSessionPreview` for direct
instructions and interruptions with or without slash commands.
`telegramControlRefusal` checks the active Manager, structured drive,
restrictions, pause, visibility, agent, status and message at preview and
confirmation. The ticket also binds the Manager revision, session identity,
name, title, agent, project, checkout, conversation ID, model, permission
mode, status and activity.
An owner can steer an idle or working session, or interrupt a working or
waiting session. Accept edits and Allow everything previews explain the
agent’s existing authority. A working turn can retain its previous
permissions. The host reserves `compose.modeSwitches` during delivery.
`Sources/MCHost/Engine/HostEngine+Deciding.swift` reserves the same slot
for plan approvals that switch mode. A confirmed message takes the direct compose
path without shell context. It requires no assignment admission and grants
none. New workers, scheduled work, standing grants and MCP keep their
separate authorization checks. If intervention places an assignment on
owner hold, the receipt uses the updated Manager revision for the next turn.
Natural transfers to the current mode leave the durable owner unchanged.
Telegram ownership changes use `AlfredSessionReview.Operation.transfer`.
The review binds the target like the panel. Old unbound transfer cards fail
as stale. Decision requests select one pending record by session or full decision ID
and reuse the exact decision preview. `AlfredProjects.folder` screens the
project label. Alerts, pending lists, transfers and decisions reject
hidden, excluded and restricted targets. Tests use stub agents in
`Tests/MCHostTests/Supervisor/TelegramSessionConversationTests.swift` and
the simulated bot in `Tests/MCHostTests/TelegramTests.swift`.

## Studio reports

`HostEngine+Telegram.swift` routes Studio questions locally through
`AlfredStudioRequest`. It returns text for status and combines the report
with a digest-bound preview for one requested package family. The Telegram
transport still enforces the size limit and exact confirmation. An update
request covering a whole family uses all pages, including when sent with
`/updates`. A named package keeps its single-item scope. See
[suggestions](supervisor-manager.md#suggestions).

## Session reads and reviews

`Sources/MCHost/Engine/HostEngine+SessionContext.swift` uses the host
timeline and cold history for explicit context reads. It screens up to
six recent messages and four activity items. It checks visibility,
conversation identity and Manager revision again after suspension.
An unmatched explicit instruction or missing authorization fails locally.

`HostEngine+SessionActions.swift` shares a typed `AlfredSessionReview`
between Telegram and the requesting panel. Only the initiating live
panel receives `ThreadMessage.sessionReview`. Replayed history carries no
action. The app confirms through `manageSupervisor` and the normal presence
check. Telegram uses its paired one-use confirmation. The host checks
driver support, re-creates the preview, consumes the Manager revision
and dispatches through the existing session handlers. Only the named
operations are accepted. Export requires loaded history. Queued sends
require working Codex. Provider replies cannot supply these operations.

## Provider context

`Sources/MCHost/Supervisor/SupervisorService+Global.swift` records a Telegram
turn on the global thread but builds the API request without panel history,
pending events, decision contents, shared notes or host read tools.
A bounded, fenced `AlfredAppContext` projection supplies aggregate project,
session, decision and suggestion counts, health and Manager activity.
Up to 24 open session rows identify the agent, status and modes. Turn-local
folder numbers group rows without disclosing unapproved project names.
An immediately preceding verified list supplies ordinal positions or a
single selection. Only rows still visible in the fresh snapshot qualify.
It omits raw paths, session IDs, titles and transcript text. The message can recall
Manager memories and names of admitted projects with provider permission.
The isolated prompt passes `nil` for the ordinary catalogue block and
includes only screened names with current provider access in a separate
fence. The prompt distinguishes those names from `/projects`, `/inventory`
and live `/sessions` activity. A missing provider list says nothing about
which projects exist on the Studio. `Tests/MCHostTests/Supervisor/AlfredProjectTests.swift`
checks both routes, pagination, excluded parents and follow-up requests with a fake provider.
`SupervisorTask.isolatedChat` survives the `BrainTurn` conversion in
`Sources/MCHost/Supervisor/Brain/SupervisorBrain.swift`. `SupervisorTool.isOffered`
denies every tool on this path. `SupervisorGlobalTests` checks the fake API payload.

`HostEngine+Telegram.swift` parses `/list` as one project identifier, agent and
objective per line. The one-use action encodes the complete array of resolved
targets. `/mcp` returns client summaries without key material. `/revokemcp`
previews removal of exactly one grant. An update hold requires explicit
owner acknowledgement and an idle runner.

The host checks each assignment title and the complete `/status` message
with `TelegramJournal.safe`. A sensitive match across a line boundary
falls back to the same job IDs and phases with no titles.
