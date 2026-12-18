# Studio startup and reconnect recovery

`Sources/MCUI/App/AppCoordinator.swift` shares one host startup between the connection and an early settings save. A coordinator stopped before launch leaves the host folder and login item alone. An asynchronous stop waits for a pending startup before stopping its host. The coordinator checks for a stop again after the host starts or the offline cache loads.

In `Sources/MCUI/App/HostRuntime.swift`, the host holds `HostLock` through startup. If engine startup, emergency recovery, control socket setup or the running marker fails, it closes any control listener, stops initiative checks and phone replies, and waits for session shutdown while retaining the lock. After the failure a fresh start can acquire the folder. `Sources/MCUI/App/StudioLink.swift` accepts settings requests only once the engine and power policy are available.

Before reattaching the first broker, `Sources/MCHost/Engine/HostEngine.swift` sets `awaitingEmergencyRecovery` when started by the runtime. `HostEngine+Dispatch.swift` blocks dispatch and automatic test decisions during recovery. The runtime calls `completeEmergencyRecovery()` only after `TelegramBridge.recoverEmergencies` returns. The next management tick rechecks pending tests against current policy. A failed recovery keeps the block through shutdown.

An enabled service owns hosting even if its socket is temporarily unavailable. `Sources/MCUI/App/StudioService.swift` tracks the latest health probe. A successful stop invalidates an outstanding probe. A later check supersedes an earlier one and reads the registration status again when the reply arrives. If both login items are enabled at launch, the app shows a reminder and preserves the owner's choices.

`Sources/MCUI/App/HostSettings.swift` discards a late service read after a new read, an edit or a save. Its main-actor save guard blocks concurrent saves and refreshes until the host answers or the local reload completes. The saved configuration becomes the new baseline. Edits made while waiting stay in the draft for the next explicit save. A failed save leaves the draft intact and enables retry. `HostSaveBar` in `Sources/MCUI/Views/SettingsHostPages.swift` shows validation errors first, then any save failure, then the ordinary unsaved changes notice.

`Sources/MCUI/App/StudioResilience.swift` clears the connection warning for Away mode when the service confirms its state again. Other settings errors survive this read.

See [Resilience, relaunch and logging](resilience.md) for start order and the full service lifecycle.
