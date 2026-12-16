# Studio terminals

TERM1. An interactive terminal on the Studio, inside Octopod: a login shell in a session's
folder, or in the Studio user's home folder. It works the same from the Studio's own window
and from a laptop. The design is in
[2026-12-16-term1-studio-terminal.md](../superpowers/specs/2026-12-16-term1-studio-terminal.md).

This is not the old terminal view (`TerminalPane`), which attaches to an agent's tmux window
(the hand-off and the sign-in window, [session-engine-tmux.md](session-engine-tmux.md)). A
Studio terminal has no tmux and no ssh of its own: its bytes ride the control connection.

## Where the code is

| What | File |
|---|---|
| Wire types and limits: `TerminalPlace`, `TerminalSize`, `TerminalEnd`, `TerminalLimits` | `Sources/MCProtocol/StudioTerminals.swift` |
| Messages | `Sources/MCProtocol/Messages.swift` ([wire-protocol.md](wire-protocol.md#studio-terminals)) |
| The PTY and the shell | `Sources/MCHost/Terminal/PseudoTerminal.swift`, `Sources/MCHost/Terminal/TerminalProcess.swift` |
| The host's side: folders, opening, input, ending | `Sources/MCHost/Engine/HostEngine+Terminals.swift` |
| The client's model | `Sources/MCUI/Model/Terminal/StudioTerminals.swift`, `Sources/MCUI/Model/Terminal/AppModel+Terminals.swift` |
| The windows | `Sources/MCUI/App/StudioTerminalWindows.swift` |
| The view (SwiftTerm's `TerminalView`) | `Sources/MCUI/Views/Terminal/StudioTerminalView.swift` |

## Opening one

1. The client sends `readTerminalDirectory(place:)`. The host answers
   `terminalDirectory(place:directory:)`: for `.session(id:)` the folder of CMD1's `!` commands
   (`HostEngine.shellDirectory(of:)`: the session's worktree, else its project), for `.home` the
   home folder the host was given (`HostEngine.agentHome`).
2. On a laptop the client signs `PresenceStatement.studioTerminal(terminalId:place:directory:)`
   with Touch ID ([presence-and-phone.md](presence-and-phone.md)). It sends
   `openTerminal(terminalId:place:directory:size:proof:)` with the size its view laid out.
3. The host (`HostEngine.openTerminal`) refuses: a client without `ClientFeature.studioTerminals`,
   a size outside `TerminalLimits`, a place it cannot resolve, a `directory` that is not the
   host's folder byte for byte, a folder that is not there, more than `TerminalLimits.maxPerClient`
   (8) open terminals of this connection or `maxOnHost` (16) in all, and an id already open.
4. It builds the environment first: that is the handler's only wait, so the session, the folder
   and the counts it checks are the ones the terminal opens with. Then it starts the shell through `TerminalState.launcher`
   (`PseudoTerminalLauncher` in the app, a fake in tests), records the terminal
   (`OpenTerminal`: its client, place and process) and sends `terminalOpened` through the
   client's outbox. The reply itself is empty, so `terminalOpened` always comes before the first
   output.

The shell is `<login shell> -l` (`LoginShellPath.userShell`). Its environment is the agents'
(`AgentEnvironment.scrubbed`: AI-provider and agent variables dropped, `CLAUDE_CONFIG_DIR` kept,
the login shell's `PATH`), Octopod's opener as `BROWSER` for a session's terminal
(`withOpener`), and `TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=Octopod`, and
`LANG=en_US.UTF-8` when `LANG` is unset.

## The PTY

`PseudoTerminal.spawn`:

- `posix_openpt`, `grantpt`, `unlockpt`, `ptsname_r`.
- The host opens the slave itself (`O_NOCTTY`), sets the window size (`TIOCSWINSZ`) and
  `IUTF8`. macOS drops a size set before any slave is open. The host keeps this descriptor until
  the end: macOS also drops unread output once no slave descriptor is open.
- `posix_spawn` with `POSIX_SPAWN_SETSID`, `POSIX_SPAWN_CLOEXEC_DEFAULT`, an empty signal mask and
  every signal at its default. Its file actions open the slave by path as descriptor 0 and dup it
  to 1 and 2, then change to the folder. A session leader that opens a terminal makes it its
  controlling terminal. Nothing in the host forks.

`PseudoTerminal.run` starts two threads:

- **The exit watcher** waits for the shell to exit without collecting it (`Spawn.awaitExit`), so
  its pid, which is also its session's and its group's id, stays reserved.
- **The I/O thread** polls the master (non-blocking), a wake pipe and a timeout. It reads only
  while `TerminalSink.canSend` says yes; otherwise it polls again after 10 ms and the PTY fills,
  so the program writing waits. Input waits in a buffer of at most
  `TerminalLimits.maxPendingInput` (256 KiB) and is written when the master takes it. A resize
  is applied with `TIOCSWINSZ`, which sends SIGWINCH to the foreground group. On every wake (at
  least every 200 ms) it reads the foreground group (`tcgetpgrp`); a change goes to the sink:
  the program's name (`proc_name`), or nil when it is the shell's own group.

`TerminalSink.canSend` is true while the client's connection is open and its push lane holds
fewer than `TerminalLimits.outputBacklog` (16) lines. Each read is at most
`TerminalLimits.outputChunkBytes` (8 KiB): at most about 128 KiB of a terminal's output waits on
a slow link, and Control-C acts within about a second at 100 KB/s.

## Ending

A terminal ends when its shell exits, when its client sends `closeTerminal`, when its
client's connection closes (`HostEngine.clientGone`, and `canSend` sees a closed outbox), when its
session ends (`remove`), and when the host quits (`shutdownSessions`). This is CMD1's policy
for `!` commands. A reconnect is a new connection: the old connection's terminals end.

`PseudoTerminal.terminate` sends SIGHUP at once, from the caller's thread, so a host that quits
right after has still hung them up. Then, on the I/O thread (`finish`):

1. SIGHUP to every process of the shell's session (`proc_listallpids`, then `getsid` equal to the
   shell's pid) and to the shell's group.
2. Up to `TerminalLimits.killGraceMilliseconds` (2 s) for the shell to exit and the session to
   empty. What is waiting on the PTY is read meanwhile and goes to the client only while
   `TerminalSink.canSend` says yes; otherwise it is dropped, so an ending terminal never floods
   the connection.
3. SIGKILL to the same set, listed again. The master, the slave and the wake pipe close, and
   the shell is collected.

The shell's pid names its session, and it is not collected before step 3, so no other process
can have that pid while processes are signalled by it. A process that started a session of its
own (`setsid`, a daemon, a tmux server) is not in the set and keeps running.

At the quit, `shutdownSessions` ends every terminal and waits for their ends
(`awaitTerminalsEnded`, at most the grace plus 1 s) beside the agents' release.

The host then sends `terminalEnded(terminalId:end:)`: the end the host chose (`closed`,
`sessionEnded`, `hostStopping`), else `exited(status)` with the shell's status (128 + n for
signal n), else `failed` when the status could not be read. The terminal leaves
`TerminalState.open`.

## Ownership and isolation

- Only the connection that opened a terminal may type into it, resize it or close it
  (`OpenTerminal.clientId`). Input and resize from another connection are answered with
  "That terminal is not open."; a close of a terminal this connection does not have is quietly
  nothing.
- Output goes to that connection's outbox and nowhere else. Nothing a terminal prints or reads
  is stored, logged, put in a timeline, or given to an agent or the Supervisor. No agent,
  Supervisor tool, grant or proposal can open a terminal or type into one.
- The host log says that a terminal opened (its id and the kind of place) and how it ended.

## The client

`StudioTerminals` keeps each terminal's `Phase`: `locating` (waiting for the folder), `opening`
(Touch ID, then the host), `running`, `ended(text)`. A terminal is created by
`AppModel.openStudioTerminal(_:title:)`, from File › New Terminal, Session › Open Terminal in
Session Folder, or the palette rows "New terminal on the Studio" and "Terminal on the Studio"
(`terminalPaletteRows`, section "App", listed once you type). A session's terminal that is still
live is shown again instead of opening a second one. All of them need
`HostFeature.studioTerminals` and a connected link (`canOpenStudioTerminal`).

- `terminalOutput` goes straight to the view's feed (`StudioTerminals.attach`) and never through
  observed state. Output that arrives before the view is held, up to 256 KiB.
- Typing is sent in pieces of at most `TerminalLimits.maxInputBytes` (16 KiB), only while the
  terminal runs and the app is not locked (`StudioTerminals.isLocked`). A resize is sent once per
  change, also not while locked.
- A refusal of `openTerminal` or `readTerminalDirectory` ends the terminal with the host's words
  (`StudioTerminals.failed`); a refused resize leaves it as it is.
- Input never arrives with a hole. When the host refuses a piece (too long, not taken by the
  PTY, or its request lane full: `ControlServer` then calls `HostEngine.haltTerminalInput`), it
  marks the terminal's input halted (`OpenTerminal.inputHalted`) and refuses every later piece.
  The client shows "Part of what you typed or pasted was not sent, nor anything after it." over
  the terminal (`Terminal.notice`), and the first piece of its next input carries `resume: true`,
  which lifts the halt.
- When the link drops or a new snapshot arrives (`AppModel.linkReset`), every live terminal ends
  ("The connection to the Studio dropped, and the shell with it.").

`StudioTerminalWindows` gives each terminal an `NSWindow` titled "Studio Terminal — <name>",
with `StudioTerminalWindowContent` as its root. Closing the window (`windowWillClose`) closes the
terminal. While `terminalBusy` names a program, `windowShouldClose` asks first
("<program> is still running. Close the terminal and end it?", a sheet).

While the app lock is on (`StudioTerminalWindows.observeLock`):

- the window holds no terminal view at all, only the lock cover: the view is out of the window,
  so it has no keyboard focus and no selection, and Select All and Copy cannot reach it. The view
  waits in `RemoteTerminalCache`, still fed, and comes back with its screen and scrollback on
  unlock;
- the model sends no input and no size (`StudioTerminals.isLocked`);
- the window's title is "Studio Terminal", without the session's name. The shell keeps running.

`RemoteTerminalView` is SwiftTerm's `TerminalView` (not `LocalProcessTerminalView`: no process
runs on the client). It takes the keyboard when it appears and when clicked. Its delegate
(`RemoteTerminalBridge`) sends typing and size changes. A program on the Studio cannot write the
laptop's clipboard (OSC 52: `clipboardCopy` keeps its default, nothing) and opens nothing on the
laptop: link tracking is off (`linkReporting = .none`, so neither OSC 8 links nor detected URLs
or paths are links), and `requestOpenLink` does nothing. The font is Settings' terminal font; the colours are `TerminalTheme`'s.

## Tests

- `Tests/MCProtocolTests/StudioTerminalsProtocolTests.swift`: coding, limits, the statement.
- `Tests/MCHostTests/Terminal/PseudoTerminalTests.swift`: the real PTY on `/bin/sh` with a clean
  environment (`.realProcesses`): folder, size, input, resize, foreground program, backpressure,
  the end killing a job that ignores SIGHUP, refusals.
- `Tests/MCHostTests/Terminal/TerminalEngineTests.swift`: the engine with `FakeTerminalLauncher`:
  environment, refusals, limits, ownership, presence, and the end with the client, the session
  and the host.
- `Tests/MCUITests/StudioTerminalClientTests.swift`, `StudioTerminalWindowTests.swift`: the
  model, the menus and palette, the windows and the close question, and snapshots of the
  window's states (the terminal itself is drawn by Metal, so snapshots use `.preview`).
