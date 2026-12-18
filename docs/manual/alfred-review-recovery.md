# Recover an assignment

Open [Manager](supervisor-manager.md) and check **Activity** before you restart work.

- **Pause** leaves running sessions alone. **Resume** checks the current assignment and permissions. If a Studio restart interrupted a turn, Manager blocks the assignment and keeps its worktree. Inspect the session before assigning the work again. A session that stayed connected through the restart can finish its turn.
- If you send a message to an assigned worker or reviewer, interrupt its turn or switch it to **Manual** or **Assisted**, Manager puts the assignment on hold. Ordinary sessions remain under the same supervision. **Return to Manager and approve review** hands back the worker. If all worker slots are occupied or another assignment is using that project, the assignment stays on hold. Try again when both the project and a slot are free. After handback, Manager starts a fresh review when the worker finishes. The previous reviewer’s answer no longer counts.
- If you switch **Review** to **Ask** during a review, Manager needs your permission for that commit before it can use a result that had no explicit approval. **Forbidden** stops review. You must allow delegation and review before returning the assignment.
- Keep the worker in Rules mode and the reviewer in Plan mode. Changing a session’s permissions, switching the worktree branch or editing the candidate during review can block the assignment. If the reviewer starts a new turn while Manager checks a correction, Manager blocks the assignment to avoid forwarding old feedback. Check the commit and the test results before starting again.
- Cancelling an assignment interrupts its managed turn. A late review result cannot complete a cancelled assignment.

Completion means the local commit passed review with recorded test evidence. After a restart, Manager waits for session recovery before deciding. A saved test result can still count without reopening the worker’s conversation. If recovery uncovers a later failed or unfinished test, the previous result stays invalid across restarts.

Codex can give every test in a correction the same timestamp. Manager checks the order of the runs. If the last test matches the saved pass, Manager can finish the review as soon as the worker’s history loads. An earlier failure leaves that pass valid. A later failure means the worker needs to test again.

Taking over the worker clears its previous test result, even if Manager needs to recover its state first. Have the worker run the tests again after handback. Taking over only the reviewer preserves the worker’s verified result. Publishing and deployment remain separate actions.
