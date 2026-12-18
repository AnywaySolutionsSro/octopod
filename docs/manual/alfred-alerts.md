# Alfred’s health alerts

Open **Manager → Advanced → Studio → Development health** for the latest check. While Manager is active, Alfred checks the Studio and [managed projects](project-health.md) about every 15 minutes. You can also send `/health` in [paired Telegram](telegram.md).

| Alert | What to do |
| --- | --- |
| **Health needs attention** | Check the Studio warnings and flagged projects. Match a short project ID with `/inventory`. |
| **Updates for your review** | Open **Suggestions** or send `/suggestions` to review major changes. |
| **Inspect the installed version** | Open **Activity** or send `/activity`. Check the package and any running installer before [clearing the hold](routine-updates.md#when-a-result-needs-attention). |

If Telegram is unpaired or the Studio cannot save an alert, Alfred checks again on the next scheduled pass. Once pairing or storage works, you get alerts for problems that still apply. Resolved problems do not build up in a backlog.

After the Studio saves an alert for Telegram, Alfred suppresses the same finding for seven days, even after a restart. Critical warnings and update holds can arrive at any hour and expire after 15 minutes. Major update notices follow quiet hours and expire after a day. Telegram delivery can fail or expire during that week. Check **Development health** and **Activity** if you miss a message.

## Briefings and budget warnings

Morning and evening briefings still appear in **Suggestions** while Telegram is unpaired. Alfred can queue the current briefing if pairing or storage recovers within two hours of its scheduled time. Older briefings expire.

Choose **Dismiss** on the [Suggestions](suggestions.md#dismiss-snooze-and-mute) card to skip that briefing. Once the Studio records the dismissal, Alfred skips any further attempts to queue it. Dismissing a morning briefing leaves the evening briefing and budget warnings available. A dismissal cannot withdraw a message already queued for Telegram.

Alfred also checks whether a budget warning or a spending stop still applies. These checks use the Studio’s local records and do not spend API credit.

## When the Studio shuts down

Alfred stops sending new alerts. A routine update still waiting for its health or version check skips installation. An installer already running can finish. Check **Activity** after restarting the Studio and inspect any update hold.
