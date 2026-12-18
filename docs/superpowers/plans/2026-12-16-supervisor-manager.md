# Supervisor Manager Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Deliver a responsive Octopod and an optional development manager that delegates and verifies work on the Studio while its UI is closed.

**Architecture** — One host owns sessions and decisions. Reuse the board, session drivers, stores and policy boundaries. Treat Telegram and MCP as separate clients with bounded authority. Measure the existing UI first.

**Tech Stack** — Swift 6, SwiftUI, AppKit, Foundation, SQLite, Swift Testing, macOS 26.

**Spec** — [Supervisor design](../specs/2026-12-16-supervisor-manager-design.md) and [decisions](../specs/2026-12-16-supervisor-decisions.md).

## Progress on 17 December 2026

**Preview 15 delivery** — Apple accepted 0.00.15, build 15. The extracted ZIP passed archive integrity, signature, stapled ticket, Gatekeeper and service manifest checks. The signed fixture runs covered the 131-item feed, a 200-project catalogue, permission checks, agent handoff and reconnect. Both the upgrade from 0.00.14 and the rollback recovered a simulated session broker and its pending decision. This private trial has automatic updates disabled. The live installation, owner’s sessions, bot and GitHub were untouched.

**Preview 15 scope** — Active Manager supervises existing and future structured Claude and Codex sessions across all four permission modes, respecting explicit exceptions. The app and paired Telegram chat share local session resolution, a Studio snapshot, suggestion refreshes and package reviews. Recent messages require a specific request. Confirmations recheck the selected conversation and current permissions.

| What the owner can try | What the isolated tests check |
|---|---|
| “What should I prioritize now?” | The next provider request reflects changed session activity and updated package counts. |
| “Refresh my suggestions” | The Studio runs configured checks, updates the list and starts no installer. |
| “Suggest improvements for Storefront” | Requested ideas enter the same list as scheduled ideas. Telegram checks current project admission. |
| “Can you process the Homebrew cask upgrades?” | Both casks are selected in a 131-item feed even when the first 50 results are formulae. |
| “Show recent messages in Storefront” | Alfred reads a bounded history, withholds sensitive excerpts and leaves the agent idle. |
| “Tell Main dev in Storefront to run the checkout tests” | Ambiguous targets require clarification. A changed conversation invalidates the preview. |

**Remaining parity work** — The session controls cover typed operations available through the selected driver. Interactive forms, terminal interaction, trust prompts and sign-in still need Octopod. A live owner trial, the strict coverage gate and measured performance targets remain separate release checks.

**Preview 15 test results** — The final Swift run reported 10,637 tests, nine known issues and no unexpected failures. The 100% gate failed with 144 regions, 19 functions and 59 lines missed. The package checks used simulated agents and test databases. There were no live messages to the owner’s bot or live model requests.

**Preview 15 performance** — The benchmark used a 960 × 652 fixture window on a 100 Hz Studio display. The frame budget was 10 ms and the target was fewer than 5% over budget. Read these as local fixture results. The laptop and its network link still need an owner trial.

| Interaction | Frames over budget | CPU as a share of one core |
|---|---:|---:|
| Scrolling, dedicated run | 0.8% | 27.4% |
| Opening and closing Alfred | 2.3% | 16.8% |
| Switching sessions | 4.3% | 36.7% |
| Opening and closing the sidebar | 26.8% | 65.0% |
| Toggling the session list | 26.7% | 63.6% |
| Live resize | 28.1% | 42.2% |

The CPU target was below 25%. A separate stepped resize test passed at 1.0% of frames over budget. Live resize still missed its target. The memory check recorded 9.3 MB of growth over 100 panel cycles against a target below 8 MB.

**Preview 14** — Version 0.00.14 is a separate signed ZIP with automatic updates disabled. Apple accepted the app. The extracted copy passed signature, stapled ticket, Gatekeeper, manifest and packaged host checks. Simulated upgrades from 0.00.13 and rollbacks to it kept a broker and pending decision. The trial build did not install anything, change the running Studio, contact the owner’s bot or publish a release.

**Preview 14 checks** — Alfred now answers project-list questions from the Studio in both the panel and Telegram. The local answer separates visibility from access for assignments. An isolated host with 200 registered projects returned every project once over nine pages. A second fixture covered a sensitive name, a plain folder, a hidden parent behind a link, no open sessions, invalid pages and reconnect. Voice fixtures checked routine instructions and explicit preferences with a simulated provider. A live conversation remains an owner check.

**Setup** — Work starts with the existing projects. The Studio can check a selected folder and show the access review on that screen. Advanced holds the five less common sections. Tests checked the access review across cancellation, replacement, reconnect and permission changes. The test windows cover light and dark mode at 750 by 560 points.

**Gate** — Run 24 exercised 10,599 tests in 1,183 suites. Nine issues were expected. The dark empty Home screenshot differed under load and matched the original reference in isolation. All 15 product files changed since the previous trial reached full measured coverage. The repository gate is still red. It missed 38 regions, seven functions and 25 lines in other files, including 18 lines in ConversationList. This is a private trial. A production release remains blocked.

The eight phases overlap. Each arrow marks a dependency. A checked task below means the implementation has fixture evidence. The app has no live rollout yet.

**Development build** — Octopod Dev was built separately with an ad hoc signature. It passed signature verification, isolated host startup and the packaged end-to-end checks with simulated agents. It shares the normal app's data location. It has not been installed or connected to live accounts. The background login service is included only by the signed release process. The local build leaves Manager off.

**Laptop trial** — Preview 11 is a separate Developer ID signed and Apple-notarized ZIP for Apple silicon and macOS 26 or later. The version is 0.00.00 with updates disabled. It has the normal app identifier and data paths. Keep one copy running per Mac. No installation or release took place. After extraction, the signature, stapled ticket, Gatekeeper assessment and Studio service manifest passed verification. The extracted app passed the isolated packaged checks, including a mid-turn restart with a pending decision. This checks the headless host with simulated agents. Registration of the service and a laptop connection to a real Studio remain open.

