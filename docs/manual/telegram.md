# Telegram

Telegram control starts off. It needs a running Studio host and an internet connection.
Use a separate bot for each Studio. Telegram stores messages in the cloud. Anyone
who controls your Telegram account can use the paired chat and confirm actions.

## Pair on the Studio

1. Create a dedicated bot with BotFather. Keep its token private. Never send it to the bot.
2. On the Studio, open **Settings → Supervisor → Telegram**. Paste only the token
   into **Bot token** and click **Verify bot**. Octopod ignores surrounding
   spaces and line breaks. It clears the field when you submit it.
3. Within five minutes, send just the displayed code to the bot in a private
   chat. Click **Check for message**. Leave the code as your latest message
   until the bot replies.
4. Check the reply and the Studio, bot, user and chat IDs. If any ID is
   unexpected, click **Unlink Telegram**. Otherwise click **Allow this chat to
   control Studio**.
5. Wait for the pairing message. Send “Show my sessions”. Use **Refresh** in Settings
   to check the last successful poll.

### If pairing fails

After **Verify bot** fails, you can paste the token again immediately.
Octopod saves the token in Keychain only after you confirm the chat.

* If Octopod asks for the token alone, copy it without labels, extra text
  or spaces inside it. The Studio rejects an invalid paste before sending it.
* If Telegram rejects verification, check that you have the current token
  for the intended bot in BotFather.
* If the Studio cannot reach Telegram, check its internet connection.
  If Telegram limits requests, wait for the displayed interval before retrying.
* If the bot identity differs, check the bot in BotFather before retrying.
  If Octopod cannot verify the reply, try again later.
* If the message check fails, check the connection and click **Refresh**.
  Retry the displayed step before the code expires.
* If Keychain blocks saving the token, unlock it on the Studio and click
  **Refresh** to retry confirmation. If the Studio cannot save the pairing
  after storing the token, check local storage, click **Unlink Telegram**
  and start again.

## Use the paired chat

Send a fresh message in the paired private chat. Groups, Telegram replies,
quotes, forwards, edits and attachments cannot issue commands.

### Talk to an existing session

Enable Manager once on the Studio. Keep the session’s usual permissions.
There is no project scan, provider setup or ownership transfer for a direct
message to an existing session. Try these as separate messages.

| What you want | What to say |
|---|---|
| See open work | “Show my sessions” |
| Check one project | “Alfred, what's happening in Storefront?” |
| Read recent activity and messages | “Show recent messages in Main dev in Storefront” |
| Rename a session | “Rename Main dev in Storefront to Checkout” |
| Queue the next turn in a working Codex session | “Queue in Checkout: run the regression tests” |
| Review changes with Codex | “Review changes in Checkout” |
| Manage context | “Compact Checkout” or “Start a new conversation in Checkout” |
| Change settings | “Switch Checkout to Plan” or “Set the effort in Checkout to high” |
| Recover after a restart | “Resume interrupted Checkout” |
| Get fresh findings | “Refresh my suggestions” or “Suggest improvements for Storefront” |
| Guide an agent | “Tell Claude in Storefront to run the checkout tests” |
| Use the name from Octopod | “Ask Main dev in Storefront to check the logs” |
| Continue an idle session | “Continue working on Storefront” |
| Interrupt the current turn | “Stop the Storefront session” |
| Check approvals | “What needs my approval?” |
| Review one decision | “Approve the request in Storefront” or “Deny the request in Storefront” |

“List my projects and their underlying sessions” groups open sessions by
project and includes registered projects with no open work. “Show my
sessions” skips empty projects. Each row starts with a number and the
screened session title or name. Telegram stores these replies in the cloud.
Reply with a number, a title or a project, then say “Resume that session”.
If only one session is open in Storefront, “Resume the only session in
Storefront” goes straight to its review. To send a literal message, try
“Tell Main dev in Storefront to resume”. Check the exact message and
target before you press **Confirm**.

Use your project or session name. A status check shows activity and
permissions. It does not send the conversation to Telegram. If more than
one session matches, Alfred asks which one. Send “the Codex one” or its
number as your next message within five minutes. After a list you can
also say “Tell the first one to run the tests”. Wait for the list first.
If the chat loses track after a restart or another request, name the session again.
If a choice expires, repeat the instruction with the project and session name.

An explicit request for recent messages sends up to six screened excerpts
to your paired Telegram chat. Telegram stores them in the cloud. A status
check alone sends no transcript. No available history means Alfred can
only report the state he can read.

You can also ask to wake, restart, export or end an idle session, select
a model from its available models, reload skills, reload Claude plugins,
stop a background task by ID, or remove a queued Codex message by ID.
Export writes Markdown into the project on the Studio. Check the warning
before ending a session or changing permissions. Sign-in, trust prompts,
interactive forms, terminal input and actions without an Alfred preview
still need the app.

