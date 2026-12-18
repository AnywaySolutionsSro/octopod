# Project health

`Sources/MCHost/Engine/HostEngine+Briefings.swift` appends `AlfredHealth.overview` only to a scheduled morning or evening notification with a reading aged 0 to 1,800 seconds. Budget alerts stay separate. Inventory changes clear the cache. `Tests/MCHostTests/Supervisor/AlfredDayTests.swift` exercises the shared host and service store with simulated days, restarts and an unavailable notice table.

`HostEngine.projectHealth(_:suggestions:)` in `Sources/MCHost/Engine/HostEngine+ProjectHealth.swift` takes one local sample. It requires an active [Manager](supervisor-manager.md) and a current journal revision. It uses the journal's [inventory](studio-inventory.md) of up to 96 resources. Only managed entries outside excluded trees qualify. Provider access is unnecessary. Cancellation or a revision change during the filesystem pass discards the batch.

`Sources/MCHost/Health/ProjectHealthCheckout.swift` runs the filesystem pass off the host actor. For each eligible checkout, `InventoryScanner.allows` rechecks local admission. The marker reader opens the checkout with `O_NOFOLLOW_ANY` and its Git directory with descriptor-relative `O_NOFOLLOW`. It matches device, inode and birth time for both open directories to the admitted identity. It checks seven names with `fstatat` and `AT_SYMLINK_NOFOLLOW`.

- Files are `MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD` and `REBASE_HEAD`.
- Directories are `rebase-merge`, `rebase-apply` and `sequencer`.

Missing markers are ordinary. Other lookup errors, unexpected entry types, unsafe metadata or a failed identity check produce an unchecked report. The pass neither reads file contents nor launches a process. It cannot detect conflicts recorded only in the index or inspect linked worktrees.

One parameterized SQLite query across the batch counts current `errored` and `interrupted` sessions per project path with activity in the preceding 24 hours. A query failure leaves the reports unchecked. Only verified checkouts get these counts. The host also counts blocked and owner-held jobs, project-specific environment suggestions above Info and problems in the last stored observations of enrolled Compose services. The `clients` warning alone is normal. No service refresh occurs.

`Sources/MCHost/Engine/HostEngine+AlfredHealth.swift` supplies the visible suggestions feed, capped at 50 items, and schedules the check about every 15 minutes. Muted, dismissed or hidden suggestions do not contribute. The check never runs an environment probe.

`ProjectHealthReport` holds the resource UUID, fixed issue labels with optional counts, `checked` and `critical`. A failed checkout check, blocked assignment, urgent environment issue, unhealthy service or uncertain service operation flags operator attention. The sample contains no paths, session text, error details or model output. `Sources/MCHost/Engine/HostEngine+TestEvidence.swift` clears failed test runs. A missing receipt cannot establish a failure, so this check makes no claim about tests.

`Tests/MCHostTests/ProjectHealthTests.swift` uses temporary directories and an in-memory store. It covers local-only admission, revocation, cancellation, swapped directories, marker links, incomplete checks, time and project boundaries, service status and the exact issue text.
