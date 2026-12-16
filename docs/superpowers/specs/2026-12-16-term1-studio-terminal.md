# TERM1: an interactive terminal on the Studio

Two owner cards: "Run remotely terminal commands interactively on the Mac Studio" and "Easy
access to Mac Studio clean terminal window". The owner chose a real interactive terminal on
the Studio, inside Octopod, that works the same from the Studio's own window and from the
laptop.

## What the user gets

- **Terminal in a session's folder.** From a session: Session › Open Terminal in Session
  Folder (⌥⌘T), or the command palette row "Terminal on the Studio". A login shell starts on the
  Studio in the session's folder (its worktree, else its project: the folder CMD1's `!`
  commands use).
- **New Terminal.** File › New Terminal (⇧⌘T), or the palette row "New terminal on the
  Studio": a login shell in the Studio user's home folder.
- Each terminal is a window of its own ("Studio Terminal" windows). A window keeps the
  session view's focus rules untouched, sizes freely, and works beside any page. One window
  per session folder: asking again brings the open one to the front.
- From the laptop, every terminal is confirmed with Touch ID first, for exactly that folder.
- Closing the window ends the shell and everything it started. If a program other than the
  shell runs in the foreground, the window asks first ("sleep is still running").

## Wire

Negotiated: `HostFeature.studioTerminals` (the host serves the messages below) and
`ClientFeature.studioTerminals` (the client reads them). A client offers no terminal to a host
without the feature; a host opens none for a client without it.

Client → host (`ClientMessage`):

| Case | Meaning |
|---|---|
| `readTerminalDirectory(place:)` | The folder a terminal of `place` would start in. Answered with `terminalDirectory`. |
| `openTerminal(terminalId:place:directory:size:proof:)` | Start a shell. `directory` is the folder the host named; a laptop's proof binds terminal id, place and folder. |
| `terminalInput(terminalId:data:)` | Bytes typed or pasted, at most `TerminalLimits.maxInputBytes` (16 KiB) per message. |
| `resizeTerminal(terminalId:size:)` | The view's new columns and rows. |
| `closeTerminal(terminalId:)` | End the shell and its processes. |

Host → client (`ServerMessage`), all through the client's outbox in order:

| Case | Meaning |
|---|---|
| `terminalDirectory(place:directory:)` | Answer to `readTerminalDirectory`. |
| `terminalOpened(terminalId:directory:)` | The shell runs. |
| `terminalOutput(terminalId:data:)` | Bytes from the PTY, at most 8 KiB each. |
| `terminalBusy(terminalId:program:)` | The foreground program changed: its name, or nil when only the shell runs. |
| `terminalEnded(terminalId:end:)` | `exited(status)`, `closed`, `sessionEnded`, `hostStopping`, `failed(message)`. |

`TerminalPlace` is `.session(id)` or `.home`. `TerminalSize` is columns 2…1000, rows 1…500.
`Data` travels as base64 (JSON's `Data` coding). Refusals are ordinary `error`/`failure`
replies whose subject carries the terminal id.

All terminal requests share a new request lane, `terminals`: typing never waits behind a send
that starts a cold agent, and open, input and close keep their order.

## Presence

`PresenceStatement.studioTerminal(terminalId:place:directory:)`, signed as
`studio-terminal|<id>|<place kind>|hash(session id)|hash(directory)`. The host checks it in
`presenceStatement(for:)` against the folder it resolves itself, as for CMD1: a proof for one
terminal, place or folder never opens another. The Touch ID prompt reads "open a terminal on
the Studio in <folder>".

## Host

- `PseudoTerminal` (`Sources/MCHost/Terminal/`): `posix_openpt`, the slave opened in the host
  (so the window size sticks) and again by the child through `posix_spawn` with
  `POSIX_SPAWN_SETSID` and `POSIX_SPAWN_CLOEXEC_DEFAULT`, which makes it the child's
  controlling terminal. No fork. One I/O thread per terminal polls the master (non-blocking),
  a wake pipe and a deadline; a second thread waits for the shell's exit without reaping it.
- Backpressure: output is read only while the client's push lane holds fewer than
  `TerminalLimits.outputBacklog` lines; otherwise the thread stops reading, the PTY fills and
  the program blocks. Input waits in a buffer of at most `maxPendingInput` (256 KiB); more is
  refused with an error.
- Busy: on each wake, `tcgetpgrp(master)` against the shell's pid; a change is sent with the
  program's name (`proc_name`).
- Ending (close, client gone, session retired, host stopping, shell exit): SIGHUP to every
  process whose controlling terminal is this PTY (`proc_listpids(PROC_TTY_ONLY)`) and to the
  shell's group, up to 2 s for them to go, then SIGKILL to the same set listed again, then the
  master closes and the shell is reaped. The master stays open until then, so the PTY's device
  number cannot pass to another terminal while processes are signalled by it. Processes that
  left the terminal's session on purpose (`setsid`, a daemon, a tmux server) keep running.
- `TerminalService` holds the open terminals by id with their client and place. At most
  `maxPerClient` (8) per connection and `maxOnHost` (16) in all. Only the client that opened a
  terminal may type into, resize or close it.
- Environment: the agents' environment as CMD1 builds it (`AgentEnvironment.scrubbed`: no API
  keys, the login shell's `PATH`), with Octopod's opener as `BROWSER` for a session's terminal,
  plus `TERM=xterm-256color`, `COLORTERM=truecolor`, and `LANG` when unset. The program is the
  user's login shell with `-l` (tests inject `/bin/sh`).
- Nothing a terminal prints or reads is stored, logged, or given to an agent or the
  Supervisor. The log says a terminal opened (id, place kind) and how it ended.

## Client

- `StudioTerminals` (model): the open terminals by id, their state (confirming, opening,
  running, ended), the busy program; routes `terminalOutput` straight to the view's feed
  without touching observed state.
- `StudioTerminalWindows` (AppKit): one `NSWindow` per terminal with a SwiftUI root holding
  SwiftTerm's `TerminalView` (not `LocalProcessTerminalView`). The view's delegate sends input
  in 16 KiB pieces and resizes; the window's close asks when busy.
- The terminal takes the keyboard when the window opens and on click; ⌘C/⌘V copy and paste,
  the font is Settings' terminal font, colours are `TerminalTheme`.
- While the app is locked, each window shows the lock cover instead of the terminal.
- A new snapshot (reconnect) ends every open terminal: the host ended them with the old
  connection.

## Tests

- Protocol: coding of every new case, limits, statement bytes.
- Host `PseudoTerminal`: real `/bin/sh` with a clean environment (`.realProcesses`): output,
  input, size, busy detection, ending kills a background job, exit status.
- Host `TerminalService` and engine: fake launcher; refusals (old client, unknown session,
  folder changed, limits, wrong client, input too big), presence for laptops, lifecycle
  (client gone, session retired, host stops), backpressure, nothing logged of the content.
- Client: model flows (local, laptop with proof and declined), window controller with an
  injected window factory, snapshots of the window's states.

## Live checks

Opening from the laptop with Touch ID, typing, `vim` and resize, closing with a running
program, ending on disconnect: `docs/notes/live-checks.md`.
