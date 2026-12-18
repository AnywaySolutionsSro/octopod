# Installing and updating

## What you need

- macOS 26 on Apple silicon, on every Mac that runs Octopod.
- On the Studio:
  - [Claude Code](https://code.claude.com) (`claude`), Codex (`codex`), or both;
  - tmux (`brew install tmux`).
- On the laptop: only ssh access to the Studio with a key. The Studio user's login shell must be zsh or bash (not fish).

The [README](../../README.md#requirements) lists where Octopod looks for `claude` and `tmux`.

## Install

1. Download `Octopod-MAJOR.MINOR.PATCH.zip` from the latest release on GitHub.
2. Unzip it and move **Octopod** to `/Applications`. Do this on the Studio and on the laptop.
3. Optional: check the download against `SHA256SUMS` from the same release:

   ```sh
   cd ~/Downloads && shasum -a 256 -c SHA256SUMS --ignore-missing
   ```

4. Open the app. macOS asks once whether to open an app downloaded from the Internet.

The app is signed and notarised. If macOS says it cannot verify the app, don't bypass the warning: delete the copy and download it again.

Then continue with [First run and roles](first-run-and-roles.md).

### Installing a build from the Studio on the laptop

When you build Octopod yourself on the Studio with `scripts/install.sh --notarized`, it leaves a zip named `Octopod-<commit>-notarized.zip` on the Studio's Desktop. To put the same build on the laptop:

1. AirDrop the zip to the laptop. It lands in **Downloads**.
2. Quit Octopod on the laptop.
3. Double-click the zip, then move **Octopod** to `/Applications`, replacing the older copy.
4. Open it. The build is notarised, so macOS opens it after the usual confirmation.

A build like this never updates itself: Settings › Updates says "Updates are off in this build." Install the next one the same way. [RELEASING.md](../RELEASING.md#notarised-local-build) explains the one-time setup on the Studio.

### If you used AI Mission Control before

Octopod used to be called *AI Mission Control*. Nothing needs redoing: on its first start the app moves its data to the new name. Running sessions, the laptop's pairing, settings, keychain items, notifications and the login item keep working. A copy updated in place may still be called *AI Mission Control.app* in `/Applications`; you can rename it to *Octopod.app*.

## Updates

If you use the [Studio service](health-and-housekeeping.md#studio-service), stop it in **Settings › General**, then quit and reopen Octopod before checking for updates. Update checks pause while the service is registered or waiting for approval. Finish pending updates before enabling it again.

**Settings › Updates** explains the pause and disables **Check Now** while the service is registered. Stopping the service disconnects clients and Telegram. Finish terminal work and direct sessions first. After updating, enable the service again and reopen Octopod. On the laptop, check the [approval key setup](connecting-the-laptop.md) before leaving the Studio.

You install once. Later versions arrive through the built-in updater.

- Octopod checks once a day. Turn this off or on in **Settings › Updates › Check for updates automatically**.
- **Octopod › Check for Updates…** (or **Check Now** in Settings › Updates) checks straight away.
- You are always asked before anything installs. An update installs only if it carries a valid signature from the project's release key.

When an update is ready, Octopod asks **Install the update and restart?**

- **Install & Restart Now** installs and restarts the app.
- **Install on Quit** waits until you quit. Until then, **Octopod › Install Update & Restart Now** installs it whenever you are ready.

On the Studio the question also shows the number of pending decisions. Sessions running under a helper normally continue through an app restart. When Octopod reconnects, a pending approval returns on the same card. If the helper stops, you may need to resume the conversation and answer a new request.

Before restarting the Studio host, finish work in hosted terminals, shell commands and direct sessions. Those processes stop with the host. A laptop using **Connect to my Studio** can quit without stopping the Studio’s agents. Finish work in [Studio Terminals](studio-terminal.md#closing-and-when-it-ends) opened from that laptop first. They close when the laptop app quits. See [What happens after a restart](sessions.md#after-the-studio-restarts).

A development build (built from source) never updates itself. Settings › Updates then says "Updates are off in this build."

### Before updating a Studio with the background service

Finish interactive terminal work and direct sessions. Choose **Stop Studio service…** before replacing the app. After the update, [enable the service again](health-and-housekeeping.md#studio-service), reopen Octopod and use **Check Now** under **Remote access readiness**. Check **Away mode** again before leaving the Studio.

### After an update on the Studio

Running sessions keep the agent build they started with. To move a session to a newer Claude Code or Codex, see [Restarting a session to apply an update](sessions.md#restart-a-session-to-apply-an-update).

The laptop and the Studio should run the same Octopod version. If the Studio runs a newer version whose protocol the laptop doesn't speak, the laptop stops connecting and says **Update Octopod on this Mac**.
