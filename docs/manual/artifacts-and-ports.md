# Artifacts and ports

## Artifacts

**Artifacts** are files a session made or changed, its build outputs, and files you pinned. Open the panel from the session's **…** menu (**Artifacts**), with ⌥⌘A in the session (or **Session › Artifacts…**), or with the box button on a session's row on the project page. ⌥⌘A again closes it.

To see the artifacts of every session in a project at once, use the project page's **Artifacts** tab (⌘7): see [All of a project's artifacts](#all-of-a-projects-artifacts).

![The artifacts panel](../../Tests/MCUITests/__Snapshots__/ArtifactsUITests/panelSnapshots.artifacts-panel-light.png)

The panel groups them:

- **Pinned**: files you pinned;
- **Changed in this project**: files Git sees as new or modified;
- **Recently modified**: in a folder that isn't a Git repository, files changed in the last 7 days (at most 200; hidden folders and folders such as `node_modules` are skipped);
- **Build outputs**: files in `build`, `dist`, `out`, `release`, `artifacts` or `Products` folders, and apps, disk images, installers and archives at the top of the project;
- **Mentioned in the conversation**.

Each row shows the name, folder, size and age. Its buttons:

- **Preview**: images, PDFs, HTML, Markdown and text. Files over 50 MB can only be downloaded.
- **Open**: the same kinds of file, in this Mac's own app for them. An HTML page opens in your default browser. See [Opening a file](#opening-a-file).
- **Download to this Mac** (on the laptop) or **Show in Finder** (on the Studio).
- **Pin** or **Unpin**.

Click a row to select it (it is outlined). **Open** (⌘O) at the top opens the selected row, or the first row when you haven't selected one.

To pin a file that isn't listed, type its path relative to the project in **Pin a file in the project (relative path)** and press **Pin**.

**Refresh** reloads the panel; **Done** closes it.

The same files also appear as chips in the conversation, with **Preview**, **Open**, **Download** or **Show in Finder**. Claude and Codex sessions both get chips, whether the agent writes a path, a file name in code (`index.html`), or a link to the file, with or without a line number.

Long replies can appear before the file list arrives. When a reply mentions an unlisted file, Octopod requests a fresh list at most once every ten seconds per session. A chip can appear as soon as the Studio lists the file.

Files a Codex session writes outside its project (for example in `/tmp`) are not listed. Ask Codex to save what you want to keep inside the project folder. A Claude session's own scratchpad folder is the one exception.

### Downloads

On the laptop, downloads go to `~/Downloads/Octopod/PROJECT/`, in the same folders as in the project. An existing file is never overwritten: the new one gets " 2", " 3" and so on. While a download runs, the row shows its progress and **Cancel the download**; afterwards **Show the download in Finder**.

An app bundle is packed on the Studio, checked on arrival and unpacked. If the check fails: "Checksum mismatch, download again".

Octopod never serves secret-looking files or files outside the project. Downloads are limited to 2 GB.

### Opening a file

**Open** opens the file only when you click it (or press ⌘O). It is offered for images, PDFs, HTML, Markdown and text files. Apps, installers, disk images, archives and files of unknown kind have no **Open**: use **Download** or **Show in Finder** for those.

- On the Studio the file opens where it is.
- On the laptop Octopod first fetches a copy, with the same checks as **Download**, into `~/Library/Caches/Octopod/Opened Artifacts/SESSION/PROJECT/`, then opens the copy. While it fetches, the row shows a spinner. Opening the same file again replaces the copy. macOS may clear the folder at any time.
- An HTML page opens in your default browser, which runs it as it runs any page, scripts included. **Preview** stays script-free. On the laptop only the page itself is fetched, so images or styles it loads from next to it may be missing; on the Studio they load.

If no app opens the file: "No app on this Mac opens this file". If the fetch fails, the row shows why, for example "The host stopped answering".

### Previews

On the laptop a preview downloads a temporary copy, which is deleted when the preview closes. On the Studio the file is shown in place. HTML is shown without scripts, network access, popups or forms, so a page can look different from the browser.

### All of a project's artifacts

The project page's **Artifacts** tab (⌘7) lists the newest artifacts across the project's sessions, newest first: live sessions and ended ones the Studio still lists. It lists the 20 most recently active sessions and shows up to 200 files. A file that several sessions list (sessions in the same checkout) shows once.

Each row shows the file name, then the session, folder, size and age. Its buttons are **Preview**, **Open** and **Download to this Mac** (or **Show in Finder** on the Studio). Rows have no **Pin**: pin from the session's own panel. A preview opens in its own sheet; **Close** closes it.

Click a row to select it; **Open** (⌘O) opens the selected row, or the newest. **Refresh** lists the sessions again. The tab's count is the number of rows.

![The Artifacts tab](../../Tests/MCUITests/__Snapshots__/ProjectArtifactsTabTests/theTab.project-artifacts-light.png)

## Ports

When a session runs a dev server, Octopod notices which ports it listens on. The **Ports** chip (with a count, for example **Ports · 2**) sits on session rows on Home and the project page, and in the session's **…** menu.

The Ports list shows each port and its process, for example ":4321 node".

- **Open** opens it in the browser.
- **Stop** stops forwarding it (laptop only).

![Ports](../../Tests/MCUITests/__Snapshots__/PortsSnapshotTests/forwardedPorts.ports-forwarded-light.png)

### On the Studio

**Open** opens `http://localhost:PORT` directly.

### On the laptop

**Open** first forwards the port over ssh, to this Mac only (127.0.0.1), then opens it. The laptop tries the same port number first, then the next free one; the row shows where it went, for example "→ localhost:4322".

- With the app's own key (see [Connecting the laptop](connecting-the-laptop.md)), the forward goes through Octopod on the Studio, which allows only ports that a live session listens on right now. Without it, Octopod uses your own ssh setup.
- At most 8 ports can be forwarded at once from one laptop.
- A forward ends when you press **Stop**, when the port or session goes away, or when you quit. A connection with no traffic for 15 minutes is closed.

Messages you may see: "Port N can’t be forwarded.", "At most 8 ports can be forwarded at once — stop one first.", "No free port on this Mac to forward to.", "The forward didn’t start in time.", "The app’s SSH key isn’t set up — finish Settings › Security first."

If the Studio runs an older Octopod: "Update Octopod on the Studio to see its ports."
