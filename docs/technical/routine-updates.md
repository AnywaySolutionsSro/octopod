# Routine package updates

`Sources/MCProtocol/MaintenanceUpdate.swift` classifies each suggestion. `Suggestion.maintenanceRisk` reports `.major` for macOS, unsupported agent versions, Docker casks and package upgrades that increase the first numeric version component. It compares canonical decimal triples, ignoring the comma and build identifier on casks only. The [manual](../manual/routine-updates.md) lists the tools eligible for `.routine`. Their machine-wide suggestions need a matching ID, foreground command and exact target pin. They must advance a patch or minor version above major zero. Everything else stays `.review`. The classifier supplies no authority.

## Claim and execution

`Sources/MCHost/Engine/HostEngine+MaintenanceUpdates.swift` checks the single visible item and rebuilds the command with `UpdatePlan` and `ToolLocator`. `HostEngine.startRoutineUpdate` requires the caller’s current revision, active Manager, global Updates set to Notify or Autonomous, no existing batch or unresolved claim and no active session, background task, queued or active assignment, service action, deployment or housekeeping scan. It stores one `ManagerUpdateClaim` in `ManagerJournal` before starting an asynchronous task.

`Sources/MCHost/Engine/HostEngine+Updates.swift` shares `SupervisorService.runManagedUpdate` between foreground batches and the routine path. `Sources/MCHost/Initiative/UpdateRunner.swift` serializes updates. It reruns the package check, rebuilds the fixed command and compares the card byte for byte. Only the routine path adds restrictions before the pinned argument. It requests `--ignore-scripts` for [npm](https://docs.npmjs.com/cli/v11/commands/npm-install/) and [pnpm](https://pnpm.io/cli/install), or `--only-binary=:all:` for [pip](https://pip.pypa.io/en/stable/cli/pip_install/). There is no fallback to an unrestricted command. Dependency changes are possible.

After the version query, `HostEngine.stillAuthorized` checks the current monitor sample and the complete suggestions feed, rechecks managed projects and compares the feed again. Missing, stale or future readings, new host warnings, critical project issues, incomplete checks and a changed feed stop the installation. The last synchronous check verifies cancellation, the claim, its revision, authority and idleness. A refusal before launch releases the claim and records a skip. Revocation does not kill a running installer.

`Sources/MCUI/Views/Supervisor/ManagerView.swift` clears pending policy changes when the Manager revision or the host's `automaticUpdates` support changes. The signed request must match the revision shown during review.

The manual update sheet also rebuilds the digest for the displayed selection before enabling **Run on Studio**. `Sources/MCUI/Views/RootView.swift` binds other action sheets to a specific `ManagerRequest.id` and revision. A stale sheet cannot sign or dismiss a replacement request.

## Verification and recovery

The 15-minute installer deadline and 16 MiB output limit apply. Before releasing the gate or publishing success, the runner prepares its working folder again. A successful command must pass a read-only probe through the same executable with `CheckLimits` of 60 seconds, 1 MiB and 2,000 entries.

| Tool | Installed-version check |
| --- | --- |
| [npm](https://docs.npmjs.com/cli/v11/commands/npm-ls/) | `npm ls -g --depth=0 --json --no-package-lock-only` |
| [pnpm](https://pnpm.io/cli/list) | `pnpm list -g --depth 0 --json --no-lockfile-only` |
| [pip](https://pip.pypa.io/en/stable/cli/pip_list/) | `python3 -E -m pip list --user --format=json --disable-pip-version-check` |

Only the direct dependency or a single matching user package with the exact target version counts. A successful check removes the item from the feed. A failed install, failed verification or lost journal receipt leaves the claim for owner inspection. The host sends one urgent inspection notice. A restart cannot replay the claim. Acknowledgment clears the hold without running a command. Verified success sends a notice only for Notify. Normal foreground updates retain their original commands and exit-status semantics.

`Tests/MCHostTests/Initiative/MaintenanceUpdateTests.swift` uses scripted runners, memory stores and suspended checks to cover policy changes, result verification and durable holds.

`Sources/MCHost/Initiative/Checks/PipCheck.swift` filters every case-insensitive occurrence of a package reported with `editable_project_location`, including duplicates, before an installer can replace a local checkout. `ManagerCommand.automaticUpdates` carries a distinct signed opt-in. The manager's routine runner checks that opt-in on each authorization. The current feed must still contain the original item. An older client can revoke access with the legacy policy command.