**Telegram trial** — Preview 12 (0.00.12) is a second standalone signed ZIP. After the owner reported an error at **Verify bot**, six new tests covered full bot replies, whitespace, failed requests, refusal, retry and privacy. All 47 focused checks passed. After a verification refusal, the owner confirmed pairing and two-way communication on the Studio. Three issues remain in this ZIP. Chat sends an extra receipt, delivery can wait for the inbound poll and a question about active projects receives no live session context. See task 18e. The extracted app passed signature, stapled ticket, Gatekeeper and isolated host checks. Switching from 11 to 12 and back on separate simulated turns preserved the broker and pending decision in both directions. The conversation redesign below follows that ZIP.

**Preview 13** — Version 0.00.13 is a standalone Developer ID signed ZIP with automatic updates disabled. Apple accepted the submission. The extracted app passed signature, stapled ticket, Gatekeeper, manifest and packaged host checks. Simulated upgrades from 0.00.12 and rollbacks to it kept the broker and pending decision across a restart. No installation, publishing, service changes or live bot tests were performed for this preview. The previous pairing should remain available on the same Studio. Run one copy per Mac.

**Telegram changes** — The Studio can answer which projects are active from current session records, even without project access for the provider. Ordinary chat sends the answer or an error. The delivery task can post while the inbound poll is still open. In a simulated delayed reply, a quick Confirm tap or “do it” follow-up could arrive before the Studio verified the message. The Studio now waits for verification and checks freshness before acting. A restart during verification may require another preview. All 110 focused tests passed, including ten delayed delivery scenarios. Try /status and /sessions on the paired Studio.

**Trial feedback** — Manager was off in the owner’s screenshot. Nine truncated tab labels in a fixed-size sheet made session ownership hard to locate. A 208-point sidebar now shows all nine names, including Sessions. Light and dark fixtures cover a 750 × 560 sheet. With Manager enabled once, eligible sessions default to Managed. Saved Manual or Assisted exceptions stay in force. Older versions used Assisted for both explicit exceptions and some defaults, so those entries survive too. Ordinary instructions leave supervision in place. Owner intervention still pauses delegated work. Tasks 18f and 18g include the checks.

**Conversation validation** — Only the owner’s messages use bubbles. The conversation, composer and Alfred pane track their actual widths during each drag. A 300-message fixture exposed a blank viewport when hiding the inspector at 1,500 points and returning from history with End. SwiftUI kept reporting stale IDs, even when the last row was detached. The list now checks the actual last row and can discard a stale height estimate after bounded retries. The outer scroll view stays in place. All 58 focused tests passed together, including repeated hides, End, reading history, an arriving reply during a drag, focus and a tall reply at three widths.

**Resize diagnostic** — Before the final change to the delayed visibility check, a separate offscreen replay exercised 24 drags with 12 steps each on 600, 2,000 and 5,000 item histories. Preview 12 held the width fixed at all 288 steps. The new implementation followed all 288 steps within one point and kept the last message visible. It kept the last line aligned within one point on 264 steps, including all 144 long replies. On shorter replies the bottom gap reached 8–9 points on 20 steps, 27 points twice and 141 points twice. Main-thread CPU per step was 8.50 ms median, 16.18 ms at the 95th percentile and 32.52 ms maximum. These are CPU measurements, not display frame times. The three stricter diagnostics still fail. They also show a shift of up to 11 points at equal widths and a temporarily clipped or missing keyboard selection. Two attempts could not find the initial marker. Retain the laptop, keyboard and scroll checks before release.

**Unattended release** — Blocked. Full run 21 exercised 10,573 tests in 1,181 suites, including nine expected issues. A small text area in the dark terminal banner image differed under load and matched the unchanged reference on isolated retry. The separate keyboard and resize diagnostics still show first-frame misses. Line coverage reached 99.98% across 142,576 lines. The gate failed on 30 lines, nine functions and 43 regions missed. It requires zero misses. Signed installation, actual bot and agent behavior, and laptop responsiveness need separate verification.

**Evening verification** — The serial offscreen replay of the final code kept the same 264 of 288 samples within one point of the bottom. All 37 streamed changes arrived and End returned to the latest message. The inspector still clipped a keyboard selection temporarily. An isolated MCP test expected a socket close when the host rejected a helper. The host can close the socket before its own identity check finishes on the client. The test now verifies that the foreign helper receives no challenge. A second test verifies that the client sends no proof in response to an oversized challenge. Both passed 15 isolated repetitions and all 310 serial host checks passed. Run 22 exercised 10,574 tests in 1,181 suites with nine expected issues and no unexpected failures. The coverage requirement still failed with 33 lines, ten functions and 44 regions missed. The three extra missed lines were in conversation layout. Only the test and guides changed. The signed ZIP and product sources have the same checksums.

**Trial regressions** — Run 19 exercised 10,571 tests in 1,181 suites. The two remaining images for an in-place echo still showed the former assistant bubbles. The reviewed light and dark replacements keep the pending status, warning and send-again control. A remote scroll simulation independently reproduced an unwanted jump from 23,483.5 to 32,012 points. The fix checks the distance from the bottom before interpreting a missing last row as a problem. Restarting a failed jump can still recover an empty viewport. The seven scroll checks passed together. The terminal shutdown check exceeded 10 seconds during a concurrent build. It passed alone in 0.111 seconds. All 13 focused echo, terminal and delayed delivery checks passed. Run 20 passed all 10,572 tests with nine expected issues. A new check reproduced a delayed recovery being cancelled by an empty visibility report. The fix preserves the queued check for the same target. User input and navigation still cancel it. The eight targeted tests passed before integration and in run 21.

**Earlier runs** — Run 18 exercised 10,553 tests with 25 lines missed. Run 3 missed 2,504 lines and run 6 missed 1,132. Run 9 caught an outdated wire expectation. Run 10 included failing regression cases before fixes. Run 11 stopped during the retry of a laptop role picker text snapshot. Focused reruns passed with original references. Its provisional 310 missed lines included some files recompiled during the retry. Run 12 passed the original snapshots with 103 missed lines. Run 13 caught an invalid UI test timeout. Run 14 passed 10,463 tests with 48 lines uncovered. Run 15 passed 10,492 tests with 19 lines, 10 functions and 61 regions missed. Run 16 exercised 10,520 tests with nine lines, seven functions and 36 regions missed. A Studio project preview snapshot matched its original reference on isolated retry.

