# Studio inventory

To assign work to a project in Octopod, [start in Work](supervisor-manager.md#assign-work). For local checks, access changes or other folders, open **Manager › Advanced › Studio** and expand **Studio inventory**. **Scan Studio** checks configured project sources and common development folders under the Studio account (`code`, `Developer`, `Projects`, `src`, `workspace` and `repos`). **Scan folder** takes an absolute path on the Studio. Choose a specific development folder. Both scans also revisit earlier entries.

The scan looks for repository metadata and names such as `Package.swift`, `package.json`, `pyproject.toml` and Docker Compose files. It does not open manifests, run builds or send project contents to an AI provider. It skips linked folders, hidden paths, common personal folders and network locations. It looks up to three levels below each starting folder and stops at a development folder. A limit warning means the list may be incomplete.

| Status | Meaning |
| --- | --- |
| Observed | A repository was found. Choose **Access › Manage access…** to review it. |
| Needs setup | There is development evidence, but no eligible checkout. Check the folder and Git metadata. |
| Managed | You admitted this checkout. **Provider access** shows whether manager assignments can share project context. |
| Excluded | Future scans skip this location. **Include for observation** brings it back without restoring permission. |
| Unavailable | The last scan could no longer verify the folder. Check access and scan again. |

**Local management only** allows local metadata checks. **Allow Anthropic and enrolled agents** also permits project context for manager assignments. Only grant it to repositories you trust. Existing approvals still apply. The inventory does not add entries to Projects.

Use **Exclude** to prevent future manager assignments here. **Forget** removes the entry and its exclusion. A later scan can find it again. A changed checkout needs fresh admission. Review active sessions separately if work is already running.

If a managed checkout disappears, changes identity or loses admission, Alfred resets its project-specific **Notify** and **Autonomous** permissions to **Ask**. Changing to local management only keeps the existing local Services setting. Restrictions and global settings stay in place. If Delegate is forbidden for the project, review **Advanced › Authority** before asking for access in Work. Changing Delegate to Ask does not share the project.

A sidebar entry alone cannot authorize automatic actions. Admit the checkout before granting it a specific automatic permission. A removed scope stays visible as **Unavailable** with its controls disabled until you choose another scope.

For a project with provider access, setting **Delegate** to **Forbidden** blocks new assignments. The project keeps its other controls under **Advanced › Authority**.

On paired Telegram, use `/scan` to preview a standard scan and `/inventory` to list up to 32 entries with short IDs. Use `/admit`, `/exclude`, `/include` or `/forgetproject` followed by the entry ID. Review the path before confirming. **/admit grants provider access**. Choose local-only access in the app.

## Local Compose services

An unverified service operation keeps its receipt. Check the real container and use **Refresh** before forgetting the service. Losing access to the project can prevent reconciliation. Restore the original checkout and admission first.

Use **Manager › Advanced › Services** for a Docker Desktop container you already created with Compose on the Studio. Only enroll development services you trust. Starting or restarting a container runs its existing code, which can change its own data.

1. In **Advanced › Studio**, scan the Git checkout and grant at least **Local management only**. Enable Manager and check that **Advanced › Authority › Services** permits the action.
2. In **Services**, select the checkout and enter the Compose project and service names. Use lowercase letters, digits, hyphens and underscores. Choose **Inspect**. This separate check fingerprints one Compose file in the checkout root and reads local container metadata. It does not evaluate the file.
3. Check the container ID, file fingerprint, local TCP ports, volume count and health. Confirm **Enroll…** for that specific container. Checkouts and containers that change need a fresh review.
4. Choose **Start…**, **Stop…** or **Restart…** and review the confirmation. Each action needs separate approval. **Refresh** checks the live state again. **Forget** removes the entry without stopping the service. Excluding or forgetting the checkout also removes the entry.

Use one existing container per service, the default Compose project network and fixed TCP ports published on `127.0.0.1`. Use the default stop signal, `SIGTERM` or `SIGINT`. Bind mounts, privileged or automatically removed containers and multiple Compose files are unsupported. Other containers on the network, active TCP clients or an inconclusive client check block an interruption. Check for unsaved work first. Connections can change after the check.

Octopod never creates or deletes containers, resets databases or removes volumes. It reports the observed running or stopped state separately from Docker health. If the result is uncertain, check the container in Docker Desktop before refreshing. A stop may still be in progress. Further controls stay blocked until a refresh observes the expected result. Octopod does not automatically retry.

On paired Telegram, look up the checkout ID with `/inventory`. Use `/inspectservice checkoutID projectName serviceName` to request a preview. Find the service ID with `/services`, then use `/service serviceID enroll`. Replace `enroll` with `refresh`, `start`, `stop`, `restart` or `forget` to request that action.
