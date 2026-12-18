# Project health

Alfred checks projects while [Manager](supervisor-manager.md) is active. In **Advanced → Studio → Studio inventory**, choose **Manage access…** for a checkout. **Local management only** is enough. **Exclude** or **Forget** stops these checks for that checkout. A project in the sidebar alone receives no checks.

A morning or evening briefing includes a health summary if the last reading is at most 30 minutes old. An older reading stays available with its age through `/health`. Excluding a checkout clears the cached report.

On [paired Telegram](telegram.md), send `/health` for the latest summary and up to eight flagged projects. Match a short project ID to a checkout in `/inventory`. A project can be both flagged and incomplete.

| Report | What to check |
| --- | --- |
| Checkout unavailable or changed | Check the folder and permissions on the Studio. Scan again in [Studio inventory](studio-inventory.md). Review a replacement checkout before granting access. |
| Git operation in progress | Look for a merge, rebase or other unfinished Git operation in the main checkout. A marker alone cannot prove there is a conflict. |
| Failed or interrupted sessions in 24h | Check recent sessions in the project. A session drops out of this count when its status changes or its last activity is over a day old. |
| Session check unavailable | Alfred could not read session counts. The check is incomplete. |
| Blocked assignments or assignments on owner hold | Open **Work** and inspect the assignment and its session. |
| Environment issues | Check the project's [Suggestions](suggestions.md) for a setup or sign-in problem. |
| Service issues at last check | Open **Advanced → Services** and choose **Refresh** to check an enrolled service again. Alfred uses its last saved result. |

Uncommitted edits, queued work and a stopped service alone do not raise an issue. A report without issues means only that these checks found none. The check does not run Git, tests or project tools, contact Docker or send project contents to an AI provider. It cannot verify builds, test results or every possible conflict.