**Compatibility** — The packaged check verified the relay, inventory, a rules-based Claude decision, terminal handoff and return, Codex broker reconnection during a restart and an ordinary allow and deny through the installed relay. The raw socket refused the same approval, keeping it pending. This affects a laptop using a personal SSH key. Users need Octopod's own SSH key or the Studio app to approve. Settings now describes that requirement on the laptop in Updates and Security. A registered Studio service shows a pause notice and disables Check Now.

```mermaid
flowchart TD
    P[Design agreed] --> A[1 · Timeline and resize]
    P --> B[2 · Studio service]
    B --> C[3 · Assignments and review]
    C --> D[4 · Telegram]
    C --> E[5 · Memory and spending]
    C --> F[6 · Studio actions]
    D --> G[7 · MCP and remote coverage]
    F --> G
    A --> H[8 · Regression and release]
    E --> H
    G --> H
    classDef review fill:#f9deb4,stroke:#b78543,color:#312307
    classDef active fill:#cee4fe,stroke:#508ed2,color:#163154
    classDef accepted fill:#c4edda,stroke:#429977,color:#0a442c
    class P accepted
    class A,B,H review
    class C,D,E,F,G active
```

| Phase | Current evidence | Remaining work |
|---|---|---|
| 1 · Needs work | 5,000-row paced replay delivers the latest message in 150 ms versus 3.7 s. Reconnect, simulated eight-hour soak and four-hour real-speed host test pass | Switching and resize budgets, physical laptop and concurrent worker measurements |
| 2 · Under review | Service lock, Away mode, two UI connections, save during launch and offline emergency recovery | Signed service registration, upgrade and migration checks |
| 3 · Integrating | Automatic session management, exceptions, ordered tasks, worktrees, review evidence, two corrections and shared idea claims | Permission expiry, automatic replanning and physical restart checks |
| 4 · Integrating | Owner confirmed pairing and two-way chat on preview 12. Fake bot checks cover inbound polling during delivery, live status queries, numbered previews, exact confirmations, stop and recovery | Measure live latency, attachments and extended network loss |
| 5 · Integrating | Shared Alfred conversation, project-specific agreements, scope recovery tests, independent voice settings, two daily slots and tiered API ledger | Longitudinal behavior with real model responses and escalation controls |
| 6 · Integrating | Studio and project health, grouped upgrade alerts, scheduled pinned maintenance, Compose and GitHub recovery with fakes | Broader toolchain and cleanup coverage, signed checks against disposable environments |
| 7 · Integrating | Restricted stdio helper, role checks, scoped dispatch, revocation, fake-key smoke test and simulated week of scheduled slots | External client connection, remaining remote controls and real network interruptions |
| 8 · Blocked | Notarized trial ZIP, isolated end-to-end pass, 10,574 tests with nine expected issues and scoped reviews | Close coverage gaps, verify personal SSH migration, rollback and performance, complete owner checks |

### What the timing means

The preview milestone covers the assignment, review, Telegram and package flows working together with simulated providers. The release milestone includes the remaining capabilities, a clean repository gate and unattended operation on the actual machines. The tenth ad hoc preview passed signature verification and the isolated end-to-end checks on 17 December. It includes the package launch and shutdown fixes, delayed approval and deployment recovery checks, health alerts with queue acknowledgement, editor layout changes, laptop reconnection, memory privacy and test receipt recovery. The terminal comparison and two-hour real-speed endurance test passed on preview 8. The last packaged window benchmark used preview 7. Allow two to three working days to build release confidence, subject to the gate and hardware checks. Progress in each row is evidence for particular scenarios. The rows have different amounts of work left.

### Performance evidence

Two local runs used synthetic histories, a 960 × 652 window on a 100 Hz display, six transitions per phase and 100 repeated session changes. The first run overlapped other builds. Treat the comparison as directional. These are frame intervals, separate from the network and history replay timings.

| Measure | Earlier run | After the artifact lookup change | Target |
|---|---:|---:|---:|
| Over-budget scroll frames | 0.5% | 0.2% | Below 5% |
| Over-budget session switch frames | 13.0% | 7.8% | Below 5% |
| Over-budget live resize frames | 30.3% | 30.6% | Below 5% |
| Memory growth across 100 changes | 14.1 MB | 11.4 MB | Below 8 MB |

Switching improved on this run. Resizing is still slow. CPU use during sidebar, session list, Supervisor, session switch and resize transitions also exceeds the 25% budget. The visibility probe reports the last conversation it observed until a new visibility event arrives. It cannot certify that no stale frame reached the screen. Verify the actual laptop with rapid switches, cold opens and manual drags before signing off.

A separate profiling run sampled the process during live resize. Switching missed 10.3% of deadlines and resize missed 25.1%. It skipped the memory loop. The main thread spent time in AppKit layout, SwiftUI rendering and Core Animation commits. Sampling affects timings. No single application function accounted for the delay. Isolate the window, composer and conversation layout costs in the next run.

The 100 Hz fourth preview measured 3.6% late switch frames, 11.8% late resize frames and a 4.7 MB drop over 100 switches. A separate fifth preview on a 60 Hz display measured 0.8% late resize frames, 6.3% late switches, and a 5.8 MB drop over 100 switches. The refresh rates differ. The fifth run missed both switch budgets and the sidebar CPU budget. Ten raw samples changed before layout completed.

The sixth preview at 60 Hz measured 0.2% late scroll frames, 7.7% late switches and 3.4% late resizes. Memory grew by 1.1 MB across 100 switches. Switching and resize CPU exceeded budget at 43.0% and 49.3%. Five raw switch readings showed the previous page and three showed no visible loaded rows. A separate passive reading at the end of each run-loop turn showed no wrong or missing loaded rows in 324 switch samples and 573 resize samples. Thirty additional switch samples showed loading placeholders. The two series sample at different times. Neither captures the physical display. A laptop check remains open.

