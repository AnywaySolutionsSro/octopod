# Alfred, your development manager

Alfred is the name of Octopod’s Supervisor. Use **⌘J** to open his panel. **Supervisor** remains the name of the feature in Settings. The same Alfred conversation follows you through the app. The context chip shows which project, session or decision your next message is about. Pin it to keep a target while navigating. **Project thread** still opens the earlier project discussion and its tools. **⌘J** brings Alfred back. Existing conversations, notes and preferences keep their original storage.

> This area is being rebuilt. See the [design](../superpowers/specs/2026-12-16-supervisor-manager-design.md) for the full plan.

Open **Settings → Supervisor → Manager** or use **Manager** beside **Send** in the Supervisor panel. Enable the manager on the Studio. The Studio app asks for Touch ID or the account password with its approval key. A laptop needs an enrolled approval key. Enabling management is separate from setting up the [background service](first-run-and-roles.md) and [Telegram](telegram.md).

You can chat with Alfred in **⌘J** even when Manager is off. Choose **Enable Manager** to supervise eligible sessions automatically, or **Resume** after a pause. You can change who controls a session in **Sessions**. New assignments need separate access for each project.

The sidebar opens on **Sessions**. Each row shows the agent, permissions and who manages it. For existing sessions, you can start right away. In the [paired Telegram chat](telegram.md#talk-to-an-existing-session), say “Show my sessions” or “Tell Claude in Storefront to run the tests”. Use **Work** only to start a separate assignment.

**Work**, **Memory & updates** and **Activity** are always visible. Expand **Advanced** for **Authority**, **Studio**, **Services**, **Deploy** and **MCP**. With the sidebar focused, use ↑ or ↓ to move between sections, → to expand Advanced and ← to collapse it. Collapsing Advanced from one of its sections takes you back to Sessions.

Scroll the detail pane to see more controls. Switching sections keeps your drafts and sends nothing. Copy a newly issued MCP key before leaving **MCP**. Leaving clears the key. If Manager settings or assignments change, check the MCP scope again because the draft resets. Choose **Done** to close the sheet.

## Assign work

1. In **Work**, choose a **Project**. The list includes [Projects](projects.md), even ones with no sessions, and other folders already managed on the Studio. Check the full path, especially when names match. Choosing a project grants no access.
2. If offered, choose **Check folder**. The Studio checks the selected folder and rechecks earlier inventory entries locally. This can change an older entry’s status. The check shares no code.
3. Choose **Review access…** for a Git project that needs access. Check the path before choosing **Allow access**. This lets Alfred share project context, including code, with Anthropic and enrolled agents for assignments and reviews. Your approval rules still apply. The Studio verifies the checkout. Granting access does not submit an assignment.
4. When **Ready for new work** appears, choose a **Worker** and describe the task. Click **Assign in a worktree**. To paste a list for that project and worker, turn on **One assignment per line**. Check the count before queuing it. Up to 12 separate assignments can be submitted together. They run one at a time in each project.

If no projects appear, add a Git project in **Settings → Projects**. A regular session can use a folder without Git. For an unavailable checkout, check the folder on the Studio and try **Check folder** again. If the Studio disconnects, reconnect and review the current status.

If **Allow access** fails after the checkout changed, choose **Check folder again** in Work. This checks the same path and earlier entries locally. Wait for the new result, then review the checkout again. Cancelling authentication leaves the folder unchecked.

If assignments are blocked, open **Advanced → Authority** and choose the project under **Scope**. You can change **Delegate** from **Forbidden** to **Ask** even with local-only access. Check the project and choose **Apply change**, then return to Work to review project access separately. If the ban applies to all projects, check **All projects** first.

Use **Advanced → Studio → Studio inventory** to [change or revoke access](studio-inventory.md). Select **Access → Manage access… → Local management only** to keep local checks, or **Exclude** to skip the folder. To use an excluded project again, choose **Include for observation** for any excluded parent, then for the project if it is listed as excluded. If the project has no entry, return to **Work** and choose **Check folder**.

Start a line with `after=1,2 ` to wait for the first two assignments to finish review. An owner hold makes dependent tasks wait. Cancelling a prerequisite or blocking it stops dependent tasks. Each assignment gets its own worktree. Ordering does not merge changes or share another project's files. Keep work that needs the same unmerged changes in one objective.

You can also ask Supervisor to plan a task. When an answer offers an assignment, **Review assignment…** shows the worker, checkout and objective before confirmation. **Review plan…** shows a list with the worker, checkout, objective and dependencies for each task. Review the whole list before confirming. In Telegram send `/assign projectName claude objective` or substitute `codex`. See the [list example](telegram.md) for a group of projects.

Each assignment gets a goal on the board. Editing the plan or pausing and reopening the goal blocks the older assignment when Manager checks it. An already running agent may still be working. Inspect its session before assigning revised work.

The worker runs in a separate worktree under project rules. It is asked to plan, implement, commit locally and run the project tests against that commit. Manager expects the same clean revision at the start and end of the test and a fresh reviewer's verdict on that revision. Changing the commit invalidates the test result.

Tests must finish in the foreground at the worktree root. Codex reports the command folder. Claude is asked to include `/bin/pwd -P && ` before the test command so the first line of the result identifies that folder. This can require a separate approval. A background launch, missing result, wrong folder or interrupted launch can leave the task **Blocked**. Inspect the worktree and session before restarting the task. Completion here refers to a local candidate. It does not publish or deploy.

## Automatic session management

Choose **Enable Manager** once. While active, Alfred manages existing, new and restored Claude and Codex sessions automatically. You can keep giving instructions in the app or through Telegram. There is no need to assign each session. Use **Work** only when you want a separate assignment.

Say “Deny the request in Storefront” to review a single pending tool request, or “Switch Storefront to Manual” to review an exception. Both actions need confirmation.

All four permission modes qualify, including **Accept edits** and **Allow everything**. Alfred leaves the agent’s permissions unchanged. An agent in **Allow everything** can act on a confirmed message without further approval. Private terminals and restricted sessions stay **Manual**. Automatic supervision does not start an agent, admit a project, give a provider access or extend a standing grant.

### Ask about a session

Open **⌘J** and say “Show recent messages in Main dev in Storefront”.
Alfred checks recent activity and up to six messages without starting a
turn. He can also read a saved conversation after a restart if the Studio
still has its history. Sensitive excerpts are withheld. The answer stays
in the shared Alfred conversation, so other connected Macs can see it.

Try “Tell Main dev in Storefront to run the checkout tests”, “Rename Main
dev in Storefront to Checkout” or “Compact Checkout”. Check the exact
session and operation in the confirmation. An old confirmation cannot
act on a replacement conversation. If several sessions match, repeat
the request with the session ID. A missing session or unpaired Mac
stops a direct session instruction before it reaches the provider. Agent support varies. See
[Telegram examples](telegram.md#talk-to-an-existing-session).

| Action | Claude | Codex |
|---|---|---|
| Read recent messages, send an instruction or interrupt | Yes | Yes |
| Rename, wake, restart, resume interrupted work or end a session | Yes | Yes |
| Change permissions, choose an available model or adjust effort | Yes | Yes |
| Compact, start a new conversation or export loaded history | Yes | Yes |
| Reload skills or stop a background task by ID | Yes | Yes |
| Reload plugins | Yes | Unavailable |
| Queue the next message, delete a queued message, clean up background tasks or request a review of uncommitted changes | Unavailable | Yes |

Most settings and conversation changes require an idle session. A working
session can accept an instruction immediately. For Codex, say “Queue in
Checkout: run tests” to wait for the next turn. Do not select **Allow
everything** just to let Alfred send instructions.

### Optional session overrides

Open **⌘J → Manager → Sessions → Edit exceptions** on either Mac. Check the session title, agent and project. Hover over a long title or path to see it in full. Choose a mode and confirm the change. These choices govern supervision. You can still give direct instructions from your paired chat.

- **Managed** uses Alfred’s supervision under your rules.
- **Assisted** keeps routine test approvals under your policy.
- **Manual** leaves control with you.

Saved **Manual** and **Assisted** choices survive a restart and disabling Manager. Older versions saved some new sessions as **Assisted** without recording whether you chose that mode. They stay **Assisted** to protect your choices. Select **Managed** to restore supervision for one of those sessions. If the Studio still requires a transfer for every session, update the Studio.

In the paired Telegram chat, say “Show my sessions” to see current modes. Try “Switch Checkout to Assisted” or “Manage Checkout”. Check the session and both modes, press **Confirm** within two minutes and ask for the list again to verify the change.

Sending a message or interrupting an assigned worker or reviewer puts its assignment on hold. Changing the session to **Managed** alone leaves that hold in place. Use **Return to Manager** in **Work** or `/continue jobID` to hand the assignment back. Check any request to approve a new review. See [Review and recovery](alfred-review-recovery.md).

## Pause or stop Manager

**Pause** prevents new Manager work and blocks standing grants. **Resume** permits scheduling and lets unexpired grants work again within their original limits. **Cancel assignment** asks the current managed worker to interrupt.

**Emergency stop** cancels queued work, ends standing grants and requests interruption of working and waiting **Assisted** and **Managed** sessions. The stop survives a Studio restart. An external command already in flight may finish. Check **Activity** before repeating an operation.

If the Studio saves the stop but cannot verify that grants ended, Manager stays stopped. Retry **Revoke all** before **Resume**. If the Studio says it could not save **Emergency stop**, check Manager and retry **Emergency stop**. Work may still be running.

**Disable** ends existing grants. You can still give a new grant while Manager is off. Telegram’s `/stop` and `/revoke` also revoke grants when Manager is off. If Octopod cannot verify revocation, retry **Revoke all** on the connected Studio or use `/revoke`. Once the Studio records the request, grants stay blocked until revocation succeeds, even after a restart. A stopped Manager waits for this before **Resume** works.

Telegram’s `/revoke` ends standing grants and leaves Manager mode unchanged. The Studio then checks whether Manager is active, paused, stopped or off. The reply reports the result of that check or says the mode was unavailable. A delayed reply can describe an earlier mode. Use `/status` for the current one.

**Revoke all** records any missed expiries at their original times. Those grants stay expired even if the Studio clock moves back. You can give a new grant of the same kind for that project.

Revoking a grant or switching grants off or on cancels any grant request still being checked. Confirm it again. On a laptop, wait 31 seconds after the last change so the Studio can allow for a 30-second clock difference. If the clock moved back or the Macs disagree, check both clocks before trying again.

The Studio checks that previous grants have ended before it saves the switch as on. If it cannot verify that, Settings reports a failed save and keeps your edits for retry. Grants stay off after restart. Retry **Revoke all**, then save again in **Settings → Supervisor**. You can still turn grants off if revocation fails.

**Advanced → Authority → Tests** starts at **Ask**. Test commands can run arbitrary project code. Enable **Notify** or **Autonomous** only for trusted projects. Manager can then answer routine requests for `swift test`, `cargo test`, `go test`, `go test ./...` and `pytest` inside the session checkout. Existing session rules run first. A request outside the permitted list or checkout that still needs a decision goes to you. A saved approval cannot grant permission for a fresh request.

## Execute suggestions

Say “Refresh my suggestions” in **⌘J** or Telegram. The Studio runs its
configured checks in the background. Home updates as results arrive.
Refreshing alone installs nothing. Say “Suggest improvements for Storefront”
to request new project ideas. This uses the API budget. From Telegram,
the project needs provider access and Manager must be active.

The Studio keeps checking in the background while its host runs.
**Suggest ideas on a schedule** is on by default. It considers changed,
active projects at quiet times within the daily budget. Dismissed, muted
and snoozed items keep their usual visibility rules.

In the Alfred panel or Telegram, ask “List my projects and their underlying
sessions”. Choose a session by its number, project or name. If several
sessions share a name, Alfred asks which one and keeps the instruction for
your next reply for up to five minutes. “Resume the only session in
Storefront” opens a review when one session matches. You can also ask
“Show recent messages in that session”. Use the same panel or Telegram
chat for the follow-up. If a target changes, ask for a fresh list.

Alfred gets a fresh summary of the Studio in ordinary chat even if the
context chip points to another page. It includes session activity, pending
decision counts, suggestions by category, Manager activity and recent
machine health when available. Ask for the details you want to inspect.

Ask “How is the Mac doing?” or “Show my suggestions” in the panel or Telegram.
Alfred checks current CPU load, memory pressure, free disk space and temperature
status. He counts all current suggestions by category, including items beyond
Home’s first 50. He shows examples from the latest package checks. These
checks cover outdated packages. They do not list every installed library.
If a reading fails, Alfred says which information is missing.

You can ask for both in one message. Try “How is the computer doing?
I see Homebrew cask upgrades, can you process them?” Alfred opens a review
of the suggested casks across all pages. The panel that asked shows the
report and exact commands together. Save your work and confirm **Run on Studio**.
In Telegram, read the whole preview and press **Confirm**. You can also ask
“Review casks” or “Review formulae”. A suggestion, a question or “do it”
cannot start an installation on its own.

Try “Summarise suggestions”, then “Start with updating the casks”.
Alfred checks Home again and prepares the current cask group for review.
This also works in Telegram and with **Doctor** open. The Studio handles
these lookups and review cards directly. Doctor’s diagnosis stays read-only.
Updates still require an active Manager, permission to update and your
confirmation. A blocked request explains what prevented the review.

**Review updates…** on Home still offers the items visible on that page.
Casks, formulae, global npm, global pnpm and user pip packages have separate
choices. The host checks versions again and processes packages one at a time.
If an app is running or cannot be checked, Manager skips that cask. Quit
Docker Desktop after checking containers if its engine is running. An
installer may still require local administrator help. Manager does not type
passwords or force apps to quit.

Read the feed log, **Activity** or the Telegram summary for individual outcomes. A package command may fail even when other items succeed. The preview excludes macOS, Command Line Tools, agent updates and cleanup. The individual **Copy Command** and **Update…** controls still work.

Changing the updates policy or shutting down the Studio host stops the remaining batch. Shutdown blocks new installers and Compose commands even if their checks have passed. If an installer already started, Manager tries to save its result. It skips the final notification during shutdown.

If Manager cannot save or confirm the update record, it stops before starting another package. After an interruption or a missing result, check **Activity**, the installed version and any running installer. Use **Clear the hold without retrying** in Manager or confirm `/checkedupdate` in Telegram only after inspecting the result. Manager will not repeat the command automatically.

## Services

Open **Advanced → Services** to inspect and enroll an existing local Docker Compose container. Each start, stop and restart needs confirmation. See [Local Compose services](studio-inventory.md#local-compose-services) for supported setups, checks and recovery.

## Preferences and remote control

Use **Advanced → Authority** to change worker limits or restrict specific actions. Forbidden blocks the manager. Ask keeps the decision with you. Notify and Autonomous are available on supported automatic paths. Existing project rules and approval requirements still apply. Use **Memory & updates** to record or forget agreements and change the two briefing hours. Choose **Advanced → Studio** for the [development inventory](studio-inventory.md).

In the paired Telegram chat, use `/help`, `/projects`, `/sessions`, `/status`, `/pending` or `/activity`. Use a project ID if its name contains spaces. Use `/cancel jobID` to stop an assignment. A confirmation expires after two minutes. If Manager state changes before confirmation, request a new preview.

Use `/suggestions` and `/updates casks` to review the current casks. Add a package name to narrow the request. Use `/scan` and `/inventory` for development folders. Review a proposed admission with `/admit id` before allowing managed work and provider access. `/exclude`, `/include` and `/forgetproject` also take an inventory ID. Use `/memory`, `/remember`, `/forget`, `/schedule`, `/limit` and `/policy` to inspect or request changes.

See [Deploy with GitHub Actions](deployment.md) for target enrollment, verification and recovery.

## Follow-up and initiative

A review can return work to the original worker for up to two corrections. Check **Activity** for the result. A job on hold with a worker can be returned with **Return to Manager and approve review** or `/continue jobID`. The next review checks the current candidate. An uncertain launch needs inspection before a new assignment.

Each correction gets a fresh reviewer. If a correction might already have reached the worker, Manager blocks the assignment and leaves the board goal open. Check the worker session and its worktree before resubmitting.

With **Suggest ideas on a schedule** enabled, the active manager can assign Claude a new idea or recommendation from a project with provider access. In **Advanced → Authority**, both **Initiative** and **Delegate** must allow **Notify** or **Autonomous** for that project. Set **Initiative** to **Ask** or **Forbidden** to prevent automatic starts. Alfred leaves questions, opinions and business decisions to you.

Your queue takes priority. A suggestion waits for queued and active assignments, background tasks, updates and busy sessions. A session with unknown status also makes it wait. When all 32 slots are full, Alfred can retire a completed automatic assignment if no other assignment depends on it. He keeps your own assignments.

Alfred checks when he began gathering context for each idea. An old request can finish after you replace the project at the same path. Its suggestion may appear in the feed, but Alfred cannot delegate it to the new checkout. Scan the replacement and grant access again. For an older inventory without a recorded admission date, scan again. If the request date is missing or predates access, request fresh ideas or enter a new assignment under **Work**.

Choose **Delegate to Claude…** or **Delegate to Codex…** from the suggestion menu, or use `/idea id claude` or `/idea id codex` in Telegram. The menu requires an updated Studio host. Check the exact text before confirming. Snoozing or dismissing the suggestion invalidates its preview. A suggestion already assigned or started cannot start a second worker through another route. If delivery is uncertain, check **Activity** and the session before creating a new assignment. Use `/send sessionID text` and `/interrupt sessionID` for direct instructions. They leave ordinary sessions under the same supervision.

In **Advanced → Authority**, choose all projects or a specific checkout. In Telegram use `/policy capability level`, optionally followed by the project ID shown by `/projects`. A global ban still wins. The scheduled health check handles eligible packages automatically. A direct Telegram `/updates` request to install now always shows the exact command for review. An offer from Alfred always shows a preview.

## Health and maintenance

See [Health alerts and briefings](alfred-alerts.md) for what happens if Telegram is unavailable. See [Compose checks](alfred-service-checks.md) before managing local services.

Open **Manager → Advanced → Studio** or send `/health` for the latest check. While active, Alfred checks Studio resources and [managed projects](project-health.md) about every 15 minutes. A missing reading is marked incomplete. Critical problems need attention. Major updates arrive together, with reminders limited to once a week for the same finding. Everyday warnings stay in the report. Morning and evening briefings can include a short health summary.

For quiet [routine updates](routine-updates.md), choose **Advanced → Authority → All projects → Updates → Autonomous**, check the scope and apply it. In Telegram use `/policy updates autonomous` and confirm. If you already had a standing update policy, use **Review automatic maintenance…** or confirm it again in Telegram. The older permission covered direct commands. **Ask** turns automatic installation off. Supported small updates run one at a time when the Studio is healthy and idle. Use **Activity** to see verified results. Homebrew, application restarts, macOS and changes inside project checkouts stay outside automatic installation.

## Alfred’s voice and memory

See [Editing Alfred’s memories](alfred-memory-editor.md) for what happens to a draft during confirmation or an access change.

Try “Alfred, less commentary during incidents” to keep incident replies short. “Walk me through incidents” brings back the explanation. Both choices keep incident replies factual and leave everyday humour and detail alone. These settings affect chat. Automatic alerts and confirmation cards keep their standard wording.

Alfred’s usual voice is direct and dry in the app and Telegram, even with Manager off. Ask “What projects do you see?” for his take on the current list. Send `/projects` for the plain version. Decisions, errors, incidents, costs, risks and commands stay literal.

With Manager active and learning allowed, try “Alfred, more sarcasm”, “be more direct”, “no more running jokes” or “give me more detail”. Each changes one part of his voice. “No jokes” also suppresses callbacks and the asides in local project answers. **Reset personality** or `/resetvoice` restores the default voice and keeps other memories.

A short “we agreed that…” or “I prefer…” message follows the context chip. A project, its session or a decision saves it for that project only. This includes a pinned context. If that project lacks provider access, the draft stays in the composer. Remove the context to save across projects. Voice preferences always apply across projects. Suggestions by Alfred require review. For something specific to a project, use **Memory & updates → Remember for** or `/rememberfor demo Agreement · Run the export test before release`. Pick an admitted project with provider access. In Telegram, `/askproject demo What did we agree about export?` uses that project’s memories for one question. Alfred leaves other project names out of the list he sends with this request. It does not open files or carry that project into the next question.

Use **Correct** or `/correct 2 Agreement · Run both export tests` to replace the saved text. The new entry keeps the same scope and pin. **Pin** or `/pin 2` gives a memory priority even without a matching keyword. **Unpin** or `/unpin 2` restores normal matching. **Forget** or `/forget 2` removes it from future memory searches. Old messages, Telegram copies and the action log have separate retention. Check the latest numbers with `/memory` and follow the page hint. Each verified entry shows its date and a short reference. If a previous version lost the project information, **Scope unavailable** means Alfred leaves the note out of his answers. You can still forget it and save it again for the right project.

Up to 40 entries fit. Alfred can recall up to five at a time and flags entries at least 90 days old for review. **Advanced → Authority → Learn → Forbidden** stops new learning and recall. You can still delete entries. A memory never schedules a job or changes permissions.

With Manager active and learning off, the Alfred panel keeps recognized requests such as “I prefer small batches” or “be more direct” in the draft. It explains why it cannot save them. Ordinary chat still goes to the model.

In the panel, `/remember` needs one line of up to 500 bytes. An incomplete or oversized command stays in the composer. For a project, choose **Remember for** in Manager. The `/rememberfor` command is available in Telegram.

Alfred recognizes short development terms such as CI, UI, DB and PR when looking up a memory. He treats C++ and C# separately. A short question like “Can you check CI?” can find a saved agreement about CI. He skips punctuation-only statements and ignores voice preferences that have lost their scope. A correction that conflicts with another voice setting leaves both entries intact.

Ask “What did we agree on again?” or “Which preferences did we save?” for a recap. “Which do you prefer?” asks for Alfred’s view and skips the general recap of your preferences. When Alfred proposes a new agreement across projects, look for `/remember Agreement ·` followed by a short sentence. Review it before confirming. Keep `Agreement ·` when correcting an agreement so it stays easy to find in a recap.

Ask “What did we agree about deployments?” to narrow the search. Alfred matches common forms such as “deploy” and “deployments”. Matching memories come first, even when five unrelated notes are pinned. A pin still helps a matching note and can fill an unused place. **Former project** means the original checkout is missing or has changed identity. Its notes stay out of the replacement project's answers.
