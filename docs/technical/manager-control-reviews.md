# Manager action reviews

The [development manager](supervisor-manager.md) receives owner commands through `Sources/MCUI/Model/Supervisor/AppModel+Manager.swift`. `managerChange` checks the current revision and connection before asking the local or laptop signer. Both paths call `sendManagerChange` after authentication. It checks the revision again. The only exceptions are pause and stop, matching the Studio’s emergency actions in `Sources/MCHost/Engine/HostEngine+Manager.swift`. The usual connection and feature checks still apply to the send.

`AppModel.managerLink` changes on a connection loss, so a reconnect with the same revision cannot reuse a proof. Work passes a `stillCurrent` check to `managerChange`. `ManagerWorkDraft` gives each access review a fresh ID and invalidates the selection generation on navigation, project changes and Manager revisions. `ManagerWork` checks the selection, resource identity, link and revision before starting an action and after authentication. Cancelling and reopening a review leaves old buttons inert.

`Sources/MCUI/Views/RootView.swift` checks the same revision and required host feature as `managerChange` before enabling **Confirm**. Every `ManagerRequest` gets its own ID, even when the owner opens the same proposal again. A queued click cannot confirm or cancel its replacement.

For updates, `prepareUpdates` requires each selected command to pass the same display checks as `SuggestionRowModel`. Each `ManagerPreview` has a fresh `reviewID` independent of the package digest. **Run on Studio** and **Cancel** clear only that review. The client clears the review before requesting authentication, so another click cannot start a second request.

After authentication the client recomputes `ManagerUpdates` from the current suggestions with the original selection and optional item ID. A changed digest or missing batch discards the proof. The Studio performs its own checks in `Sources/MCHost/Engine/HostEngine+Updates.swift`.

The session picker in `Sources/MCUI/Views/Supervisor/ManagerView.swift` excludes unknown agents along with unsupported drives, modes and restricted sessions. These checks follow `ManagerState.control(of:)` in `Sources/MCProtocol/DevelopmentManager.swift`.

`Tests/MCUITests/AlfredControlTests.swift` exercises the controls offscreen with synthetic sessions and records outgoing messages. A held signer lets tests change the revision or package facts before the proof returns.