In an offscreen window, 160 resize steps with an 800-line draft used 432 ms of main-thread CPU after the editor and long-reply changes, down from 4,749 ms. A single long paragraph dropped from 4,456 ms to 1,928 ms. The empty case varied. Six warm switches used 380 ms compared with 408 ms and all 84 sampled switches reached the expected last row. These measurements exclude the final resize settle and do not establish frame rates on the laptop.

The seventh preview at 60 Hz measured 0% late scrolling, 8.7% late switches and 3.6% late resizes. Switching and resizing used 52.5% and 48.6% CPU. Footprint dropped 8 MB across 100 switches. One of 301 loaded switch samples lacked mounted rows at the end of a run-loop turn. The next sample 58 ms later showed a visible row. All 585 loaded resize samples had rows. In a separate offscreen reproduction all 120 switches attached the newest row by the end of the first loaded layout. Neither result proves what a person saw. Two attempted changes added scroll corrections or jumps and were discarded.

Preview 8 includes a bounded page read and avoids copying the full pending queue on each push. Fetching the newest page 100 times after seeding 5,000 rows took 49–53 ms on the host compared with 159 ms. The timer excludes rendering, transport and seeding. A repeated earlier-page request no longer hides future corrections to already loaded rows. The packaged window benchmark for preview 8 was blocked by automatic approval review because its launcher overrides the home directory. No physical laptop or preview 8 frame rate result is available.

The earlier development host failed the two-hour real-speed test at minute 97. RSS grew from 37 MB to 56 MB across 3,449 rows, above the 1.5× limit. The earlier eight-hour accelerated suite passed. The fake agent delivered 93.6 words a second. Monotonic scheduling brought a separate 1,800-word replay to 124.4 against the 125 target. The test client now reads only new log bytes, separates background usage checks from session exits, and checks memory through the last minute. The original targets are unchanged. Preview 8 passed the two-hour headless rerun on 17 December at 12:37 CET. The simulated agent completed 486 turns against a minimum of 450. Host memory rose from 31 MB at minute 10 to 37 MB at minute 60 and peaked at 42 MB, below the 46.5 MB limit. The timeline hit its 5,000-row cap at minute 103 and stayed there through minute 120. This measures one host session. It does not measure laptop frame timing.

After preview 8, a regression test caught a settled message disappearing when Show earlier arrived ahead of the live copy. The fix preserves the bubble and excludes stale prompts from overlapping pages. All 125 focused tests passed. This checks the conversation state. A laptop rollback simulation also caught the older Studio’s replies being ignored when its feature announcement came after reconnecting. Changing watches on either transition passed 127 focused tests. The original issue with window frame timing still needs a device run.

The preview 8 packaged terminal comparison passed 18 cases with no failures. Seven were skipped. These cover standalone background completion, login, rate limits, a full journal volume, rewind, fork and interactive handoff. Some have separate driver tests. The successful cases include a ten-minute approval wait, three link drops and an app replacement.

### Latest reliability evidence

- A failed database write could let an old grant work again after stop and resume. The Studio now saves a block alongside the stop, requests interruption even when recording revocation fails and checks the result before allowing resume. A successful bulk revocation also records missed expiries. Grant checks cover clock changes, restart, pause, a delayed grant request and changes in Settings. On a laptop allow 31 seconds after revocation or a switch change before confirming a new grant. The 45 settings and persistence checks passed twice. A failed initial stop write still needs an explicit retry. Existing grants can stay revoked even if a subsequent settings save fails.
- A Telegram simulation caught a difference between the host’s direct response and the reply sent by the bridge. The paired chat now confirms revocation and gives the Manager mode checked afterward, even on restart. The receipt flags an unavailable mode when the journal cannot be read. Tests cover ten combinations of mode and recovery. The focused run passed 75 tests. All 65 tests in the narrower follow-up passed after the wording change. No message went to a real chat.
- Two serial passes of 519 tests each checked memory, grant handling, remote commands and conversation state before the next round of fixes. A new restart test then found that five common recap questions returned no relevant memory. The test confirms an agreement, corrects it, reopens SQLite and inspects the actual request to a simulated provider. “What did we agree on again?” now retrieves the corrected agreement. “Which do you prefer?” does not trigger a general recap of owner preferences. All 31 focused tests passed, including disabled learning and scope controls. The English word matching and the model’s actual response still need separate evaluation.
- The afternoon package tests reproduced a cancelled preview being consumed, a changed receipt allowing an installer to start and a batch continuing during shutdown. The host now checks the exact saved operation after asynchronous checks and blocks new installer and Compose processes at launch during shutdown. The 42 focused tests include Docker, Signal, an unknown cask, a rejected receipt write and a command held after authorization. All used fakes.
- In the deployment and Compose simulations, an earlier Telegram confirmation could still start an operation when shutdown interrupted preflight. The host now rechecks before claiming the action. An interrupted deployment can recover its existing run ID without starting a second workflow. If the owner pauses while a notice is queued, the response carries the latest Manager state. The 38 focused tests passed with simulated services.
- After the fixes, the combined regression passed 58 UI and 225 host tests. It included Alfred’s feedback, corrections and conversation continuity, Telegram approvals, shutdown while a process starts, and recovery after a restart. The signed laptop and live conversation checks are still open.
- The repeated eight-hour accelerated fixture passed on both client and host. It includes a never-ending turn at full delta volume and 20 simultaneous sessions. A separate four-hour headless test on preview 10 passed at 18:39 CET. Resident memory was 31 MB at minute 10 and ended at 44 MB. The timeline stayed at its 5,000-row cap from minute 103.
- A missed Telegram handoff leaves the current alert eligible. A dismissed, muted, snoozed or expired briefing stays silent. The Studio can finish recording an already authorized install during shutdown but cannot authorize a fresh one. These cases are in the 112 focused health and notification tests.
- The 23 service and inventory tests include a replaced Compose definition and equivalent timestamps with different precision. Older receipts stay unconfirmed if the previous start time cannot be verified.
- A missing model rate refuses a request before spending. A project agreement with lost identity metadata cannot become global. Malformed memory statements stay local across the panel and Telegram, including a line break after the verb. The 97 focused tests used fake provider requests. Voice quality and evolving preferences still need human evaluation.

