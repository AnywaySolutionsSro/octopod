# When a Compose check stops

Open **Manager › Advanced › Services**. Use **Refresh** to check an existing entry. A refresh never repeats a start, stop or restart.

## The checkout or file changed

Alfred checks the checkout and Compose file again after Docker responds to **Enroll…**, **Start…**, **Stop…** or **Restart…**. Even replacing the file with an identical copy changes its identity. If the check fails, Alfred stops before approving the enrollment or sending the command.

Check the folder in **Studio inventory**. If the checkout disappeared or became a file, scan again after restoring it. Review access before admitting it. For a changed service with no pending operation, choose **Forget**, then **Inspect** and review the new preview before enrolling again.

## The result is unconfirmed

If the Studio host quits during inspection, Alfred stops before enrolling the service or sending the command. If Docker already received the command, it can still finish. After the host restarts, use **Refresh** to check the original receipt.

Check Docker Desktop on the Studio. To confirm a start or restart, Alfred needs a running container with a different UTC start time. Extra zeros on the same time do not prove a restart. If the time is missing or invalid after the request, Alfred keeps the receipt unconfirmed. **Forget** and further operations stay blocked. Check the original container and use **Refresh** when Docker can report its state again.

While a service action is unconfirmed, **Forget** cannot remove its project. **Exclude** still revokes access. A different checkout at the same path shows as unavailable. Restore the original checkout, review its access and choose **Refresh** to verify the action.

After an update, use **Refresh** before acting on older entries. An older unconfirmed start or restart needs a match for the original start time before Alfred can recognize a new one. If Docker can no longer show the original time, the receipt can stay unconfirmed. Check the outcome directly in Docker Desktop.

For setup and supported containers, see [Studio inventory](studio-inventory.md#local-compose-services).
