# Supervisor · decisions made on your behalf

**16 December 2026** · [Full design](2026-12-16-supervisor-manager-design.md)

You chose the independent Studio host with MCP support, Anthropic API, autonomous development management across the Mac, Managed and Assisted defaults, full Telegram control, confirmations inside Telegram, two briefings and an evolving personality with memory. I used those as requirements. The choices below fill in the remaining gaps. None have been applied to your Studio.

## Implementation choices in the 17 December preview

The [implementation plan](../plans/2026-12-16-supervisor-manager.md) records measured progress. The [Manager manual](../../manual/supervisor-manager.md) describes the available controls. The original targets below include work that is still in progress.

- Manager, the independent host and Telegram each require activation. Existing direct sessions keep their own controls. I left the shared release checkout uncommitted and built Octopod Dev separately. The incoming merge had the same file tree and needed no conflict resolution.
- A sidebar entry alone gives no authority to send a project to an agent. I require explicit provider permission per checkout in this preview. Automatic admission of trusted groups remains future work.
- I defaulted automatic test approvals to **Ask** because a test suite runs project code. Trusted projects can opt into **Notify** or **Autonomous** for supported commands. This is more restrictive than the original target.
- An ordered list waits for earlier reviews. It keeps separate worktrees, so a later assignment cannot silently inherit another assignment’s unmerged changes. Put tightly coupled edits in the same assignment.
- A successful test must identify the worktree and finish against the clean candidate. Claude uses a directory check before the command. That check can need its own permission.
- A long Telegram preview uses at most six parts and one confirmation for the whole action. Secrets, oversized indivisible lines and previews that do not fit are withheld. A timeout with an uncertain effect blocks automatic repetition.
- The host refuses direct socket approvals and grants. On a laptop using personal SSH this means switching to Octopod's SSH key for approvals or using the Studio window. The host checks the relay's key against the current enrollment. I kept independent signed-device verification as a release requirement.
- I kept Supervisor as the name of the existing area and Alfred as his conversational name. The shared thread follows navigation. Previous project-only transcripts stay available separately. In Telegram, each question starts with a clean history and can use confirmed memories. This keeps private panel messages out of Telegram responses.
- I kept the tone adjustable through explicit feedback. Incident detail is separate from everyday humour. Relevant corrections come before unrelated pins. Forgetting a memory removes it from future recall. It leaves past chat messages intact.
- I limited automatic maintenance to known, exact, stable upgrades of selected npm, pnpm and user pip packages after new consent. Alfred checks health and activity first. Homebrew, Docker Desktop, macOS and project dependency changes still require review.
- I kept service registration separate from unattended updates. When both login items are on, the preview shows a reminder. It leaves login preferences alone on startup. A signed upgrade still needs a quiet window to stop the service.

## The choices with the biggest impact

