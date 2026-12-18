# Alfred’s health alerts

`Sources/MCUI/App/HostRuntime.swift` calls `HostEngine.setManagerTelegram` in `Sources/MCHost/Engine/HostEngine+Manager.swift`. The bridge exists before pairing. Health notices use a Boolean acknowledgement from `TelegramBridge.enqueueNotice` in `Sources/MCHost/Telegram/TelegramBridge.swift`. The public notification callbacks still return `Void`.

The bridge checks the current pairing and atomically saves the existing [Telegram outbox](telegram.md). A missing bridge, missing pairing or failed write returns no acknowledgement. A successful write confirms local persistence only. Critical incidents and interrupted updates use the urgent route with a 900-second expiry. Major updates keep the routine route, quiet hours and 24-hour expiry.

`Sources/MCHost/Engine/HostEngine+AlfredHealth.swift` checks the current findings against `manager_receipts` without reserving them. It groups identical rows within one check. After a successful enqueue, it records the SHA-256 digests and timestamp for seven days. An update hold uses its claim ID. The next eligible check evaluates unresolved findings again. There is no separate retry queue. A cancelled check or changed Manager revision stops subsequent alerts after an urgent handoff.

The outbox and SQLite writes are separate. A crash or receipt failure between them can cause a repeat. A later delivery failure or expiry leaves the receipt in place. [Routine installers](routine-updates.md) still reserve a version pair before attempting work.

`Tests/MCHostTests/Supervisor/AlfredAlertTests.swift` exercises pairing recovery, a failed outbox write, the seven-day boundary, cancellation and incomplete checks using temporary files, in-memory stores and a controlled clock.

## Scheduled notices

`Sources/MCHost/Engine/HostEngine+Briefings.swift` uses independent keys in `manager_notices`. The `feed-` key records the local Suggestions card. A second key records handoff of the morning or evening briefing. Budget notices use a key for the threshold and billing period. The service serializes these operations while waiting for the host. The host checks cancellation and active mode before each handoff.

With a Telegram bridge, an unpaired or unwritable queue leaves the notice eligible. The next check rebuilds the current facts. A missed briefing stops being eligible after its two-hour window. A budget warning can give way to a hard stop. Local-only hosts need no remote acknowledgement. The same gap between the outbox and SQLite applies here. `Tests/MCHostTests/Supervisor/AlfredDayTests.swift` covers late pairing and the separate local card.

Before handing off a briefing, `briefingStillDue` rechecks the active schedule and the daily and weekly Suggestions preferences. It uses `ManagerBriefingSlot.key` for the dismissed facts on the local card. The existing `briefingPutAway` check still covers older day-based cards. This second check catches a dismissal, snooze or mute while a budget warning awaits acknowledgement. A dismissed slot does not consume any budget warning or later briefing.

## Shutdown

The minute tick starts a health check in its own task. `HostEngine.maintenanceAllowed` checks both task cancellation and the shutdown flag set by `shutdownSessions`. The host checks these before publishing a reading or sending further notices. `Sources/MCHost/Engine/HostEngine+MaintenanceUpdates.swift` checks again before reserving a package and during the final authorization after the version query. A refusal at that stage records a skip.

An installer past its final authorization can finish. The runner still records the result and retains any unresolved claim. Shutdown suppresses the follow-up notice. An unresolved hold remains eligible for a later health check. `Tests/MCHostTests/Initiative/MaintenanceUpdateTests.swift` suspends the sample, version check or installer to exercise these boundaries.