### Where session switching slows down

The raw frame intervals from previews 5, 6 and 7 localize the delay. At 60 Hz the existing recorder treats an interval over 25 ms as late. Count the measured phase only, excluding the idle tail. Assign an interval to the first matching column from left to right. The totals agree with all three original reports.

| Preview | Selected session changed | Same session, still loading | Loading to rows | Previous sample had rows but none visible | Previous sample had a visible row | Total late |
|---|---:|---:|---:|---:|---:|---:|
| 5 | 4 | 1 | 6 | 4 | 2 | 17 |
| 6 | 5 | 3 | 6 | 3 | 1 | 18 |
| 7 | 4 | 5 | 5 | 4 | 0 | 18 |

Focus the next profile on the first conversation layout after a switch. In preview 7 the five loading-to-rows gaps lasted 109–191 ms. The raw sample can precede AppKit layout. This classification identifies when to measure and cannot establish a blank screen, frame presentation or CPU attribution. The separate end-of-turn check above remains necessary.

### When resize stalls

Across the recorded 60 Hz runs for previews 6 and 7, all ten resize intervals longer than 50 ms ended on a sample where the list's bottom scroll counter increased. The longest lasted 188 ms. This points to the final reflow when a drag ends. It does not show whether the scroll request caused the delay or responded to it. The original 25 ms threshold still counts 16 and 17 late resize intervals respectively. Across both runs, 624 of 625 loaded switch samples at the end of a run-loop turn showed the newest row. Once visible, that row kept the same top offset within each switch. The remaining sample had no visible row.

Two afternoon offscreen runs replayed histories of 600, 2,000 and 5,000 rows. The last reply stayed visible and at the bottom across all 96 drag releases. On the main thread the first layout and display after release used a median of 13.01 ms for a tall reply and 8.28 ms for its short control. The worst tall case took 34.16 ms. These are CPU measurements from a debug test window.

The separate exact image diagnostic failed 10 of 12 comparisons between the long and short replies on each run. The matching final text and code sat 1–2 points apart vertically. On the second run all 12 comparisons of the same page at release and after settling matched. This separates a difference between two documents from movement after release. A physical display check remains open.

### Reading earlier turns while resizing

The offscreen replay caught a jump in a 5,000-item conversation. After 26 keyboard moves, widening by 240 points took the reader to the latest reply even though an earlier turn stayed selected. The list briefly reported a negative distance to the bottom during reflow. That report turned following back on. Removing the per-layout diagnostic reproduced the same jump with and without new output.

The list now distinguishes the user's scroll from an automatic correction while the cursor is active. If reflow leaves no visible rows it can retry the original cursor request once. In the same fixture, 20 of 32 ordinary drags kept the reading point before the fix and all 32 did afterward. This includes manual scrolling and keyboard navigation. All 132 streamed text observations matched. The inspector, paging and follow checks passed in a separate run of 68 tests.

Pausing after the fourth `k` key showed a separate problem. A different reply remained on screen in all nine idle observations through 565 ms. The current build checks the first visibility report on a keyboard move in history and can retry the original target once. In the next offscreen run, both the idle and streaming cases showed the intended prompt at all eight observations after the first layout. The first of those observations came 85–91 ms after the key, following a requested 30 ms delay after layout. This is not a frame-time measurement.

The final combined experiment passed all 69 ordinary checks and retained the reading point on 32 of 32 drags across 868 observations. The two additional private diagnostics still report eight failed assertions. The first layout in each fourth-key case showed the wrong reply. Four inspector toggles changed placement without changing measured width, so this fixture cannot verify the inspector reflow. Two artificial jumps of 25 turns in one call missed the requested row before resizing. End returned to the newest reply in both fourth-key cases. The signed laptop check remains open.

### Release checks in priority order

1. Verify the personal SSH guidance and test the original app, a signed background host, the relay and a laptop with queued decisions and an open terminal across migration and rollback. Verify the new independent enrollment checks with a real laptop key.
2. Profile live resize and switching. Repeat the synthetic run under comparable load. Require stable rendering with active workers and on a physical laptop.
3. Close the remaining coverage gaps. Run 18 missed 18 lines in conversation positioning, four in package checks and reporting, two in benchmark encoding and one in the relay check. Exercise the delayed cursor correction with a deterministic test. Check the approval, grant and service identity refusal paths. Preserve the existing coverage and performance budgets.
4. Finish the open work on planning, permission expiry, Telegram files, memory and development adapters. Verify a simulated week away with restarts, blocked providers, expired commands and duplicate replies. Repeat the full gate before any rollout.

## Global Constraints

Keep existing direct workflows available without manager enrollment. No implicit grant or provider disclosure. Never execute real agents or access real user config in development. Use only controlled fixtures and fake peers. Preserve protected files, approval requirements, private terminals and laptop signatures. Keep an audit record before effects. New control planes default off. Update both manuals with every delivered behaviour and queue device-only checks in docs/notes/live-checks.md. No live enrollment, deployment or publishing.

## Review Focus

- A rapid A → B → A switch with late data must retain the selected draft and never show stale rows.
- A UI closing during a decision must not kill an independent host or create a second writer.
- An expired or previously consumed confirmation must never repeat an effect, even after a crash.
- Losing ownership or authority during dispatch must cancel queued work and preserve the operator’s checkout.
- A failed provider, price-tier change or resource substitution must keep the system inside its approved boundaries.

## Execution

Run the named Swift Testing suites through `swift test --filter` before and after each change. Keep deterministic tests separate from owner live checks. Review diffs and tests before recording a task as complete. Finish with `scripts/check.sh` and inspect coverage and failed snapshots.

### 1. Conversation performance (0A and 0B)

