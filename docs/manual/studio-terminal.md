# Terminals on the Studio

Octopod can open a real terminal on the Studio: a shell you type into, with programs such as
`vim`, `top` or `ssh` working as they do in Terminal. It works the same from the Studio's own
window and from a laptop. On the laptop nothing runs locally: what you type goes to the Studio,
and what the Studio prints comes back.

Use it for anything an agent can't do for you, or anything that needs a real terminal, such as a
command that asks for a password or a code. For a single quick command in a session's folder,
`!` in the composer is shorter ([Running a command on the Studio](conversation-and-composer.md#running-a-command-on-the-studio-)).

## Opening one

| To open | Do |
|---|---|
| A terminal in your home folder on the Studio | **File › New Terminal** (⇧⌘T), or type "terminal" in the command palette (⌘K) and choose **New terminal on the Studio** |
| A terminal in the shown session's folder | **Session › Open Terminal in Session Folder** (⌥⌘T), or **Terminal on the Studio** in the command palette |

- Each terminal opens in a window of its own, titled **Studio Terminal —** and the session's name
  (or **Home**). You can move it, resize it and keep it beside the main window.
- The shell is your login shell, started as a login shell, so your profile runs as it does in
  Terminal. A session's terminal starts in the session's folder: its worktree, if it has one,
  else its project.
- Asking again for the same session's terminal brings its window to the front. New Terminal
  always opens another one.
- Up to 8 terminals can be open from one Mac.
- The commands are greyed out while Octopod isn't connected to the Studio, while it is locked,
  and when the Studio's Octopod is too old to open terminals.

While it opens, a line at the bottom of the window says **Finding the folder on the Studio…**,
then **Starting the shell on the Studio…**.

## On the laptop: Touch ID

Every terminal you open from a laptop asks for Touch ID first. The prompt says "open a terminal on
the Studio in" and the folder. If you cancel, the window says **Not opened: Touch ID was not
given.** Once it is open, typing into it asks nothing more. On the Studio's own window nothing
asks.

## Working in it

- Type as in any terminal. The terminal has the keyboard when its window opens and whenever you
  click it.
- ⌘C copies the selection and ⌘V pastes. A long paste is sent in pieces. If the Studio can't take
  part of it (the program isn't reading its input), the rest isn't sent either, so nothing runs
  with a gap in it, and the window says **Part of what you typed or pasted was not sent, nor
  anything after it.** Type or paste it again.
- The font is the one in **Settings › Terminal**. The colours follow the app's light or dark look.
- Resizing the window resizes the terminal; full-screen programs redraw to fit.
- Programs on the Studio can't put anything on your Mac's clipboard, and can't open anything on
  your Mac: links and paths in a terminal aren't clickable. Copy an address and open it yourself.
- What you type and what the terminal prints stays between you and the Studio: Octopod doesn't
  keep it, and no agent or the Supervisor sees it.

## Closing and when it ends

- Close the window (⌘W or its close button) to end the terminal: the shell and the programs it
  started end on the Studio, except the ones that detach themselves (below). If a program other than the shell is running, for example `sleep` or
  `vim`, Octopod asks first: "sleep is still running. Close the terminal and end it?" Choose
  **Close** or **Cancel**.
- When the shell exits (`exit`, or Control-D), the window stays and says **The shell exited.**
  (or the exit status). Close it when you're done.
- A terminal also ends, and its window says why, when:
  - the connection to the Studio drops, also for a moment: **The connection to the Studio
    dropped, and the shell with it.** Open a new one once Octopod is connected again;
  - its session ends: **The session ended, and its terminal with it.**
  - the client that opened it quits or the Studio host stops. With the [Studio service](health-and-housekeeping.md#studio-service) running, quitting the Studio window app leaves laptop terminals open.
- Programs that detach themselves on purpose, such as a `tmux` server, `nohup` with `setsid`, or a
  daemon, keep running after the terminal ends, as they would after you close a Terminal window.
  The other programs the terminal started are ended: first asked to quit, and after 2 seconds
  stopped.

## While Octopod is locked

When the app lock is on, every terminal window shows **Octopod is locked** instead of the
terminal, and its title is just **Studio Terminal**. Nothing can be typed into the terminal,
selected or copied while it is locked. The shell keeps running, and what it prints meanwhile is
there when you unlock Octopod in its main window.
