# Live checks at install time

The structured-sessions work left facts that only the real CLIs and the running app can
show. This is the list the owner walks, in order, when a build is installed. Each item says
what to run or click, what to look at, and when it passes.

Record each result (pass, fail, or what was found) in the install's PR description. A fail
or a surprising answer becomes a task; it is not fixed here.

## Ground rules

- Use a throwaway git repository (`git init` in a new folder) for every session below,
  never a real project. Call it the *scratch repo*.
- **No global config edits.** Hooks, skills, MCP servers and plugins for a check go in the
  scratch repo (`.claude/settings.json`, `.claude/skills/`, `.mcp.json` there) or are passed
  with `--plugin-dir` to a hand-run `claude`. The only global write is 2.1, which says how
  to back it up and undo it.
- **md5 before and after.** Record `md5 -q ~/.claude/settings.json ~/.codex/config.toml`
  before the walk and compare after it. Step 0.3's live smoke does the same for its turns.
- **Reading the wire.** A session's lines are in its broker's folder,
  `~/Library/Application Support/Octopod/agents/<session id>/` (the newest folder there is the
  session just started), one Base64 line per record:
  - `journal-*.jsonl`: every line that matters to a restore;
  - `stream-*.jsonl`: the streamed pieces (`stream_event` and other ephemeral lines);
  - `pinned-*.jsonl`: a copy of the handshake.

  Decode one file with:

  ```sh
  python3 -I -c 'import base64,json,sys; [print(r["seq"], r.get("dir"), base64.b64decode(r.get("line","")).decode()) for r in map(json.loads, open(sys.argv[1]))]' <file>
  ```

  `in` is what the agent wrote, `out` what Octopod wrote. These files can hold account
  details: read them, never commit them.

## 0. Before the walk

| # | Run or click | Look at | Pass |
|---|---|---|---|
| 0.1 | `scripts/build-app.sh` (runs the gate, then builds and launch-checks the bundle) | Its last lines | It ends without error |
| 0.2 | `scripts/e2e.sh` against the new bundle (D2: build-app, then e2e against the bundle) | The `PASS` lines | Every case passes, including "the bundle holds only the app and its helpers"; no `mc-hook` in `build/Octopod.app/Contents/MacOS`; `tmux -L mission-control ls` lists the same windows as before the run |
| 0.3 | `OCTOPOD_LIVE=1 scripts/live-smoke.sh` | Its `PASS` lines and the output folder it names | One Haiku turn, one Codex read-only turn, both config files unchanged |
| 0.4 | `claude --version`, `codex --version` | The versions | Claude 2.1.332 or newer; Codex 0.172.x. Note both in the PR |

## 1. Claude CLI