- [x] Extend Sources/MCUI/Benchmark/BenchmarkFixture.swift and Tests/MCUITests/Benchmark with paced 600, 2,000 and 5,000 item histories and deterministic delivery. Check for intermediate wrong pages and stale generations.
- [x] Pin reset behaviour in Tests/MCHostTests/TimelineServicePushTests.swift and Tests/MCUITests/Feel. Implement stable initial tail and backfill across Sources/MCHost/Timeline, Sources/MCProtocol and Sources/MCUI/Model/AppModel+Timeline.swift. Preserve legacy clients, pending chips, newer deltas and earlier history.
- [ ] Exercise ConversationList, ConversationGlide and live resize through the existing window harness. Check newest-row visibility, manual scroll, input and frame budgets with the manager disabled and enabled. Record before and after evidence.

### 2. Studio host lifecycle

- [ ] Add host launch and ownership tests to Tests/MCUITests. Prove one lock, no duplicate login item and correct quit behaviour. Use the existing host-only path as the migration boundary.
- [x] Update Sources/MCUI/App/HostRuntime.swift, AppCoordinator.swift, service setup and packaging. Split UI lifetime from the host with explicit opt-in, readiness and fallback. Preserve local settings, broker reconciliation, lock, role and settings access. Test startup, health and disconnect with fakes.

### 3. Management and ownership

- [ ] Add policy and persistence tests to Tests/MCHostTests/Supervisor and Tests/MCProtocolTests. Cover automatic management after one enable, saved Manual and Assisted exceptions, transfer, expiry, blocked authority and duplicate effects. See task 18g.
- [x] Extend Sources/MCHost/Supervisor and Sources/MCHost/Engine with typed ownership, work and policy records. Apply at session and decision boundaries. Expose status and controls to both clients through Sources/MCProtocol and Sources/MCUI.
- [x] Link assignments to GoalStep, worker brief, attempt and review evidence. Test owner hold, two correction rounds, isolated branches, uncertain correction and no silent publication.
- [x] Restart with simulated retained work and review. Exercise SQLite recovery, pause, handback, permission changes and a new candidate. All 661 focused tests passed, including 24 replay cases. These cover an unreadable journal, a cold worker timeline, a competing job occupying the last slot and tied Codex timestamps. Review confirmed a later failure invalidates a pass. A restored live receipt needs the correct assignment, attempt, checkout and commit. Cached worker history also needs the same test ID and command. Signed hardware verification remains open.

### 4. Telegram

- [x] Test fake Bot API polling, exact owner binding, durable cursor, replay, confirmation, timeout and request authentication in Tests/MCHostTests. Add Sources/MCHost/Telegram and Keychain handling, host integration and the setup surface.
- [x] Route status, stop, revocation and pending decisions independently of the model. Route owner chat through SupervisorService and consume only verified proposal references. Exercise offline, expired and conflicting actions.
- [x] Split lengthy confirmation previews into ordered, individually checked parts. Preserve the current part across rate limits and restart. Deliver one confirmation only after all previous parts succeed.

### 5. Memory, communication and cost

- [x] Test and correct Sources/MCHost/Supervisor/SupervisorPricing.swift, tiered cache charges and reservations. Keep subscriptions separate.
- [x] Test and implement opt-in personality, scoped learning, forgetting, two daily slots, quiet hours and local fallback reports. Extend Memory, Supervisor prompts and briefing scheduling. Check provenance and spending.

### 6. Studio inventory and adapters

- [x] Integrate recurring Studio and project health checks, consent for quiet pinned updates, grouped major upgrades, installed-version verification, interrupted claims and scoped notifications. Recheck the new wire feature with older clients.

- [x] Execute suggestions from the feed, conversation and Telegram. For “update only the Homebrew casks”, bind the selected names, versions and command arguments to a one-use preview. Keep formulae, command line tools and macOS outside that selection. Refresh each item, check for active apps, report outcomes and leave local administrator prompts to the owner.

- [x] Use fixture roots to verify containment, symlink rejection, exclusions and resource identity. Add a metadata inventory to Sources/MCHost. Require scoped approval for provider access, admission and authority changes.
- [ ] Integrate git and development services through typed adapters with target checks, previews and receipts. Check ambiguous outcomes and require independent verification at deployment.

### 7. MCP and remote parity

- [x] Add restricted local stdio capability negotiation and scoped tools. Test invalid frames, impersonation, sibling access and revocation. Keep owner-only actions outside the tool surface.
- [ ] Cover every supported owner operation in UI and Telegram, attachments, accidental secret exposure and a simulated unattended week.

### 8. Regression and release

- [ ] Verify native and remote workflows against the design matrix with isolated fixtures. Repeat performance tests, recovery, upgrade and security review. Run scripts/check.sh with the 100% gate. Document any remaining owner-only checks separately.

### Task 18a · Telegram verification on the Studio

- [x] Replace the catch-all error on Verify bot. A local paste error, an API refusal, an unreachable host, a rate limit and an invalid identity or reply need distinct, safe next steps. Accept surrounding whitespace like the provider key field. Reject extra text or interior whitespace locally. Preserve strict bot identity verification, challenge, privacy, expiry, revocation and explicit consent. Keep tokens out of diagnostics, logs and errors. Keep the token field clear after submission and allow an immediate retry after verification fails. Keychain access occurs only after chat confirmation. Identify later failures at the step that failed, including Keychain versus local persistence or message check. No real user data, tokens, Keychain, Telegram or live agents in tests.
- [x] Use test-first fake HTTP and isolated UI checks. Include a realistic getMe success, pasted whitespace, locally invalid input with no transmission, refusals, malformed response including mismatched bot identity, network errors, retry and late storage failures as appropriate. Confirm no secrets escape. Keep unrelated behavior and protocol stable. Update docs/manual/telegram.md and docs/technical/telegram.md.

### Task 18b · Continuous conversation layout

