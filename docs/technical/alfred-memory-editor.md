# Alfred memory editor

`Sources/MCProtocol/ManagerOffer.swift` recognizes explicit statements separately from validation. `isMemoryStatement` folds Unicode whitespace after `Alfred,` and between all words of a memory request. A prefix with no detail also counts as an attempted edit. A trailing question mark keeps ordinary questions out of the memory path. `ownerMemory` validates the original input, so folding cannot turn an invalid statement into a saved memory.

With Manager active, `Sources/MCUI/Model/Supervisor/AppModel+SupervisorPanel.swift` and `Sources/MCHost/Engine/HostEngine+Telegram.swift` reject malformed statements before any provider request. Explicit slash commands have a separate parser. `Tests/MCUITests/ManagerViewTests.swift` and `Tests/MCHostTests/Supervisor/AlfredTelegramOfferTests.swift` check local refusal and conversational questions on both surfaces.

`Sources/MCUI/Views/Supervisor/AlfredMemorySection.swift` keeps the draft, selected inventory UUID and original correction metadata in SwiftUI state. `ManagerView` supplies the latest `ManagerState` and sends changes through the [manager approval path](supervisor-manager.md).

The picker lists managed resources with provider access. A selected resource that drops out retains a disabled tag for its original UUID. The editor cannot build a save command until that selection is available again or the owner changes it. Corrections use the original memory’s scope. The editor resolves the index against the current list and checks the original source UUID before offering a correction.

When the learned list changes, the editor compares the current draft and scope with the submission. The saved text must be new to the list after the same whitespace folding as `Sources/MCHost/Supervisor/ManagerMemory.swift`. The `AlfredMemoryInfo` record must match the submitted project UUID or global scope. A correction must also supersede the original source UUID. A mismatch leaves the draft in place. These checks apply while the section is mounted. They do not persist drafts to disk.

`Tests/MCUITests/AlfredInteractionTests.swift` exercises the editor in an offscreen `TestWindow` with in-memory state. It also checks the project conversation picker, separate drafts, project and voice commands, and the offer review button.
