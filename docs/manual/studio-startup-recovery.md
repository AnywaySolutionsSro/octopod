# When the Studio service reconnects

If the service has just started, leave Octopod open. The window reconnects automatically. Open **Settings › General** and use **Check Now** or **Check Again** under **Remote access readiness** to confirm the connection and check **Away mode**.

While the Studio reconnects to running sessions, Alfred holds automatic test approvals until the host has checked for saved Telegram emergency commands. If a stop was waiting, management stays stopped.

If settings could not load, reopen Settings after the connection returns. **Save** is disabled while Octopod waits for a reply. You can keep editing. Choose **Save** again when the button becomes available to apply those later edits.

If Octopod cannot confirm a save, the warning appears beside **Save** and your draft stays open. Check the connection, review your edits and choose **Save** to retry. A delayed reply from an earlier check cannot replace a newer save.

If macOS asked you to approve the service while switching hosts, both the app and service may still open at login. Octopod shows a reminder when both are enabled. Leave both on if you also want the window to open. To start only the service, review the app login item in **System Settings › General › Login Items**.

If the host fails to record that it started, Octopod closes the connection and releases the host folder. Check that the folder is writable and has free space, then reopen Octopod. See [Studio service](health-and-housekeeping.md#studio-service) for the full setup and shutdown steps.