- [x] The user supersedes the earlier freeze-and-clip requirement. Reflow during every live window resize and sidebar, session list or inspector movement, both narrower and wider. Keep one stable lazy conversation with its actual width supplied directly by layout. Remove the two obsolete width holds in the session and the hold in the Alfred thread. Keep motion state only where needed for behavior. Avoid explicit animations of characters, per-frame model writes, rebuilding the list, springing scroll corrections, measuring history eagerly, or hiding content until settling. Keep the existing composer, inspector and header behavior, including Reduce Motion, scroll and selection, queued messages, tool actions, focus and streaming.
- [x] Test first with existing isolated offscreen window harnesses. Replace obsolete fixed-width expectations with positive evidence of intermediate scroll widths matching the composer, changing wrapped content heights before release and stable viewport identity. Keep strong tests for reading position, focus, clipping, bottom following, motion and reversals. Preserve the established performance and safety budgets. Test both narrow and wide, read history and follow tail, nested panels and a live drag. Do not blanket-update snapshots. Capture diagnostic evidence of any remaining issues. No live app, user data or real agents.
- [x] Update affected pages of both documentation sets and comments. Keep message presentation changes for 18c.

### Task 18c · Conversation typography and author style

- [x] Only messages written by the user have a bubble. Render Claude, Codex and Alfred replies in the reading column without an enclosing panel or bubble in sessions, the Alfred panel and its streaming drafts. Preserve markdown, code, tables, mentions, attachments, copy, context labels and actions. Retain the identity chip for delegated messages, and distinct functional controls such as tools, questions and approval cards. Verify long and short replies in light and dark mode and both directions of reflow. Review deliberate snapshot changes. Update both manuals.
- [x] Resolve the 18b inspector regression with the new bubble geometry. A traced 1,500 pt window lost the selected turn during a transient empty report. When following, the last visible turn was sometimes fifty rows before the newest even with zero gap. Keep scroll requests target-based and bounded. Cancel when scrolling manually, during reversals, on watch and target changes or detach. Recheck ConversationShownTests, PanelReflowTests, user-owned positions, both motion directions and large mixed conversation fixtures. Do not waive ink checks or introduce fixed-width clipping.

### Task 18d · Validate conversation performance

- [x] Exercise the combined design in long mixed conversations at the tail and in history, including streaming, panel motion, window resizes and switches. Measure client behavior, investigate regressions, repeat the full repository gate and distinguish test-window results from physical device checks.

### Task 18e · Timely answers and live Telegram context

- [x] Enforce current restrictions on both the preview and confirmation of /approve and /deny. HostEngine.session reads the stored row without dynamic folder restrictions. Check flagged session state and withhold the pending decision and its details if newly restricted. Prove an old card cannot decide it.

- [x] Replace the automatic “Sent to Alfred.” receipt for ordinary and project chats with typed, silent acceptance. Send the actual answer once. Keep useful errors, urgent notices, action outcomes and every confirmation. Deliver completed answers promptly even when a 15-second inbound poll is open. Keep one sender per owner. Preserve journal durability, recovery, expiry, retry delays, quiet hours, unlinking, emergency priority, previews and verified delivery checks for implicit follow-ups. No new history, paths or private session content may go to the model.
- [x] Answer “Can you tell me which projects I have In Octopod active?” plus common equivalent questions about open projects, active sessions and what is running from the host, without requiring an admitted project or an API call. Distinguish active work, waiting and idle sessions. Exclude ended work, keep excluded projects private, withhold unsafe or sensitive labels, avoid full paths and bound output. Preserve /projects as the list approved for provider access. Keep /sessions useful for ownership. Include concise guidance when asked about ownership. Explain automatic management and optional exceptions, the exact transfer command and eligibility. Use narrow read-only routing. Never infer permission to perform an action. Keep general chat and proposals working and avoid mistaking mixed requests for status. Distinguish provider visibility from inventory and real activity in the fallback prompt.
- [x] Test first with fake Telegram and isolated host fixtures. Include delivery during a deliberately blocked poll, single-flight and no duplicate sends, delayed and immediate completions, stale pairing and error paths, verified offer receipts, nonpositive rate-limit fallback, the user's wording, changed session state, no admissions, privacy and near misses. Update docs/manual/telegram.md and docs/technical/telegram.md with actual behavior, eligibility and limits. No live services, user data or real agents.


### Task 18f · Usable Alfred Manager and visible ownership

- [x] Replace the nine truncated tab titles in the 680 × 560 Manager sheet with a legible native macOS sidebar. Keep all nine full names, stable order, selected state, icons, keyboard navigation and a clear detail heading. Give detail controls room on a laptop. Preserve the existing title, Done, mode and safety controls, including interrupted updates and emergency stop. Support normal sheet sizing and scrolling, avoid a second narrow or clipped tab strip. Preserve both entry points, drafts and safety checks. Switching sections never submits a change, signs or queues work.
- [x] Make ownership easy to find in Sessions. Explain enabling Manager when off, what Managed does, and why an individual session cannot be changed. Preserve Manual, Assisted and Managed, current rules and the authenticated transfer path. Keep the picker readable for long titles. Include project and agent context to distinguish sessions. Keep private terminals and restrictions protected. No automatic changes, enrollment or policy widening. No scope changes to chat or host logic.
- [x] Use test-first offscreen UI fixtures. Exercise real production navigation, keyboard accessibility where feasible, all nine panes, a narrow laptop presentation, active and off states, long titles, enabled and disabled ownership rows, existing confirmation, policy and memory controls. Adapt previous NSTabView-based tests to exercise the actual new navigation. Capture representative light and dark screenshots for controller review, and update docs/manual/supervisor-manager.md and docs/technical/supervisor-manager.md. Keep coverage and strict assertions. No real user resources or app launches.


### Task 18g · Alfred manages eligible sessions by default

