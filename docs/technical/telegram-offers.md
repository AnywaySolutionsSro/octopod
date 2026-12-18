# Telegram proposal continuity

[Telegram control](telegram.md) describes pairing, the journal and confirmation cards.

An implicit acceptance such as `do it` opens a review only for a recent
Telegram answer. The host never parses a private panel answer to construct
that review.

For an existing session, `AlfredSessionRequest.offer` also recognizes a
final plain-language message or interruption proposal. Its target must
occur in the owner's request. On acceptance the host resolves that name
against live sessions. The provider does not receive session history, IDs
or a tool for sending input. The owner still confirms the exact action.

`Sources/MCHost/Supervisor/SupervisorAgent.swift` requires `end_turn` for
an isolated Telegram answer and for a panel answer that parses as a Manager
offer. An interrupted list can already contain a valid task. The host
settles usage but rejects that partial answer. The panel still accepts
ordinary prose. `SupervisorService.storeGlobal` also rejects a proposal if
cleaning or shortening the answer changes the text that the panel parses.

* `Sources/MCHost/Telegram/TelegramBridge.swift` creates a fresh
  `Exchange` for each ordinary request. The task-local exchange follows
  the asynchronous Supervisor turn. The bridge tracks the outbox slot
  for its direct reply. Deferred acceptance adds no acknowledgement.
  A successful echo of that reply records the bot message ID.
* `Sources/MCHost/Telegram/TelegramJournal.swift` saves the incoming
  message ID on each plain-text receipt. The next ordinary request can
  reference the verified exchange only when its message ID is higher.
  Old receipts without a message ID cannot establish that order.
  Other notices break the link. Emergency commands, a restart and unlinking
  clear the in-memory delivery evidence.
* `Sources/MCHost/Supervisor/SupervisorService+Global.swift` records at most one
  `TelegramOffer` in memory. Only a successfully stored Telegram response
  that fits the complete 3,800-byte reply unchanged, passes the privacy
  checks and ends with a command accepted by `ManagerOffer` qualifies.
  The offer includes the command, manager revision, reply ID, time and exchange ID.
  A direct host call without a bridge exchange can only refer to another
  such call. The bridge always requires verified delivery.
* `Sources/MCHost/Engine/HostEngine+Telegram.swift` consumes the offer on
  the next ordinary request. Acceptance needs an active manager, the same
  revision, an age from zero to under 15 minutes and the same last reply
  in the current global conversation. The host resolves the original command
  through the usual controls. A missing or stale reference returns a local
  response without a model call. The existing one-use confirmation still
  checks the exact action and the current state.

With Manager active, the host handles direct preferences recognized by
`ManagerOffer.ownerMemory` locally. If `learn` is forbidden it returns
`ManagerIssue.restricted` before storing a conversation turn or calling
the provider. This check leaves ordinary questions on the chat path.

`Tests/MCHostTests/Supervisor/AlfredTelegramOfferTests.swift` covers the
global conversation, interrupted requests, truncation, privacy and review.
`Tests/MCHostTests/TelegramTests.swift` exercises the bridge with a fake
Bot API, including delivery order, pairing, restart and callback replay.
