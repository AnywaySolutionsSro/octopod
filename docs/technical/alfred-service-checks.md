# Compose enrollment and receipt checks

[Studio inventory](studio-inventory.md#compose-adapter) describes the adapter and the service journal.

`Sources/MCHost/Engine/HostEngine+DevelopmentServices.swift` rechecks the checkout and Compose fingerprint after the asynchronous Docker observation. Both enrollment and dispatch require the current fingerprint and revision. A replacement during inspection raises `ManagerIssue.stale` before the journal records the enrollment or claims the operation. These checks cover the observation window. They cannot prevent later filesystem changes.

`Sources/MCHost/Engine/HostEngine+Inventory.swift` preserves project IDs used by unverified receipts. It refuses to forget the project. If a scan sees a replacement at the same path it keeps the original ID as unavailable, without provider access. Exclusion still applies.

`maintenanceAllowed` checks both task cancellation and host shutdown. The host checks it before starting a service request and again after inspection before enrollment or dispatch. If shutdown starts while Docker executes the command, the saved receipt stays unconfirmed. The host skips the follow-up inspection. Refresh on a new host can verify the same receipt without executing the command again.

`Sources/MCHost/Supervisor/InventoryScanner.swift` returns the checked directory descriptor and its metadata together. The caller closes the descriptor or transfers it to the directory stream. A Compose check opens a fresh directory, matches the checkout and Git identities, and verifies the open file before a bounded read. The fingerprint includes the file identity and contents.

`Sources/MCHost/Supervisor/ComposeAdapter.swift` accepts UTC timestamps ending in `Z` with up to nine fractional digits. Running containers require a start time after the Unix epoch. The adapter removes trailing fractional zeros before hashing. It keeps all significant digits, including nanoseconds. A start or restart needs a changed start fingerprint to verify its receipt. A failed post-dispatch check leaves the operation uncertain. Only a later observation can reconcile it.

The wire fields remain strings. New fingerprints have a `utc:` prefix. A pending start or restart with an older raw SHA-256 digest can migrate only when the observed time reproduces that digest with one of its possible UTC spellings. This compares at most ten digests. The matching observation updates the baseline and leaves the same receipt unconfirmed. A later change can verify it. If Docker no longer reports the original time or the old digest used an offset, the host cannot establish the baseline. The receipt stays unconfirmed. Stop receipts still use the exited state.

`Tests/MCHostTests/StudioInventoryTests.swift` and `Tests/MCHostTests/DevelopmentServiceTests.swift` use temporary checkouts, an in-memory journal and scripted process replies. They exercise replacement during inspection, lost directory access, local mount checks, short reads, unsupported container metadata, missing journal entries and refusal to repeat an unconfirmed action.
