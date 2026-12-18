# Reviewing Manager actions

Open [Manager](supervisor-manager.md) and choose **Sessions → Edit exceptions** to change who supervises a session. The picker supports structured Claude and Codex sessions in every permission mode. A session with a folder restriction stays manual. The picker also stays disabled for an agent this version of Octopod does not recognize.

**Confirm** becomes unavailable if the Studio no longer supports the action being reviewed. Cancel the review and check the available actions again.

An action can also become outdated while you confirm it with Touch ID or your account password. If Manager changes during confirmation, review the latest state before trying again. **Pause** and **Emergency stop** still work when an unrelated change arrives during confirmation.

When you review updates, check the package names, versions and commands. If you cancel and reopen the same list, you must choose **Run on Studio** again. If one of the selected updates changes before confirmation finishes, Octopod drops that approval. Open **Review updates…** again to check the latest list. A package that appears outside your selection does not join it.

If Octopod cannot show a command exactly, it blocks the batch. Review the other packages individually. You can still copy a readable cask command to run yourself.