- [x] Supersedes the previous per-session handoff defaults. After enabling Manager once, automatically manage existing, newly created and restored eligible structured Claude and Codex sessions in Plan or Rules engine mode. No per-session transfer is required. Manual and Assisted are optional explicit exceptions. Respect saved explicit choices and lifecycle pauses, disabled state, emergency stops and recovery holds. The older build wrote Assisted for both an owner choice and some automatic defaults. Preserve ambiguous saved opt-outs safely and document the limitation. No implicit elevation of project, driver or provider authority or access to a private terminal. No mass actions, new jobs, new agents, test approvals outside policy, grant expansion, or enrollment on load. The change must work from both clients, Telegram and headless recovery. Keep older client/host combinations safe.
- [x] Sending ordinary owner instructions to a managed session, including through Telegram, keeps Alfred managing the session. A direct intervention in an actual assigned worker or reviewer must still suspend that assignment, invalidate stale evidence and scoped access, and require explicit handback for the work. This is separate from ongoing supervision of ordinary sessions. Keep unsafe and restricted sessions Manual. Keep the existing safety and auth boundaries for approval, change of ownership, and emergency controls.
- [x] Update the Manager sheet to make automatic coverage obvious, and make ownership controls clearly optional exceptions. Update both manuals and superseded ownership copy. Write failing tests first. Cover off, enable over existing sessions, new, reload, owner messages, prior choices, eligible and ineligible modes, direct controls, signed transfers, recovery of held jobs and relevant old/new wire behavior. Preserve all prior fixtures except superseded behavior. No live accounts, private configuration, user data or real agents.


### Task 18i · Show the Studio’s projects in Alfred’s own voice

- [x] The owner still gets an empty list in trial 13 when asking Alfred what projects he sees. Use the same current explicit Studio catalogue as Projects for a read-only, local answer in both Telegram and regular global Alfred chat. Include non-Git and zero-session projects, distinguish other folders with open sessions, count activity. Keep active-only questions, ownership, /sessions, /inventory and permission checks working. Make /projects useful when there are zero admissions, clearly distinguish provider-approved assignment IDs from simple visibility, and preserve provider selection. Support a predictable direct command as well as natural variations including “What projects do you see?”, “Which projects can you see in Octopod?”, “Can you see my projects?”, “List my projects”, “what projects do you have access to?” and “Can you tell me which projects I have In Octopod active?”. Do not swallow mixed instructions. Keep the regular chat fallback honest about visibility. The isolated prompt currently says the user's projects are empty. Remove the misleading cue without adding provider disclosure.
- [x] Preserve the security boundary. Do not send the catalogue, nonadmitted names, activity or history to the isolated provider, even on later turns. Screen labels, no secrets, full paths, custom titles or transcripts. Respect excluded parents and hidden names, fail safely and distinguish unavailable data from an empty list. Bound replies. No change to authority or admission. A listing must never create a proposal, a model bill or a job. Avoid regressing ordinary chat, streaming, memory, earlier-offer invalidation, Doctor or strict defaults. Reuse shared logic.
- [x] The owner finds Alfred’s personality barely noticeable. Give him an unmistakable dry, direct voice in the project reply and routine app and Telegram chat, including when Manager is off. Show how with a handful of short, original grounded examples. Warm, world-weary, cleverly sarcastic about the situation, concrete and useful, minimal filler, no canned catchphrases, impressions or self introductions. Calibrate to actual facts. Leave approvals, emergencies, risk, errors, incident messages, frustrated users and machine commands plain. Respect saved voice preferences including plain, reset, disabled learning, callbacks and style precedence. No raw memory in system instructions. Avoid inventing any events to support jokes.
- [x] Write failing tests first. Cover the owner's questions in both channels with registered projects, no active sessions, no approved projects, Manager off, empty/unavailable, active and idle, excluded paths, sensitive labels, no mixed intent interception, disclosure on follow-up and voice profile. Exercise real request routing through isolated fixtures and capture model prompts with fakes. Update docs/manual and docs/technical in the same change. No live accounts, private data, config, real agents, service changes, signing, install, distribution or commits.
- [x] Allow the owner to reach the rest of a long catalogue and assignment IDs through Telegram with /projects 2 and later pages. Include a next-page hint, reject invalid page numbers and bound each reply. Keep existing session and inventory commands separate.

### Task 18j · Simplify Alfred’s first screen and project setup

- [x] The owner opened the Manager sheet in the signed trial and found the nine sections and disabled assignment form confusing. Replace the initial wall of controls with one clear, state-aware place to start in **Work**. Use ordinary language and calm native Mac typography. Show the difference between chatting, automatic handling of eligible sessions, and granting project access for new work. When Manager is off or paused, explain the existing Enable Manager or Resume action without another competing primary button. Keep Disable and Emergency stop readily available. No setup checklist for optional features.
- [x] Keep the main sidebar short. Start with Work, Sessions, Memory & updates, Activity. Group Authority, Studio, Services, Deploy and MCP under an accessible collapsed Advanced control. Keep current labels, keyboard navigation, section draft retention, scroll, revision resets and clearing sensitive MCP material. Make every destination reachable. Keep safety warnings and approvals visible without opening Advanced. A helpful empty state beats a disabled form. Preserve access to job history, hold recovery and assignment actions.
- [x] Start from existing Octopod projects (AppModel.projects) right on Work, including projects with no sessions. Show meaningful readiness and a single next action for a chosen project. Use friendly names and disambiguate paths. Keep inventory-only managed projects. No manual path entry or hunting through Studio for normal project setup. For an eligible unscanned selection offer to check that exact Studio folder (.inventory(.scanFolder(path))). Explain it is local, the scanner also rechecks earlier entries. For an observed or local-only Git project offer an explicit, separate review for that checkout and explain what can be shared with Anthropic and enrolled agents before confirmation. Reuse .inventory(.admit(id, provider: true)). No blanket grants, broad scan, auto-approval, selection side effects, hidden writes or implicit assignment. Once ready, offer the existing assignment flow on the same screen. Provide recovery instructions for unavailable, excluded (including excluded parents), non-Git, empty, unsupported, stale and disconnected states. The Studio verifies the final admission. Keep the existing paths, revisions, authentication, and access controls. Ensure changing the selection, checkout identity, connection or Manager revision invalidates stale confirmations. No changes to host permissions.
- [x] Write failing tests first. Test first-run and active states, navigation and keyboard, working folder selection and safe stale-state rejection, explicit review and exact sent commands, previous project flows, loading and disconnected states, draft retention and long names. Use only fake Macs, isolated models and SwiftUI TestWindow. Capture fixture-only dark and light images of Work at the laptop size in a private .build directory for manual inspection. Do not refresh reference images. Update both guides including steps and navigation to Advanced. No real accounts, configs, agents or live services. No installation, signing, commits or publication.