Check the agent, project, session ID, permission mode and instruction.
Press **Confirm** within two minutes. If Alfred first suggests a message,
say “do it” to [open its preview](telegram-offers.md). A working agent can
receive an instruction during its turn. For a session waiting on a decision,
review the request first or interrupt the turn. Interrupting keeps the
conversation. Intervening in an assigned worker or reviewer puts the job on hold.
You can still refer to that session in your next message.

**Allow everything** can run commands, delete files and push changes
without another approval. **Accept edits** can change files without asking.
An active turn can keep its earlier permissions after a change. If those
permissions are too broad, interrupt it and check its status before continuing.
Anyone controlling the paired account can confirm these instructions.
Use **Edit exceptions** in Manager to change supervision. To suspend
management, choose **Pause**. Say “Resume Alfred” to review a restart of management.
“Manage Main dev in Storefront” restores a manual exception after confirmation.
An explicit transfer can activate existing standing grants. Asking Alfred to
manage an already managed session leaves its grants alone.

### Check the Mac and review updates

Ask “What are these suggestions?” or “How is the Mac doing? I see Homebrew
cask upgrades, can you process them?” Alfred reads the Studio directly.
He includes suggestions beyond the first page. For one package family he
can include its exact review in the same reply. Read all parts and press
**Confirm** to start. For the limits on app updates, see
[Execute suggestions](supervisor-manager.md#execute-suggestions).

You can split this into two messages. Ask “Summarise suggestions” and
then “Start with updating the casks”. Alfred uses the current visible
cask suggestions. If anything changes before you confirm, ask for a
fresh review. A running app, an unknown app or a local administrator
prompt can still prevent an update.

### Command shortcuts

Use `/help` to see the shortcuts. `/send sessionID text` and
`/interrupt sessionID` use the same previews as plain language.
Use `/status` and `/pending` to check the host. Use `/pause` or `/stop` to
control management and `/revoke` to end standing grants. Review the
`/resume` preview and press **Confirm** within two minutes. Typing “yes”
cannot confirm a card. These commands do not require a model key.

Long confirmations arrive in up to six numbered parts with a shared reference
and expiry. Only the last part has **Confirm**. It approves the entire action.
Check the reference and read every part in order. When you press **Confirm**,
Octopod checks the text of the message with the button. It cannot recheck
earlier parts. If the button message differs, Octopod rejects that press.
If any part looks changed, is missing or has expired, request a fresh preview.
Sensitive content, a blank preview or a line too long to show safely
withholds the whole action.

Telegram can show a message before the Studio receives its delivery receipt.
If you press **Confirm** or reply “do it” immediately, the Studio waits for
verification. Repeated taps still count once. A stop, revocation or pause
can cancel the request while it waits. If the Studio restarts before
verification, check the result in Octopod and request a fresh preview.

A retry can repeat a message. If Telegram reports success but returns an
unexpected copy, Octopod retries that message once after 15 seconds. A
second mismatch ends delivery of that message and any remaining preview
parts. Buttons on unverified copies cannot confirm an action. Check
`/pending` if a reply is missing or a button does nothing.

If several requests are pending in one session, send “Approve request”
or “Deny request” followed by the full decision ID shown in the alert.
Read the exact preview before pressing **Confirm**. Ask “What needs my
approval?” again if the request has changed. If the agent reports an
untrusted folder or you exclude the project, the decision disappears
from the list and an earlier card cannot settle it.
Review the session in Octopod. Use `/policy` to see the current rules. See
[manager memory and briefings](project-page-and-supervisor.md#memory)
for preferences and scheduling.

### Find your Studio projects

Ask “What projects do you see?” or “List my projects”. Alfred checks
**Projects** on the Studio, including folders without Git and projects
with no open sessions. He shows counts of working, waiting and idle
sessions. Open sessions in other folders have a separate heading.
Excluded and hidden folders and their children stay out of the list,
even through a linked parent. Unsafe names appear as **[withheld]**.

Send `/projects` for the same list in plain language and a separate
**Provider-approved assignment IDs** section. Only those IDs identify Git
projects approved for managed work with a provider. Seeing a project gives
Alfred no extra access. If that section says **none**, you can still see
your projects. For more rows, follow the hint and send `/projects 2`,
then `/projects 3` and so on. Each page checks the current list and shows
up to 24 folders and 10 IDs. Both the paired chat and the ordinary app
panel reject invalid page arguments locally.

These lookups work even with Manager off. The Studio answers without
sending the list to a model or starting any work. The paired chat
receives the reply. A missing list is reported as unavailable.
If Alfred says “I can’t display this list safely”, he withholds the whole
page. Open **Projects** in Octopod to check the list.

### Check open work and ownership

Ask “Which projects do I have open?”, “What’s running?” or “Which sessions
are active?” The Studio answers from current session records, even with no
provider key or approved projects. A working session is busy, a waiting
session needs you and an idle session is open but doing no work. Ended
sessions and projects under excluded folders are omitted. The reply shows
up to 24 projects in a project summary or 35 sessions in a grouped list.
Long rows can reduce the number shown. Say “More sessions” for the next
page when offered. Numbers refer to the page you just received. A worker
can keep making progress while you choose. Ask for the list again if the
sessions change or you switch a session to a different conversation.
If Alfred asks you to choose from several pages, use a number on the
page you can see. For a title that looks like a project qualifier, say
“Show recent messages in the session named Claude in Demo”.
Some labels are withheld for privacy.

* `/sessions` shows IDs, agents, activity, ownership, projects and session names.
* `/projects` lists Studio projects and provider-approved assignment IDs separately.
* `/inventory` lists folders discovered by a Studio scan and their access state.

Alfred automatically supervises unrestricted structured Claude and Codex
sessions in every permission mode. Saved exceptions and assignment
ownership still apply. Terminal sessions and restricted sessions stay
manual. Management runs while Manager is active. It grants no extra
project access. You can say “Manage the Storefront session” or
“Switch the Storefront session to manual” to change an exception.

To make an exception, send `/transfer sessionID manual|assisted|managed`.
Use an ID from `/sessions` and choose one mode. Check the preview and
press **Confirm**. See [automatic session management](supervisor-manager.md#automatic-session-management).

### Ask Alfred

Send one request at a time. Recognized session requests are resolved
locally. Other conversation goes to Alfred. Ordinary chat and `/askproject` send
the answer or an error without a separate acceptance message. The Studio
can send the answer while it waits for incoming Telegram messages.

Ordinary chat appears in the global Supervisor conversation. The Telegram
request uses the current message, relevant Manager memories and a summary
of current Studio activity. Alfred can refer to a session you just selected
and its permissions. Octopod groups the sessions by folder and shares
folder names only for projects with provider access. This summary excludes
session titles, IDs and transcripts. The provider receives no earlier panel
messages, app tools or decision contents. Ask “Show my sessions” for the
named list from the Studio. The usual provider and budget settings apply.
Avoid secrets, private paths and source code. Long or
sensitive replies can be withheld. Octopod checks incoming and outgoing
text for common credentials, webhook URLs and private paths. After a
restart it checks queued messages again before processing or sending them.
These checks can miss secrets. Telegram already has a copy of anything you send.

Routine notifications wait from 22:00 until 07:00 Studio time. Only the
latest unsent morning or evening briefing stays queued. It expires after
two hours. Other routine notices expire after a day. Decision alerts bypass
quiet hours and expire after 15 minutes. Check `/pending` for the current
requests even if an alert never arrived.

## Send a task list

Use `/scan`, `/inventory` and `/admit id` to approve projects and provider
access. Use a project name or ID from **Provider-approved assignment IDs**
in `/projects`. Send one message like this.

```text
/list
storefront claude Add a regression test for duplicate cart lines
accounts codex Document the account recovery flow
storefront codex after=1,2 Audit the published help links
```

Review the projects, workers and objectives together. Confirming queues
all the tasks in new worktrees. A missing project or invalid entry prevents
the whole list from starting. Use `/status` to track assignments.
The third task waits for both earlier reviews. Use only earlier line numbers
after `after=` with commas and no spaces. Related steps that need the same
unmerged changes belong in one `/assign`.
See [Supervisor Manager](supervisor-manager.md) for the controls.

If Supervisor offers a plan at the end of a reply, “do it” opens the
confirmation for the complete list. Check the names, tasks and order before
confirming. A malformed list cannot turn its last line into a separate offer.
Two tasks with the same project, agent and objective count as duplicates
even if their prerequisites differ. The status report includes every retained
assignment ID and omits titles that cannot be sent safely. If the combined
report triggers the privacy filter, you get IDs and states without titles.
Use `/job id` with the first eight characters from `/status` to
see prerequisite states, worker, reviewer, corrections and candidate commit.
The commit appears in two groups. A reviewed local commit still needs a
separate decision to publish or deploy.

Use `/mcp` to list enrolled clients and `/revokemcp id` to revoke one.
Enrollment and key creation stay in Octopod.

## After a connection gap

The Studio can receive `/stop` while another command is running. Within a
batch it handles `/stop` first, then `/revoke`, then `/pause`. It keeps
a recorded stop or revocation until it succeeds, even across a restart
without a network connection. A message still waiting on Telegram cannot
protect a disconnected Studio.

If the Studio cannot read the saved Telegram state, it stops management,
revokes grants and skips automatic session resumption. Use the native app
to unlink and pair again. If the Studio cannot record the stop, it refuses
to start the host. Check the Studio’s storage before restarting.

After a day without a successful poll, the Studio warns you that messages
may be missing. It ignores ordinary instructions waiting from before the
reconnection, even if they arrive in a later batch. Send a new `/status`
or `/pending` before resending a request. Notifications can repeat.
Instructions expire after 15 minutes. Stop and revocation still work
regardless of age. Check Octopod if a confirmation expires or a command
was interrupted.

## Disconnect or rotate the token

Click **Unlink Telegram** in the Studio settings. This stops polling, clears
the pairing and queued messages and removes the token from Keychain. It
does not clear Telegram’s copy or undo completed actions. If you lose access
or suspect compromise, revoke the token through BotFather, secure the account,
then pair again with a fresh token.