**Fix the existing UI performance issues first.** I put [performance and visual stability](2026-12-16-supervisor-manager-design.md#performance-and-visual-stability) ahead of the host refactor. Measure the current laptop experience, reproduce the flashing with paced history delivery and stabilise session opens and resizing. Repeat those checks after extracting the host and with Supervisor busy. These improvements apply even if you leave autonomous management off.

**Preserve Octopod’s existing workflows.** The [compatibility requirements](2026-12-16-supervisor-manager-design.md#preserve-the-octopod-app) cover both Macs and include interactive Studio terminals from 1.02.00. Autonomous management stays opt-in. The background host keeps serving the native app even with Supervisor off. Each terminal belongs to the client that opened it. Quitting the Studio UI no longer closes a connected laptop’s terminal. Stopping the host closes hosted terminals.

| My decision | What it means for you |
|---|---|
| Run a per-user background service | Quit Octopod’s window or app and supervision continues. After a reboot, the Studio user must log in. The design never enables automatic login. |
| Keep sessions already running at upgrade in Manual | A new release cannot suddenly take over work you or another agent has in flight. You can transfer it in bulk. |
| Give the manager three concurrent worker slots by default | Reviews count. One self-initiated assignment can run at a time. Your work has priority, and each working copy has one writer. |
| Use the board for planning and require evidence for delivery | He can plan without waiting for you. Code work needs checks and a fresh review tied to the candidate revision. After two failed corrections for the same problem, he stops repeating the attempt. |
| Keep emergency controls independent of the model | Even when credits run out, the host can report status, process decisions, revoke and stop. An emergency stop survives restart. |
| Use one private Telegram owner chat per Studio | After setup, the paired account can confirm even permission changes. A compromised account could therefore authorise them. Use the independent Studio control to revoke pairing if the account is lost. |
| Apply machine-wide access to development work only | Discover beyond registered folders without uploading the filesystem. Check the identity and trust of a new project before any of its code runs. Leave unrelated personal material alone. |
| Keep authority changes under your exclusive control | A remembered preference or successful run cannot promote permissions. An explicit ban must be removed explicitly. Existing product and macOS restrictions remain visible until an authorised implementation changes them. |

## How I resolved the design review

| Question | My decision |
|---|---|
| When can he work on newly found projects? | Let you approve a group of trusted locations and project identities once. Matching projects can enter management automatically. An unknown checkout stays visible locally until admitted. Sharing its content with a provider needs its own permission. |
| Can he manage a session whose actions Octopod cannot mediate? | Only supported structured Claude Code and Codex sessions in rules or plan mode qualify, within their verified capabilities. Observe unsupported modes and offer a handoff. Do not silently relax the worker’s permission mode. |
| Which existing restrictions change first? | Introduce typed host operations for routine decisions, work management and scoped git operations. Keep mandatory shell escalations, agent trust and global config protections. Add a dedicated Telegram approval route and stronger checks for owner-only changes. |
| What happens when you take a session back? | Put its step on owner hold. No automatic replacement. Independent steps continue. You can hand the result back for verification or resume management explicitly. |
| How far should “fix this bug” go? | Stop at a reviewed, tested local commit by default. Allow an assignment or project to set a standing delivery target. Permission alone never creates an instruction to publish or deploy. |
| Which expenses count against the $200? | Only the manager’s Anthropic API usage. Account for worker overages, CI, deployment and transcription separately. Use existing subscriptions and on-device transcription by default. No silent paid fallback. |
| Which integrations come first? | Start with Git and GitHub, Swift and Xcode, Node, Python, Homebrew, agent installations, development services and local Docker Compose. Use preconfigured GitHub Actions for the first deployment and recovery adapter. I selected these as a starting point without scanning your Mac. |

## Other defaults

| Area | My decision and reason |
|---|---|
| Availability | Add optional Away mode to keep the Studio awake between jobs without disabling screen lock. Include a phone round-trip test and readiness report before departure. |
| Ownership changes | Recheck the assignment and invalidate old queued actions immediately. A bulk transfer applies to the sessions visible at that moment. This avoids applying an old instruction to a new session. |
| Parallel work | Use isolated worktrees for changes. Preserve dirty work and pause if the same working copy would have two writers. Prefer the other provider for review and fall back to a fresh session. |
| Self-directed work | Rank incidents, direct instructions, blockers, commitments, planned work, improvements and housekeeping in that order. Require evidence of a benefit and a way to know when to stop. |
| External sessions | Observe independently launched sessions until a supported handoff is possible. Offer a managed continuation when direct control is unavailable. |
| Autonomy | Support Forbidden, Ask, Notify and Autonomous, with global, project, assignment and session scope. Show the effective rule and its expiry. Keep old grants separate and revocable. |
| Remote control | Use outbound polling, a five-minute pairing challenge and single-use buttons bound to the exact operation, identity and revision. Default to two minutes for high-impact approvals. Reconfirm delayed commands after 15 minutes. |
| Communication | Default to 08:00 and 20:00 Studio time, quiet hours 22:00–07:00, one catch-up within two hours and a weekly roll-up inside a regular briefing. Preserve urgent alerts and replies. |
| Personality | Keep an editable profile for humour, directness, shared references and interruption preferences. Adapt to feedback and allow a reset without losing project memory. Keep incident reports and confirmations literal. |
| Learning | Distil explicit agreements automatically, label inferences, preserve reasons and review older unconfirmed memories after 90 days. Make commitments real scheduled tasks. Let you inspect, correct and forget. |
| Intelligence | Sonnet 5.5 handles the manager’s normal work. Haiku is optional for routine classification. Opus requires explicit opt-in. Delegate expensive engineering to Claude Code and Codex. |
| Spending | Preserve existing user settings. For a $200 cap, warn at $160 and stop metered calls at $190. Verify actual credit eligibility and correct the application’s price table during implementation. |
| MCP | Use a restricted local bridge. Native management works independently. External clients need explicit scopes. Workers can report on their own assignments without gaining control of others. |
| Privacy | Send concise updates by default. Share files only on a targeted request after a disclosure preview. Keep secrets out of Telegram, memories and logs. Skip network volumes, cloud placeholders and external drives unless separately included. |
| Performance | Require zero visible conversation flashes or wrong-session frames. Target 100 ms for a cached open and 300 ms for a usable cold loading state at the 95th percentile. Measure network time separately. Test live resizing at 60 Hz and 120 Hz where available, including real laptop drags. These are proposed targets. |
| Delivery | Start with performance measurement and fixes, then the host and permission model, phone control and an end-to-end task. Follow with discovery, proactive work, memory, MCP and media. Recheck responsiveness under load before release. |

## What remains a limitation

A Telegram confirmation is enough to express your decision. It cannot make an offline Studio reachable, complete an OS-only interaction or authorise an operation that the installed software cannot perform. Setup must show which capabilities are ready before you leave. The design requires accurate status for blocked and uncertain work.