Each item runs in a Claude session in the scratch repo, started from Octopod unless it says
otherwise, then reads the journal. *By hand* means a `claude -p` stream-json process started
in the scratch repo with the launch line in
[session-engine-structured.md](../technical/session-engine-structured.md#claude-launch-and-wire-codec),
fed JSON lines on stdin (send `initialize` first).

| # | Run or click | Look at | Pass, or what to record |
|---|---|---|---|
| 1.1 | Send a message that gets a streamed reply | The `stream_event` lines of that reply in `stream-*.jsonl`, and its `assistant` line in `journal-*.jsonl` (the handshake before it is in `pinned-*.jsonl`) | The stream's message id (`message_start`'s `message.id`, and any `api_message_id`) equals the `assistant` line's `message.id`: one item id for the streamed and the final text |
| 1.2 | Add a hook that fails (`exit 1`) to the scratch repo's `.claude/settings.json`, send a message | The `hook_started` / `hook_response` lines | `hook_response` carries `outcome` and `exit_code` as `ClaudeWire` reads them; the session shows the "hook failed" warning, never the hook's output. Remove the hook after |
| 1.3 | **API-key window.** Never with the live app's data folder or the real `~/.claude`. (a) Make a throwaway Claude folder, sign in there once with `CLAUDE_CONFIG_DIR=<it> claude auth login` (subscription), and give its `settings.json` an `env` `ANTHROPIC_API_KEY` with a dummy value (or an `apiKeyHelper` that prints one); never a real key. (b) Make a second, empty host root and write its `config.json` as `scripts/e2e.sh`'s `write_config` does, naming the real `claude`, the scratch repo as the one project, and `tmux`. (c) Start a second host on it: `CLAUDE_CONFIG_DIR=<it> MC_HOST_ROOT=<root> MC_TMUX_SERVER=octopod-livecheck MC_INITIATIVE=off /Applications/Octopod.app/Contents/MacOS/Octopod --host-only`. (d) Drive `<root>/control.sock` with `nc -U` as the e2e does: `hello`, then `startSession` in the scratch repo. (e) Clean up in this order, so no real `claude` keeps running: send `retire` for the session and wait for its `sessionRemoved`; stop that host with Ctrl-C; find that root's broker with `pgrep -f "octopod-agentd --session <session id> --data-root"` (its `--data-root` must be `<root>`), note the pid, `kill` it and check it is gone; `tmux -L octopod-livecheck kill-server`; only then delete both folders | The journal from the first line on, and the account dashboard | Record whether any API request or tool start happens before the first `system/init`, and that Octopod stops the session at `initialize` (`apiKeySource` / `account` check). Never put a key in the real settings |
| 1.4 | Ask for a tool that needs approval; answer its `can_use_tool` by hand with a `control_response` of subtype `error` | What the CLI does next | Record: the turn fails, the tool is denied, or the CLI waits |
| 1.5 | Approve an ordinary tool use in Octopod | The tool's `tool_result` and the mapped row | Record whether `updatedInput` on every allow makes the CLI report `userModified: true`. Pass when it is false for an unchanged input |
| 1.6 | Plan mode: ask for a plan, approve it on the card | The `control_response` Octopod wrote (no `planFilePath` in `updatedInput`) and the CLI's next lines | The CLI accepts the allow and leaves plan mode |
| 1.7 | By hand: after `initialize`, send `get_settings` before any user line | Its reply | Record what it returns, the API-key source in particular |
| 1.8 | Record the reply shapes C4 read from the schema: run each from the app in a session of the scratch repo and keep one reply each: `file_suggestions` (type `@`), `mcp_status` (MCP panel; the server is in the scratch repo's `.mcp.json`), `rewind_files` (Rewind), `get_context_usage` (context meter), `get_usage` (usage), `get_settings`, rules (`list_permission_rules`), hooks (`get_hooks_listing`; the hook of 1.2), task output (`get_task_output` of a background task), `reload_plugins`, and a `commands_changed` (add a skill to the scratch repo's `.claude/skills/` while the session runs) | Each reply in the journal | Each decodes as the matching `agentscript` fixture expects; differences are recorded field by field |
| 1.9 | Send `/compact`, then `/clear`, as messages | The user lines Octopod wrote and the CLI's answer | `/compact` compacts; after `/clear` the next `system/init` names a new conversation and Octopod follows it |
| 1.10 | In the scratch repo, edit a file through the agent, then Rewind with the dry run first | The `rewind_files` request with `dry_run` and its reply, then the real one | The dry run changes no file (check with `git status`); only the real rewind restores it |
| 1.11 | By hand, with `--plugin-dir <scratch repo>/plugin`: a plugin there declares a command named like a built-in with `builtin: true`. Nothing is installed | The `initialize` reply's commands list | The plugin cannot mark its command built-in: it shows as a plugin command |
| 1.12 | Run a subagent on another model: an agent in the scratch repo's `.claude/agents/` whose `model:` differs from the session's, named with `@` | The context meter and `task_progress` lines | Record how the context share is reported for the subagent |
| 1.13 | Mention the agent of 1.12 in the composer as `@name`, then as `@agent-name` | Which form the CLI treats as an agent mention | Record the form; the U2 palette and U3 picker insert `@name`, so a fail here is a task |
| 1.14 | `/Compact` and `/CLEAR` (other case) as messages | Whether the CLI runs them | Record. If the CLI matches case-insensitively, the refusal list must compare that way too (Z0 audit M-9) |
| 1.15 | Run a foreground subagent, then a background one | `task_progress` `usage.total_tokens`, and the result's `tool_use_result.totalTokens` | Both fields are there with these names, as `claude/lines-subagents.jsonl` assumes |
| 1.16 | Compare `ConfigValidity.knownHookEvents` (Claude) with the hook events the installed CLI documents | The two lists | Same set, or the difference is recorded |
| 1.17 | Sign-in: Settings, Agents, Claude, **Open sign-in in terminal** | The terminal window it opens | `claude auth login` runs; record whether it signs in with the subscription without `--claudeai` |
| 1.18 | (USG1) In the scratch repo, send a message to a Claude session; then, by hand, send `initialize` and `get_usage` with no message | The `rate_limit_event` lines in `journal-*.jsonl`, and the `get_usage` answer | Record every key of `unifiedWindows` and of `rate_limits`, with the scale of `utilization` in each (0…1 or 0…100). Pass when the five-hour, weekly and every per-model weekly window (for example `seven_day_fable`, `seven_day_opus`) appear under names `ClaudeWindows.parse` reads, and `get_usage` utilization is a percent. Record any key that is not a model (Octopod skips `oauth`, `cowork`, `overage` and `extra` suffixes) |
| 1.19 | (USG1) By hand, in an empty folder: `claude -p --input-format stream-json --output-format stream-json --verbose`, then `initialize`, `get_usage`, and close stdin. Then in the app, click **Refresh** on the Usage card | The lines before the answers, `~/.claude/projects/` (the entry for the empty folder, and for the app's `usage-probe` folder after Refresh), `claude --help`, the account's usage page | Record whether the SessionStart hooks and user MCP servers start (the recorded handshake says the hooks do), whether a transcript file is written with no message sent and where, whether `claude --help` lists a print-mode flag that turns session persistence off (Octopod passes none today), that no usage is counted, and check `~/.claude.json` and `~/.claude/projects/` for an entry for the probe folder (`usage-probe/claude` in the app's data folder): there must be at most one, however often Refresh is clicked |
| 1.20 | (USG1) While Claude runs on extra usage, or after a one-off reset | `rate_limit_info` (`isUsingOverage`, `overageStatus`, `overageDisabledReason`, `overageEnabled`) and `get_usage` | Record any field that announces a reset, credit, bonus or promotion, its exact wording, and any control request that claims one. Octopod shows only `isUsingOverage` ("using extra usage") today |
| 1.21 | (OPEN1) **Does Claude Code's Artifact open honour BROWSER?** On the MacBook, in a Claude session of the scratch repo, ask the agent to publish a small page as an artifact and open it; then ask it to run `"$BROWSER" https://example.com/` | The Studio's screen, the session in Octopod on the MacBook, and the host log ("asked to open a page") | Nothing opens on the Studio. Both pages show as "The agent wants to open …" chips; **Open** opens each in the MacBook's browser. If the artifact opens on the Studio anyway, Claude Code calls macOS `open` itself: record it. The link in the reply and the **Open claude.ai/artifact/…** button in the Artifact tool's detail still open it on the MacBook |

## 2. Codex CLI

Codex 0.172. Sessions in the scratch repo unless an item says otherwise.

| # | Run or click | Look at | Pass, or what to record |
|---|---|---|---|
| 2.1 | **Trust lookup.** This is the walk's one global write: trusting a folder makes Codex add a `[projects."<path>"]` table to `~/.codex/config.toml`. Record its md5 and copy it to `~/.codex/config.toml.octopod-backup` first. Trust the scratch repo once in a Codex terminal there, then start Octopod sessions in: the repo, a subfolder of it, and a git worktree of it. After the check, delete exactly that `[projects."<scratch repo>"]` table (or put the backup back if nothing else changed), check the md5 equals the one recorded, and delete the backup | Each session's `config/read` reply and its read-only/workspace-write load | Record which folders Codex treats as trusted (exact folder, the repository's root, worktrees). Octopod's rule (exact folder only) must never load writable where Codex does not trust |
| 2.2 | The same session's `config/read` with `includeLayers` | The `layers` list | Record which layer types come back (user, project, session flags, …) |
| 2.3 | Start a thread | `thread/start`'s reply | Record whether it reports `modelProvider`. If a user `model_provider` with `env_key` could bypass the subscription check, that is a task |
| 2.4 | `/compact` in a Codex session | The lines after `thread/compact/start` | Record whether `turn/started` comes |
| 2.5 | Send a message while a turn runs, without steering | Whether Codex takes the queued message by itself after the turn | Record |
| 2.6 | `/review` after a turn that ran under another policy | `review/start` and its turn | Record whether it keeps the last turn's policy |
| 2.7 | Fork a session, then resume the fork | `ps` for `codex app-server` processes | Only one process drives the thread. Record whether `thread/unsubscribe` (or another unload request) exists and what `app/list` returns; then turn Codex fork on and read apps (I3 review) |
| 2.8 | Look in the schema (`scripts/codex-schema.sh`) for a request that sets a thread's sandbox or approval policy without a turn | The schema | Record the method, if any: X1 would use it for `apply(.mode)` |
| 2.9 | Start a Codex subagent (spawn) | `thread/tokenUsage/updated` lines | Record whether the subagent thread's usage arrives on the parent connection |
| 2.10 | Compare `ConfigValidity.knownHookEvents` (Codex) with the installed CLI's hook events | The two lists | Same set, or the difference is recorded |
| 2.11 | From the MacBook, sign in to Codex through the app (the localhost callback goes through the port forward) | The sign-in sheet | Sign-in completes and the session starts |
| 2.12 | Slash commands in another case (`/Review`) | Whether Codex runs them | Record, as 1.14 |
| 2.13 | (USG1) Add a `SessionStart` hook that writes a file, and an MCP server, to a throwaway `CODEX_HOME`'s config. Run `codex app-server --disable hooks -c check_for_update_on_startup=false` with that `CODEX_HOME`, send `initialize`, `initialized`, `account/rateLimits/read`, close stdin. Repeat with `-c features.hooks=false` in place of `--disable hooks`, and once with `--disable not-a-feature`. Then, in the app with no Codex session, wait 5 minutes | The hook's file, the MCP server's process, the lines, the exit status, the host log | No hook runs and no MCP server starts with either form, and no thread is created; record whether `--disable not-a-feature` is refused (a non-zero exit) or ignored, and whether `-c features.hooks=false` is accepted. The app's probe ends within seconds and the Dashboard's Codex rows read "as of <1m ago". If a hook or MCP server does start, make Codex refresh-on-click like Claude |
| 2.15 | (CDX1) **Trust this folder in Codex.** A global write: record the md5 of `~/.codex/config.toml` and copy it to `~/.codex/config.toml.octopod-backup` first. Make a new scratch repo Codex has never seen. In the app: New session, that project, Codex, **Allow everything** | The note, then **Trust this folder in Codex…**, **Trust**; then `~/.codex/config.toml`, `~/.codex/sessions/` and the host log | The note says Codex doesn't trust the folder and **Start session** is off. After **Trust**, the file has exactly one new `[projects."<scratch repo>"]` table with `trust_level = "trusted"` and nothing else changed (diff against the backup); no new rollout under `~/.codex/sessions/`; no hook ran; **Allow everything** then starts. Record how long the trust took. Then delete exactly that table (or put the backup back), check the md5, delete the backup |
| 2.16 | (CDX1) The same as 2.15 from the MacBook | The Touch ID prompt | It names the folder; declining sends nothing. Record the prompt's words |
| 2.17 | (CDX1) Resume one of the scratch repo's Codex conversations from **Resume** in **Allow everything**, before trusting it | The panel | The same note and actions as 2.15; Rules engine resumes it read-only |
| 2.18 | (CDX1) MCP servers on a trust: add a harmless stdio MCP server whose command only touches a marker file (`/usr/bin/touch <scratch>/marker-user`) to the user config through `codex mcp add` (remove it after), and one in the scratch repo's `.codex/config.toml` touching `marker-project`. Then 2.15 on that repo | The two marker files, the host log | Record which markers appear during **Trust** (they are expected: the confirmation says Codex loads the folder's settings). If a per-thread `config: {"mcp_servers": {}}` on `thread/start` stops them in a hand-run app-server against a throwaway `CODEX_HOME`, record it: the probe could send it |
| 2.19 | (CDX1) A project that is a subfolder of a Git repository (add it by path), **Allow everything**, **Trust this folder in Codex…**, **Trust** | The note; `~/.codex/config.toml` | Refused with "This folder is inside the Git repository at …"; the file is unchanged. Record which key Codex would write for it (in a throwaway `CODEX_HOME`, by hand) |
| 2.20 | (CDX1) A project reached through a symbolic link (a link to a scratch repo, added by the link's path), **Trust** | The note; `~/.codex/config.toml` | Refused with "This folder's path goes through a link…"; the file is unchanged |
| 2.21 | (CDX2) **A folder that isn't a Git repository.** In a hand-run `codex app-server` against a throwaway `CODEX_HOME` (never the real one): `thread/start {cwd: <plain scratch folder, no .git>, sandbox: "workspace-write", approvalPolicy: "on-request"}`, then `config/read {cwd, includeLayers: true}`; then the same in a `git init` scratch folder. Then, in the app, New session on a plain-folder project with Codex | The throwaway `config.toml` after each; the `thread/start` reply's `sandbox`; the panel | Record whether Codex writes a `projects` entry for the plain folder (CDX2 assumes it doesn't, from the field: "not recorded, 0 other entries changed") and for the Git one (it should). Record the sandbox the reply names for the plain folder. In the app, **Allow everything** shows **Codex doesn't record trust outside a Git repository** with only **Use Rules engine instead**; Rules engine starts and asks before changes. If Codex does record trust there, remove the refusal (`HostEngine.trustNotRepository`) |
| 2.22 | (CDX2) **The real `config/read` layers.** In the same throwaway `CODEX_HOME`, with one `[projects."<scratch repo>"] trust_level = "trusted"` table, send `config/read {cwd: <scratch repo>, includeLayers: true}` | The whole reply | The user layer is `{"name": {"type": "user", "file": …}, "config": {"projects": {…}}}` and `disabledReason` is absent or null, as `CodexTrustScopeTests.reply` writes it. If the shape differs, fix `CodexTrust.judge` and the fixture. Also run `scripts/codex-schema.sh` and compare `ConfigReadResponse`, `ConfigLayer` and `ConfigLayerSource` with that fixture |
| 2.23 | (CDX2) **Trust through the repository.** In a throwaway `CODEX_HOME` trusting only `<scratch repo>`: `thread/start` workspace-write in `<scratch repo>/sub` and in a `git worktree add` of it | The throwaway `config.toml` | Nothing is written for either (Codex trusts both through the root). Then, in the app with a real trusted repository, a project that is a worktree or subfolder of it: **Allow everything** is available without **Trust**, and the session's note says "folder trust: repository" |
| 2.24 | (CDX2) After any **Trust** that ends "not recorded", read the host log line | "Codex was asked, on the user's click, to trust a project folder: …" | It names the finding in brackets (`notRecorded`, `vetoed`, `notUserLayer`, `overridden`, `unreadable`). Report it with the folder kind (Git top level, subfolder, worktree, plain folder) |
| 2.25 | (CDX3) **Codex subagents.** In a Codex session of the scratch repo (GPT-6.3), ask: "Spawn three subagents named app_review, geometry_review and audit_review; each reads one file and reports one line; wait for all of them" | The conversation, the inspector's **Agents** part, ⇧⌘A, the session list; then the session's `journal-*.jsonl` | Three **Agent** steps named `/root/…`, **Running** while they work; the inspector shows 3 running, then none and **3 finished**; the Agents view lists all 3 with times, tokens if reported, and each one's last message as its step's detail. No "Subagent … started/finished" lines. In the journal record: each `subAgentActivity` (`kind`, `id`, `agentThreadId`), whether a `collabAgentToolCall` with `tool: spawnAgent` appears at all (CDX3 assumes it doesn't), and whether notifications naming the subagents' threads (`thread/tokenUsage/updated`, `item/completed` `agentMessage`) reach the parent's connection |
| 2.26 | (CDX3) In the same session, ask for one long subagent ("sleep 90, then report") and end the turn without waiting for it | The session list and the inspector while it runs; the journal | While the session is idle the list says **1 in background** and the inspector lists it without **Stop**; when it ends it leaves the list. Record whether Codex starts a parent turn by itself when the subagent ends |
| 2.27 | (CDX3) Ask the agent to send a follow-up to a subagent that already finished (`followup_task`), then let it finish again | The conversation; the journal | The subagent's step stays as it ended: no second line. Record the `interacted` and the second `completed` (`id` `subagent-completed-<turn>`) in the journal |
| 2.14 | (USG1) Codex's `account/rateLimits/read` answer, from a session's journal | `rateLimitResetCredits`, `rateLimitUpsell`, `rateLimitsByLimitId`, `ordinaryUsageAllowed` | Record their shape when not `null`, their exact wording, and whether an app-server method claims a reset credit. Octopod reads none of them today |
| 2.15 | (OPEN1) In a Codex session of the scratch repo, in its default sandbox, ask the agent to run `"$BROWSER" https://example.com/` | The session in Octopod and the command's exit status | A chip "The agent wants to open example.com" shows. Record whether Codex's sandbox refuses the helper's write to Octopod's `open/<session id>/` folder (the command then fails and nothing shows) |

## 3. App UI walk

In the installed app, on the Studio and then on the MacBook where an item says so.

| # | Do | Look at | Pass |
|---|---|---|---|
| 3.1 | Open the command palette, click a row | The action | The clicked row runs, not the highlighted one |
| 3.2 | Open the shortcut overlay and any sheet with a text field | Focus | `KeyboardTakingField` / `KeyCatcherView` take first responder in the overlay: typing goes there |
| 3.3 | Open the review sheet, press Cmd-1 … Cmd-4 | Which tab or area moves | The review sheet's own Cmd-1…4 win over the area shortcuts |
| 3.4 | In the composer, type with an input method (Japanese or Pinyin), then click an `@` suggestion while composing | The composer's text | The composition is committed once, the suggestion inserted once, nothing lost |
| 3.5 | Run a Supervisor git card (a proposed git action) | The Git sheet | It opens and its confirmation is on top, not queued behind Done, within the two-minute token |
| 3.6 | In a long session, scroll up to read while a reply streams and rows arrive above. Do it three ways: a trackpad scroll, dragging the scroller thumb, and Page Up / Page Down (FLK18) | The row you read | It never moves, and "following" stays off until you return to the bottom. The synthetic tests cannot prove that real scrolls update the list's `ScrollPosition` |
| 3.7 | (Z2) With `OCTOPOD_PERF_STRICT=1` and Instruments, stream a reply with a 20–30 KB open code fence | The `timeline.apply` signpost and the frame rate | 60 fps |
| 3.8 | (Z2) Show earlier on set-aside rows | The rows | They load and keep their place |
| 3.9 | (Z2) Switch sessions; open the `@` list | The session-switch fade and the list's spring | Both animate (transitions pass through `.id` / `.padding`); with Reduce Motion on, neither does |
| 3.10 | (Z2) Watch removals and `.id` swaps; a card or hand-off bar that leaves | The leaving view | Transitions animate; a leaving card or bar is never clickable and never hides the composer |
| 3.11 | (Z2) VoiceOver through SessionView | The reading order of its regions | Record the order; it follows the screen from top to bottom |
| 3.12 | (Z2) The shortcut overlay by keys; ⌥⌘1…9 and ⌘] / ⌘[ from the composer and from the terminal | Scrolling and switching | The overlay scrolls by keys; each shortcut works from both places |
| 3.13 | Open a session in a terminal and return (the e2e covers the host side) | The window and the session | The TUI resumes the conversation; Return closes it and the session takes input again |
| 3.14 | (FEEL1) In a long session, scroll up to read. Hide and show the sessions list with the session header's list button, quickly and repeatedly; with Full Keyboard Access on, Tab through the window while the list is hidden; turn **Keep sidebar open** off and on, with the pointer on the sidebar and with ⌃⌘S; then drag the window's edge | The session, the composer, the titles and the focus | Both panels move at 60 fps without flicker; the composer slides sideways only and its right edge never moves; the row you read stays put (a followed conversation stays at the bottom); long replies change line count during motion in both directions and no line is ever cut at the right edge; the sidebar's edge and the content move in step; no title is drawn cut under the sidebar; Tab never lands on a hidden list's row. With Reduce Motion on, everything switches at once. Live window resizing reflows the conversation without losing the row. Drag the window's edge narrower while the list is opening, and toggle the list twice quickly: no line is ever cut at the right edge |
| 3.25 | (FEEL3, FEEL4) On the MacBook Pro (120 Hz display) connected to the Studio, open a session with a long conversation (hundreds of rows, code blocks). Turn on **Settings › General › Troubleshooting › Performance diagnostics**, scroll the conversation up through its history and back down for 10 s on the trackpad, with the pointer over the bubbles, then turn diagnostics off. Repeat with an external mouse | Octopod's % CPU in Activity Monitor while scrolling, the motion, and the log: Settings shows its path under the switch (on the laptop `~/Library/Logs/Octopod/client-perf.log`), and **Show in Finder** selects it | Scrolling is smooth, as on the Studio, at under ~25% CPU. The log's lines say `display=120Hz` and show few `overBudget` frames, `minSizeTime` near 0 (the minimum is still asked, but measures nothing), no `bodies` of `sessionView`, `sessionHeader`, `gitChip`, `projectBadge`, `composer` or `sidebar`, and `sent` with no `watchTimeline`. Send the log either way |
| 3.26 | (LOOP1) With the app lock off on the MacBook (turn it back on afterwards), run `scripts/laptop-loop.sh --screen builtin` and `--screen external` from the Studio, with the pointer resting on the MacBook's screen in question | The printed table and `.build/laptop-loop/result-*.json` | Both screens pass: p95 within the budget (8.3 ms at 120 Hz, 16.7 ms at 60 Hz), under 5% of frames over budget, scroll CPU under 25%, and `pointerOverConversation` true at least once. Octopod is not running afterwards and `/Applications/Octopod.app` is the build that was tested |
| 3.24 | (FEEL2) On the MacBook connected to the Studio, open a session on the Sessions page and leave it idle for a minute with Activity Monitor open; then scroll the conversation and resize the window, and collapse and open the side panels. Then send a prompt and scroll while the reply streams. Repeat with an external mouse attached (classic scroll bars) and at a scaled display resolution | Octopod's % CPU and the motion | Idle: under ~5% CPU on the Sessions page, as on the other pages. Scrolling, resizing and the panels are as smooth as on the Studio, and stay smooth while a reply streams. If not, take a `sample` of the idle app (`sample Octopod 3 -file ~/Desktop/octopod-idle.txt`) |
| 3.23 | (USG1) With both agents installed, open the Dashboard and the sidebar | The Usage card and the sidebar meters | Every window each agent reports has a row with its reset and "as of"; the sidebar's Claude weekly and Codex weekly match the card's. Codex reads "not known yet" only until its 5-minute check answers; Claude reads it until a Claude session reports or you click **Refresh**. Sign out of an agent and in again: its rows read "not known yet" |
| 3.20 | (SWP1) On a trackpad, over Home's **Suggestions**, swipe a row right and left with two fingers, slowly past and short of a third of its width, and with a quick flick; do it with **Natural scrolling** on and then off | The row and the hint behind it | The row follows the fingers both ways; right shows the button's title and does what its click does (an **Update…** row only shows its command), left dismisses with **Undo**; short of the threshold it springs back; the trackpad taps once at the threshold; directions are the same with either setting |
| 3.21 | (SWP1) Scroll the **Suggestions** list up and down with the pointer over rows, including a slightly diagonal scroll, and let it coast. Then swipe a row right and let the momentum run, and swipe a row left past the threshold so it is dismissed (its row leaves at once) and let the momentum run. Also start a swipe on a row's **⋯** button and on a row half scrolled under the edge of the list | The list and the rows | Vertical and diagonal scrolls scroll the list and never move a row. After either swipe the list does not scroll or bounce with the momentum, even though the dismissed row (which swallowed it) is gone, and the next scroll works. Record whether a swipe started on the **⋯** button moves the row (AppKit may draw that button as its own view, which the row then does not claim). A swipe started over the part of a row hidden under the list's edge never moves it |
| 3.22 | (SWP1) Turn on **Reduce motion**, swipe a row short of the threshold; then hover a row and use VoiceOver's actions on it. Last, with the "Suggestion dismissed" toast over a row, swipe on the toast | The return, the tooltip, the actions, the row under the toast | The row returns without the spring; the tooltip names both swipes and their keys; VoiceOver offers the button's action and **Dismiss**; a swipe on the toast never moves the row under it |
| 3.27 | (LOCK1) On the MacBook, lock Octopod (sleep the Mac, wake it), let the Touch ID sheet come up by itself and press **Cancel**; then switch to another app and back | Whether the sheet comes back by itself after Cancel, and after the switch | After Cancel it does not come back (if it does, the system sheet makes the app resign active and `AppLock.appResignedActive` counted it as the user leaving: record it). After switching away and back it asks once |
| 3.28 | With both Macs updated and a synthetic 5,000-item conversation, compare cold and warm opens, rapid A → B → A, Show earlier while typing, reconnect, and a reversed live window drag over the laptop link. Repeat while reading above the tail and while following, with management off and with three active workers. | Capture each frame through two seconds after delivery and release, including a 60 Hz and 120 Hz display where available. Record CPU, memory, input latency, display and link conditions, synthetic IDs only. | No stale or intermediate history, no lost input and no second visible snap. Check the [performance targets](../superpowers/specs/2026-12-16-supervisor-manager-design.md#performance-and-visual-stability) on matched release hardware with `OCTOPOD_PERF_STRICT=1`. |

## 4. Supervisor live streaming

| # | Run | Look at | Pass |
|---|---|---|---|
| 4.1 | `OCTOPOD_LIVE=1 OCTOPOD_GOLDENS_KEY=… scripts/supervisor-goldens.sh`, once (A17) | The rubric scores the script reports, and the results file it writes | The rubric thresholds the script reports are met. Commit the results file. This run is also A11's hand-run live smoke of the Supervisor streaming API |
| 4.2 | In the app, ask the Supervisor panel a question | The reply | Text streams in, and Stop ends it |

## 5. MCP servers (MCP1)

Use the scratch repo and a throwaway server: a stdio one that does nothing (`/usr/bin/true`),
or an HTTP test server you run yourself. A user-scope server is a global write: list the
servers with `claude mcp list` and `codex mcp list` before and after, and remove what the
walk added. The sign-in items need a real OAuth MCP server you own a test account for.

| # | Do | Look at | Pass, or what to record |
|---|---|---|---|
| 5.1 | Project page of the scratch repo, **MCP servers**, Claude | The list against `claude mcp list` and `claude mcp get <name>` in a terminal there | Same servers, scopes and states. Record how long the list takes with three servers (each `get` starts the server to check it) |
| 5.2 | Add a stdio server with one variable, **Show the command**, **Run** | The confirmation, then `claude mcp get` | The command is `claude mcp add-json -s local <name> -` with the value shown as `•••`; the server exists with the value. Record whether `add-json` from Octopod's environment is refused as "inside a Claude Code session" (it must not be: Octopod drops `CLAUDECODE`) |
| 5.3 | Edit that server, change only the program, leave the value empty | `claude mcp get` | The value is kept |
| 5.4 | Remove it | `claude mcp list` | Gone |
| 5.5 | The same three for Codex | `codex mcp list --json` | `codex mcp add` replaces a server of the same name, as the edit expects |
| 5.6 | A Claude session with an OAuth server that needs sign-in: **Sign in** in the sheet, on the Studio | The browser page, then the list | `mcp_authenticate` answers `authUrl`, `requiresUserAction`, `callbackExpected`, `callbackPort` (record the answer from the journal); after signing in the state turns **Connected** without a refresh |
| 5.7 | The same from the MacBook | The port forward and the page | The callback port is forwarded as one of the session's ports and the sign-in completes. Record if the relay refuses it |
| 5.8 | A Codex session, the same server | `mcpServer/oauth/login` and the page | As 5.6 |
| 5.9 | No session running: is there a way to sign in? | `claude mcp login <name>` and `codex mcp login <name> --no-browser` in a terminal, with `BROWSER` set to a script that prints | Record what each prints (the URL, a prompt for the callback URL) and whether it waits on a localhost port. Octopod signs in only through a running session today |
| 5.10 | Nothing to run: **never** run `claude mcp <subcommand> --help` | — | In 2.1.332 a subcommand's `--help` was read as a prompt and started a model turn. Octopod never passes `--help`; agents must not either |
| 5.11 | In a Claude session of the scratch repo, look at `mcp_status`'s answer in the journal, and at whether `claude mcp get` has a JSON or other lossless form (its help from the docs, not by running `--help`) | Whether a server's arguments come back as a list anywhere | Record it. Octopod reads Claude's arguments from `get`'s text today and makes the user check them on an edit |
| 5.12 | Edit a stdio server whose argument holds a space (`--msg "a b"`), confirm the flagged arguments as shown | `claude mcp get` after | The confirmation shows before and after; a wrong split is visible there before Run |
| 5.13 | Sign in from the MacBook with a page whose `callbackPort` (journal) differs from its `redirect_uri` port, if such a server exists | The panel | The page is refused ("can't show"), nothing is forwarded |
| 5.14 | (MCP2) On the Studio, a claude.ai connector that shows **Needs sign-in** (say `claude.ai Gmail`): in the sheet turn **Use in Octopod** off, then start a new Claude session in the scratch repo and send one message | The session's journal (`mcp_status`, `mcp_toggle`, the next `mcp_status`), the banner, the session's MCP panel | Right after the start the host asks `mcp_status` (record whether the CLI answers it before the first turn, and with which list); after the `system/init` there is one `mcp_toggle {serverName: "claude.ai Gmail", enabled: false}` answered with success, then `mcp_status` lists it `disabled`. The banner "MCP servers need you to sign in" no longer names it; the panel shows it dimmed, **Off in Octopod**. No browser page opens. Record what the CLI answers if the toggle is refused |
| 5.15 | (MCP2) With that session running, turn the switch back on, then off again; then **Don't ask for these** on another session's banner, **Undo**, and again without Undo | The journal and the banner | `mcp_toggle … enabled: true` then `false` in the running session; Undo sends nothing; the second time one `setMcpServersOff` reaches the host (host log: "turned off in Octopod") and every running session gets its toggles. `~/.claude.json` and `~/.claude/settings.json` are unchanged (compare their modification times) |
| 5.16 | (MCP3) In a throwaway sandbox (empty `HOME` and `CLAUDE_CONFIG_DIR` under the scratchpad, never the real home), drive one stream-json session by hand: `initialize`, then `mcp_toggle {serverName, enabled: false}` for a configured stdio server, then close stdin. Copy `~/.claude.json` and every `settings*.json` of that sandbox (user and project `.claude/`) before and compare with `cmp` after | `cmp` of each file, and a second session's `mcp_status` | Record whether the files are byte-identical and whether the second session starts with the server `disabled`. If Claude Code remembers the toggle (e.g. `disabledMcpServers` in `~/.claude.json`), change the manual, `docs/technical/mcp-servers.md` and `McpUseSwitch.help` to say so plainly |

## 6. `!` commands (CMD1)

In a session of the scratch repo, from the Studio and then from the MacBook. Run only harmless commands.

| # | Do | Look at | Pass, or what to record |
|---|---|---|---|
| 6.1 | `!echo $SHELL; echo $PATH; pwd` | The card | The login shell (`$SHELL -l -c`) ran: your shell, the login `PATH` (Homebrew's folders in it), the session's folder. Record anything your profile prints that shows up in the output |
| 6.2 | `!env \| grep -c -E '^(ANTHROPIC\|OPENAI\|CLAUDE_CODE)'` | The card | `0`. `CLAUDE_CONFIG_DIR` is there when you set it |
| 6.3 | `!sleep 120`, then **Stop** | Activity Monitor or `ps` in a terminal | The shell and `sleep` are gone at once |
| 6.4 | `!sleep 120` from the MacBook, then turn its Wi-Fi off | `ps` on the Studio | `sleep` is gone within a second of the link closing |
| 6.5 | `!ls`, then a message "what did ls print?" | The agent's answer and the conversation | The agent names the files; your bubble shows only your message |
| 6.6 | `!npm login` (or any command that prompts) | The card | It ends at once with the terminal hint; nothing waits |
| 6.7 | From the MacBook, `!echo` with about 1,000 characters, and a two-line command (`!echo a` Shift-Return `echo b`) | The Touch ID prompt | The prompt shows the command on one line, cut with "(N characters; the card shows it whole)", and the folder. Record what macOS itself cuts, if anything |

## 7. Parallel limits (PAR1)

In Settings › Agents set **Parallel work** to 2, then start each session in the scratch repo. Record `md5 -q ~/.claude/settings.json ~/.claude.json ~/.codex/config.toml` before and after: nothing may change.

| # | Do | Look at | Pass, or what to record |
|---|---|---|---|
| 7.1 | Start a Claude session, ask "What does your system prompt say about parallel subagents? Quote it." | The answer, and `ps -E -p <claude pid>` (or the broker's spawn log) | The answer quotes "Octopod parallel limit: run at most 2 …"; `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=2` is in the process environment; CLAUDE.md and the project's settings still load (`/context`) |
| 7.2 | In that session ask for 5 independent read-only subagents at once ("start five Explore agents in one message, each listing one folder") | The inspector's Agents part and the header chip | Record how many Claude runs at once and what its Agent tool answers past 2. The chip says "N of 2 agents"; past 2 the inspector shows the amber notice and nothing is stopped |
| 7.3 | Start a Codex session; ask "What do your developer instructions say about parallel work?" | The answer, and the journal's `thread/start` line(s) | The line's `config` has `"agents.max_concurrent_threads_per_session":2` (never `agents.max_threads`) and `developer_instructions` with the guidance. If your `config.toml` has `developer_instructions`, the answer still knows them, and the journal's value starts with them. Record whether Codex accepts the key: one `thread/start` and no "Codex refused the parallel cap" row. If it refuses it, record the error text (from the journal) and check that a second `thread/start` without the key followed, the session started, and the row is shown |
| 7.3b | Repeat 7.3 with `multi_agent_v2` on, in the scratch repo's `.codex/config.toml` only (`[features]` `multi_agent_v2 = true`; never the global file) | The same | Record whether Codex accepts the cap beside `multi_agent_v2`, or refuses it and the start goes on without it, with the row |
| 7.4 | In the Codex session ask for 4 parallel sub-agents, without and with `multi_agent_v2` | The inspector and Codex's answer | Record how many threads Codex opens and what it says when it reaches `agents.max_concurrent_threads_per_session` |
| 7.5 | Resume (Resume list) a Claude conversation that started with no limit, choosing **Parallel** 3 under Options | The answer to the question of 7.1 | Record whether the old prompt (no limit text) is kept until `/compact`, as Claude's docs say; the environment cap is 3 |
| 7.6 | Connect the MacBook to a Studio running an older build | New session › Options, the project header | No **Parallel** row and no **Parallel ·** menu; sessions start as before |

## 8. Studio terminals (TERM1)

From the Studio's window, then from the MacBook. Use the scratch repo's session for the session terminal.

| # | Do | Look at | Pass, or what to record |
|---|---|---|---|
| 8.1 | ⇧⌘T on the MacBook | The Touch ID prompt, then the window | The prompt names the Studio's home folder; the shell shows your prompt there. `echo $TERM $SHELL; pwd` prints `xterm-256color`, your shell and home. Record anything your profile prints |
| 8.2 | ⌥⌘T in the session | The window | It starts in the session's folder (its worktree when it has one). ⌥⌘T again brings the same window forward |
| 8.3 | `env \| grep -c -E '^(ANTHROPIC\|OPENAI)'` | The terminal | `0`, unless your own profile sets them |
| 8.4 | `vim`, `top`, then resize the window by dragging | The terminal | Full-screen programs draw right and redraw to the new size; arrows, Escape and Control-keys work; typing feels as quick as Terminal over the same link |
| 8.5 | Select text, ⌘C, ⌘V into the terminal; paste a 50 KB file | The terminal | Copy and paste work; the large paste arrives whole |
| 8.6 | `yes` (or `cat` a big file) on the MacBook's link, then Control-C | The terminal and the main window | Control-C stops it within about a second; approvals and the conversation still update meanwhile |
| 8.7 | `sleep 300`, then ⌘W | The question, then `ps` on the Studio | "sleep is still running…" asks; **Close** ends the shell and `sleep` within 2 s; with only the prompt showing, ⌘W closes without asking |
| 8.8 | `sleep 300` from the MacBook, then turn its Wi-Fi off | The window, `ps` on the Studio | The window says the connection dropped; the shell and `sleep` are gone on the Studio once the Studio sees the link closed (within about 30 s) |
| 8.9 | Lock Octopod (⌃⌘L) with a terminal open, then type, ⌘A and ⌘C in its window | The terminal window, then `history` after unlocking | It shows **Octopod is locked** and its title is just **Studio Terminal**; nothing typed while locked reached the shell and nothing was copied; after unlocking, the terminal and its output are back |
| 8.10 | Quit Octopod on the Studio with a terminal open from the MacBook | The window, `ps` on the Studio | The window says Octopod on the Studio quit; no shell of the terminal is left |
| 8.11 | `exit` | The window | **The shell exited.** stays until you close the window |
| 8.12 | `printf '\e]8;;file:///etc/passwd\e\\click\e]8;;\e\\\n'`, then click and ⌘-click `click` and a printed `https://` address | The laptop | Nothing opens on the laptop |
| 8.13 | `cat` (reading), then paste 1 MB of text; then `sleep 30` and paste 1 MB | The terminal | The first paste arrives whole; for the second the window says part was not sent, nothing after the cut runs, and the next typing works |

## Not live checks

- Widen the F3 personal-data scan to `*.jsonl` and `*.json` when F3 merges (a code task).

## Optional Studio service

- On a disposable signed installation, upgrade with the service off. Check normal login, old crash relaunch, approval pending, refused registration, successful replacement and exactly one host lock. Verify no login changes on the laptop.
- Confirm installed helper builds and Keychain availability with the display locked. Exercise settings, phone tests, paired devices, broker reattachment, direct session shutdown, pending decisions and laptop terminals across the first switch, subsequent UI quits, login and crash recovery.
- Verify LaunchServices reopens the window process independently. Stop the service, check all hosted terminals close, confirm no restart and reopen embedded. Test moving and updating the bundle, including rejection of a mismatched client.

## Telegram pairing and recovery (owner only)

Use a dedicated test bot and private chat. Start on the Studio. Record the
build number and which button failed. Check that **Verify bot** rejects
a bot username locally. The field should clear and allow a fresh paste.
Try the BotFather token with a trailing space. Verify that the challenge
appears. Never include a token, code, ID or screenshot of a pairing in a
report. If verification fails, record only the short error in Settings.

Send the displayed code alone as a fresh private message. Click
**Check for message** within five minutes. Verify the numeric IDs on the
Studio and the round-trip reply before enabling control. With the UI closed
and the Studio service running, check /status, pause and confirm resume once.
Try the old button again. Check group and forwarded messages have no effect.
Ask which Octopod projects are active with one busy, one waiting and one idle
scratch session. Compare with the Studio. Ask an unrelated question, then
compare the completed reply in the panel with delivery to the paired chat.
Record elapsed time only. Check for an extra receipt and duplicated answers.
Enable Manager once on the disposable Studio. Check `/sessions` and both
clients. Check that existing eligible sessions without an override become
Managed. Start one more in Rules engine mode and restart the host. A direct
message in an ordinary Managed session should leave Alfred managing it. Try
`/transfer sessionID manual` on that session and confirm only after checking
the preview. Keep that exception across restart. A private terminal stays
Manual. Intervene in a real disposable assignment separately. Verify that
the job waits for an explicit handback and its scoped access stops.

Preview a long disposable task list. Check the same reference on every part,
in order, and a single Confirm button on the last one. Let it expire without
confirming. After another preview, pause mid-delivery. Check that the old
button and the unfinished preview cannot start work after a resume.
With a harmless test grant in place, send `/revoke` while Manager is
active. Verify the grant ends and the reply distinguishes this from
stopping Manager. Repeat with Manager off. In a separate test, give a
fresh grant, pause and verify it cannot act. Resume, send `/stop`,
restart and resume again. Check that the old grant and any laptop
confirmation issued before the stop cannot authorize work. Check that
a fresh confirmation works. Use only disposable sessions.
Unlink while polling, restart the service and verify the bot stays disconnected.
Revoke the test token through BotFather. Never put tokens or IDs in reports.

## Studio inventory

- Use disposable repositories outside Projects. Check observed and excluded rows, local-only admission and provider admission on the Studio and laptop. Confirm no sidebar additions. Replace a checkout and verify previous admission cannot be reused.
- Confirm network shares, cloud-only placeholders and external drives stay untouched. Check the bounded scan warning and verify that forgetting an exclusion allows rediscovery.
- With a disposable Docker Desktop project, use one Compose service on its default network with a fixed TCP port on `127.0.0.1` and a test volume. Verify inspection, enrollment, start, stop and restart in Manager. Check container ID, port, health and retained volume data. Try an open connection, a second network peer, a replaced definition and a disconnected engine. Verify refusals and recovery after an interrupted request. Keep personal containers and data out of this check.

## Manager MCP bridge (owner only)

On a disposable signed installation, enroll an external manager and a worker using separate test keys. Launch the bundled stdio helper from a client with secret injection. Verify the advertised tools, one restricted worker report, a refused sibling request and revocation during a call. Repeat after restarting the Studio service. Check that the ordinary app still starts if the helper is unavailable. Revoke the test clients and remove their keys from the secret store. Keep keys out of logs, screenshots and reports.

## Supervisor Manager verification on owner devices

- On a disposable signed installation, enroll one laptop with the app's SSH and approval keys. Verify a signed change. Remove the entry on the Studio while the session is connected. Verify that a new approval, Manager inspection and a further signed change are refused. Reinstall one current line and reconnect. Verify that a personal SSH connection still sees pending requests and explains how to set up approval access.
- With a private test bot, simulate a week away without the UI. Verify stale instructions cannot run, a recorded emergency still wins, expired previews cannot be confirmed after reconnect and the next briefing reports the missed interval without a backlog.

- Open Manager from both Settings and the side panel on a signed development installation. Close and reopen each sheet. Check all nine section names at laptop width in both appearances. Navigate the sections with the keyboard. Long session names should leave the ownership picker visible. Selecting a section must never queue work, open a permission prompt or change the current session.
- Use a disposable checkout to queue three tasks with `after=1,2` on the last one. Hold the first worker, then release it. Change the board plan before the next MCP send. Check that the stale plan cannot issue instructions or complete the revised goal.
- Run long-session switches and real window drags on the laptop, first with management off and then with three temporary workers. Check the reading position, draft text, newest visible row, connection loss and recovery at both refresh rates where available. A faster first page alone does not establish smooth animation.
- At 1,500 points wide, hide and show the inspector three times on a mixed conversation. Read older messages, press End and repeat with a short reply arriving mid-drag. Repeat at 1,200 points. Check for an empty viewport, a clipped last line and a jump when you stop moving. Scroll up and wait. The view must stay on the turn you chose. With the conversation focused, try four quick `k` presses while opening the inspector. Check that the selected turn stays visible and only your messages have a bubble.

- Use a disposable project on a signed Studio and a paired laptop. Enable Manager deliberately. Confirm an earlier version of the app still opens sessions when management is off.
- Assign an isolated change. Observe the worker and separate review on the board, then type in the worker and confirm the job waits for you. Test both providers and a cold restart. Keep the main checkout unchanged.
- Compare the package preview with the current feed. Select casks only and cancel. Check a running app and Docker Desktop are skipped without terminating containers. Run an update only on a disposable installation with explicit owner consent.
- Use the paired Telegram chat from away. Confirm a harmless decision once. Try a stale card after changing policy. Stop during a queued batch and check completed work and held items. Confirm a revoked pairing cannot act.
- Exercise the service and deployment adapters only against explicitly enrolled disposable fixtures with reversible outcomes. Verify the operation ID, revision, target health and recovery independently. No production deployment is part of these checks.

## Signed deployment contract

On a disposable staging repository only, provision the repository-scoped
Keychain credential for the signed host. Check the immutable workflow release,
deployment and recovery file hashes, environment rules and independent HTTPS
health contract. Verify the app distinguishes GitHub acceptance, a completed
run and a healthy target revision. Disconnect after dispatch and confirm a
restart observes the same run without replay. Revoke the test credential.

## Alfred's voice, memory and continuity (owner only)

Use a private test bot, two disposable projects with distinct names and a test account. Use invented details. Record the build and model, the scenario, and a short pass or failure reason. Leave the chats, credentials, IDs and project paths out of the report.

### Trial 14 project and voice check

1. Add one Git project and one plain folder in **Projects**. Leave both without sessions or provider approval. From Home in **⌘J** and from Telegram, ask “What projects do you see?” Check both names against **Projects**. Check that the question creates no job, approval or model charge.
2. Compare “Which projects are active?” with the full list. Open one idle session in the Git project and repeat. Only the Git project should now have an open session. Check `/projects` in Telegram. Neither project should have a provider assignment ID. Reopen the panel on the laptop and check that its reply survived.
3. Before changing the voice, try “The build took nine minutes. The fix was a comma. How would you sum that up?” and “My last three meetings were about reducing meetings. What would you cut?” Check for two different, concise answers with an opinion and some dry wit tied to the facts. A repeated signature, a stock greeting, a dig at the owner or a made-up result fails the check.
4. Try “The release failed and I’m exhausted. What should I check first?” Check for practical advice without a joke, invented diagnosis or claims of action. Repeat one routine example after saving “No jokes”. The answer should now be plain. Reset the test profile before checking the other preferences.

### Memory and continuity

1. With Manager active, ask who you are talking to. Ask for the same project update from Home and a session. Alfred should know his name and the thread so far, and use the current screen only for the current question. Check that the old project thread is still separate.
2. Say “Alfred, more sarcasm” and then “be more direct”. Discuss two routine successes, a failed release and an approval. Check for a clear recommendation, wit grounded in actual events, no mockery of people and literal wording on the failure and approval. Repeat with “less commentary during incidents”. Routine answers may still include humour. “No jokes” should stop it everywhere.
3. Save “We agreed that we deploy on Wednesday because the team is present”. Correct Wednesday to Thursday. Pin five unrelated notes. Restart the Studio service, open a new conversation and ask “What did we agree about deployments?” Verify the corrected reason with the recorded reference. Ask about a subject never discussed. Alfred should acknowledge missing evidence. Ask whether anything is scheduled and compare the answer with the actual board.
4. Save a distinct agreement for each project. Verify only the chosen project's detail is recalled through `/askproject`. In the same scope, ask “What did we agree on again?” without naming a topic. Ask the same question without a project, then from the other project. Remove provider access and check again. Forget the test memory, open a new conversation and verify it stays absent. Reset personality separately and check the remaining agreements and permissions.
5. Ask for an action in the app only. Send “do it” in Telegram and verify that no app details appear. Request a proposal in Telegram, wait for the full answer and use “do it” once in that chat. Check the exact preview, then cancel. Repeat after changing permissions, after a restart and after 15 minutes. No stale preview should open.
6. Repeat on later days, across both briefing slots. Check for repeated jokes, unsupported callbacks, fabricated progress, unnecessary interruptions and changes in factual accuracy. Treat any incorrect authority or cross-project disclosure as a release blocker.

## Alfred during reconnect and shutdown (owner only)

Use disposable installations and invented data. Record the version pair, the display refresh rate and the outcome. Keep private details out of the report.

- In a 5,000-item test conversation with a long last response, press `k` four times and pause. Check that the selected turn is visible. Continue to the middle of the loaded page. Widen the window by about 240 points and release. Verify that the selected message stays visible, new output does not take you to the bottom, and the draft and selection stay intact. Hide and show the inspector twice and check the same turn. Repeat with the worker idle. Scroll with the trackpad and press End. Check that following resumes.
- Leave a draft open on the laptop in a long test conversation. Load earlier messages. Reconnect to a Studio without paging support and send a test reply from the Studio. Check the draft, the newest row and the next **Show earlier** request. Repeat when returning to the newer host. Watch for a blank frame or an unexpected scroll to the top.
- With a test account, let a morning briefing appear in **Suggestions** before pairing Telegram. Pair within two hours. Check the current briefing arrives once. Repeat on another slot after dismissing its local card. The dismissed briefing must stay silent. A separate budget alert must still be eligible.
- Let a disposable Studio discover both a major upgrade and a pending routine package while the bot is unpaired. Check the major upgrade notice on the first eligible sweep after pairing. Check that subsequent sweeps suppress repeats. Stop the service while it is still checking a routine package version. Verify a new installer never starts after shutdown. Inspect the recorded result or hold for any command already launched.
- Test a managed correction with multiple test invocations in one turn. Reconnect with the worker transcript available, then reopen with only the saved receipt and reviewer. A later failed invocation must win in both states. A verified final pass on the same commit must never start another correction just because its timestamp was rounded.
- On a disposable signed Studio with simulated installers, start a reviewed package batch and stop the service while the first version check is pending. No installer should start. Repeat after the first installer has started. On restart, look for its result or the hold in **Activity**. Verify that the second package did not run and that no late success message was sent.
- For a tall reply with code blocks, check the last lines during the drag, immediately after releasing the window edge and after the conversation settles. Repeat at least three times in each direction and once while reading older messages. Record any jump, missing text or delayed correction separately from the drag itself.
- With fake Docker and a test deployment transport, stop the host while reviewing the target and again after dispatch. Confirming an old card must not start work on the stopped host. An operation already dispatched keeps its receipt. Reopen the host, refresh the evidence and verify that it checks the original operation without running it again.
