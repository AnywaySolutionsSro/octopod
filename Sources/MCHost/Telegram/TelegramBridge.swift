import Foundation
import MCProtocol

public actor TelegramBridge {
    /// Throws on failure. A successful revoke can have an unreadable Manager mode.
    public typealias Emergency = @Sendable (TelegramCommand) async throws -> ManagerMode?
    public typealias DirectReply = @Sendable (String) async -> Void
    public typealias Handle = @Sendable (TelegramCommand, @escaping DirectReply) async -> TelegramReply

    /// Correlate a direct answer with its request without putting host-issued
    /// identifiers into chat text or accepting any such identifier from a bot.
    struct Exchange: Sendable {
        let id: UUID
        let preceding: UUID?
        @TaskLocal static var current: Exchange?
    }

    /// Only the latest ordinary request can receive a follow-up. Neither a
    /// restart nor another pairing inherits evidence of delivery.
    private struct Reply {
        let request: UUID
        var answer: UUID?
        var verified: Int64?
    }
    private var recent: Reply?

    struct Challenge {
        let id: UUID
        let code: String
        let bot: Int64
        let expires: Date
        let api: TelegramAPI
        var match: (user: Int64, chat: Int64)?
    }

    private let file: URL
    private let studio: String
    private let key: TelegramToken
    private let send: TelegramAPI.Send
    private let handle: Handle
    private let emergency: Emergency
    private var ordinary: Task<Void, Never>?
    private let clock: @Sendable () -> Date
    private let calendar: Calendar
    private let automatic: Bool
    private var challenge: Challenge?
    private var journal: TelegramJournal?
    private var loop: Task<Void, Never>?
    private var verified: TelegramAPI?
    private var sender: Task<Void, Never>?
    var isSending: Bool { sender != nil }
    private var posting: TelegramJournal.Posting?
    private var generation = UUID()
    private var failure: String?

    public init(
        directory: URL, studio: String, keychain: any KeychainBackend,
        emergency: @escaping Emergency, handle: @escaping Handle
    ) {
        self.init(directory: directory, studio: studio, keychain: keychain, send: TelegramHTTPS.sender(),
                  clock: Date.init, automatic: true, emergency: emergency, handle: handle)
    }

    init(
        directory: URL, studio: String, keychain: any KeychainBackend, send: @escaping TelegramAPI.Send,
        clock: @escaping @Sendable () -> Date, automatic: Bool, calendar: Calendar = .autoupdatingCurrent,
        emergency: @escaping Emergency, handle: @escaping Handle
    ) {
        file = directory.appendingPathComponent("telegram.json")
        self.studio = studio
        key = TelegramToken(backend: keychain)
        self.send = send
        self.clock = clock
        self.calendar = calendar
        self.automatic = automatic
        self.handle = handle
        self.emergency = emergency
    }

    public enum Recovery: Sendable, Equatable {
        case ready, stopped, quarantined
    }

    /// Called only under HostLock, before the live bridge or control sockets start.
    /// No Telegram credential is needed to honor an already authenticated receipt.
    public static func recoverEmergencies(in directory: URL, apply: Emergency) async throws -> Recovery {
        let file = directory.appendingPathComponent("telegram.json")
        do {
            let data: Data
            do { data = try Data(contentsOf: file) }
            catch CocoaError.fileReadNoSuchFile { return .ready }
            var state = try JSONDecoder().decode(TelegramJournal.self, from: data)
            var recovery = Recovery.ready
            while let receipt = state.inbox.first(where: { $0.command.emergency }) {
                let mode = try await apply(receipt.command)
                if receipt.command == .stop { recovery = .stopped }
                state.invalidateConfirmations()
                state.acknowledgeEmergency(receipt, mode: mode)
                try state.write(to: file)
            }
            return recovery
        } catch {
            // Unknown receipts may include a stop. A verified local stop also
            // revokes grants. Only failure of this safety step blocks admission.
            _ = try await apply(.stop)
            return .quarantined
        }
    }

    public func start(recovery: Recovery = .ready) {
        guard journal == nil, failure == nil else { return }
        guard recovery != .quarantined else {
            failure = "Telegram recovery failed. Management is stopped. Unlink and pair again."
            return
        }
        do {
            var state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
            state.recheckQueuedText()
            journal = state
            run()
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            failure = "Cannot read Telegram state. Unlink and pair again."
        }
    }

    public func stop() {
        generation = UUID()
        recent = nil
        ordinary?.cancel()
        ordinary = nil
        sender?.cancel()
        sender = nil
        posting = nil
        verified = nil
        loop?.cancel()
        loop = nil
        challenge = nil
        journal = nil
    }

    private func save(_ state: TelegramJournal) throws {
        try state.write(to: file)
        journal = state
        wakeSender()
    }

    private func status() -> TelegramResponse {
        if let failure { return .failed(failure) }
        if let state = journal {
            let owner = state.owner
            return .linked(studio: studio, bot: owner.bot, user: owner.user, chat: owner.chat, lastPoll: state.lastPoll)
        }
        guard let setup = challenge else { return .disabled }
        guard setup.expires > clock() else {
            challenge = nil
            return .failed("Challenge expired. Start again.")
        }
        if let match = setup.match {
            return .matched(studio: studio, bot: setup.bot, user: match.user, chat: match.chat, revision: setup.id)
        }
        return .challenge(bot: setup.bot, code: setup.code)
    }

    public func setup(_ request: TelegramRequest) async -> TelegramResponse {
        do {
            switch request {
            case .status: break
            case .unlink:
                stop()
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
                try key.delete()
                failure = nil
            case .begin(let token):
                guard journal == nil, failure == nil else { return status() }
                stop()
                let id = generation
                let api = try TelegramAPI(token, send: send)
                let bot = try await api.verify()
                guard generation == id else { return status() }
                challenge = Challenge(id: UUID(), code: UUID().uuidString, bot: bot,
                                      expires: clock().addingTimeInterval(300), api: api)
            case .check:
                guard let setup = challenge, setup.match == nil, setup.expires > clock() else { return status() }
                let updates = try await setup.api.poll(-1, timeout: 0)
                guard challenge?.id == setup.id, challenge?.match == nil, setup.expires > clock(),
                      let message = updates.last?.message, message.direct, message.text == setup.code,
                      let user = message.from, !user.is_bot, user.id > 0 else { return status() }
                let check = "Check the IDs in Octopod to finish pairing."
                let receipt = try await setup.api.post(check, chat: message.chat.id, button: nil)
                guard challenge?.id == setup.id, challenge?.match == nil,
                      receipt.sent(by: setup.bot, to: message.chat.id, body: check) else { return status() }
                challenge?.match = (user.id, message.chat.id)
            case .confirm(let revision):
                guard let setup = challenge, setup.id == revision, let match = setup.match,
                      setup.expires > clock() else { return status() }
                let tail = try await setup.api.poll(-1, timeout: 0)
                guard challenge?.id == revision, setup.expires > clock() else { return status() }
                let owner = TelegramJournal.Owner(
                    revision: revision, bot: setup.bot, user: match.user, chat: match.chat, since: clock())
                let last = tail.last?.update_id ?? -1
                guard last >= -1, last < Int64.max else { throw TelegramError.invalid }
                var state = TelegramJournal(owner: owner, offset: last + 1)
                state.enqueue(.text("Paired. Try /status, /pending, /pause, /stop, /revoke or /resume."), studio: studio, now: clock())
                do { try key.store(setup.api.token) }
                catch {
                    return .failed("Couldn’t save the bot token. Unlock Keychain on the Studio, then click Refresh and try again.")
                }
                do { try save(state) }
                catch {
                    return .failed("The token is in Keychain, but the Studio couldn’t save the pairing. Check local storage, then click Unlink Telegram and pair again.")
                }
                challenge = nil
                run()
            }
            return status()
        } catch {
            if request == .unlink {
                failure = "Unlink incomplete. Revoke the bot token and try Unlink again."
                return status()
            }
            if case .begin = request { return .failed(Self.verificationFailure(error)) }
            return .failed("Couldn’t check Telegram messages. Check the Studio’s connection, then click Refresh and try again.")
        }
    }

    // Neither a transport error nor Telegram's description is safe to display.
    private static func verificationFailure(_ error: Error) -> String {
        switch error {
        case TelegramError.credentials:
            return "Paste only the complete token from BotFather, with no spaces inside it."
        case TelegramError.refused:
            return "Telegram rejected the verification request. Check that you copied the current token from BotFather."
        case TelegramError.unreachable, is URLError:
            return "Couldn’t reach Telegram. Check the Studio’s internet connection and try again."
        case TelegramError.retry(let seconds):
            let wait = seconds > 1 ? "\(seconds) seconds" : "one second"
            return "Telegram’s rate limit was reached. Wait \(wait) and try again."
        case TelegramError.identity:
            return "The bot identity didn’t match the token. Check the bot in BotFather before trying again."
        default:
            return "Couldn’t verify Telegram’s reply. Try again later."
        }
    }

    public func notify(_ text: String) {
        _ = enqueueNotice(text, urgent: false)
    }

    public func notifyDecision(_ text: String) {
        _ = enqueueNotice(text, urgent: true)
    }

    /// Acknowledge local persistence only. Telegram delivery can still expire.
    func enqueueNotice(_ text: String, urgent: Bool) -> Bool {
        guard urgent else { return queue(text, direct: nil) }
        guard let revision = journal?.owner.revision else { return false }
        return queue(text, direct: revision, expires: clock().addingTimeInterval(900))
    }

    private func queue(_ text: String, direct revision: UUID?, expires: Date? = nil, request: UUID? = nil,
                       generation id: UUID? = nil) -> Bool {
        guard var state = journal, id == nil || id == generation,
              revision == nil || revision == state.owner.revision else { return false }
        state.enqueue(.text(text), studio: studio, now: clock(), routine: revision == nil, expires: expires)
        guard (try? save(state)) != nil else { return false }
        if let request, recent?.request == request, state.outbox.last?.text == text {
            recent?.answer = state.outbox.last?.id
        }
        return true
    }

    private func run() {
        guard automatic else { return }
        let id = generation
        loop = Task {
            var delay = 1
            while generation == id && !Task.isCancelled {
                do {
                    try await cycle(waitForOrdinary: false)
                    delay = 1
                } catch {
                    if case TelegramError.retry(let seconds) = error { delay = max(delay, min(seconds, 3600)) }
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(delay * 2, 60)
                }
            }
        }
    }

    func cycle(waitForOrdinary: Bool = true) async throws {
        guard let initial = journal else { return }
        let revision = initial.owner.revision
        let id = generation
        try await drainEmergencies(revision)
        guard generation == id, journal?.owner.revision == revision else { return }
        verified = nil
        let api = try TelegramAPI(key.read(), send: send)
        guard try await api.verify() == initial.owner.bot, generation == id, journal?.owner.revision == revision else { return }
        try await dispatchOrdinary(revision, wait: waitForOrdinary)
        guard generation == id else { return }
        if automatic {
            verified = api
            wakeSender()
        } else {
            try await deliver(api, revision)
        }
        guard generation == id, let current = journal, current.owner.revision == revision else { return }
        let updates = try await api.poll(current.pollOffset(at: clock()), timeout: current.outbox.isEmpty ? 15 : 1)
        guard generation == id, var state = journal, state.owner.revision == revision else { return }
        var pending = posting
        let callbacks = state.receive(updates, now: clock(), posting: &pending)
        try save(state)
        posting = pending
        try await drainEmergencies(revision)
        try await dispatchOrdinary(revision, wait: waitForOrdinary)
        for callback in callbacks {
            guard journal?.owner.revision == revision, let message = callback.message else { return }
            await api.clear(chat: message.chat.id, message: message.message_id, callback: callback.id)
        }
    }

    /// Keep a stop/revoke in the durable inbox until its idempotent host action succeeds.
    /// A failed call or a failed write leaves the same receipt available for retry.
    private func drainEmergencies(_ revision: UUID) async throws {
        while let state = journal, state.owner.revision == revision,
              let receipt = state.inbox.first(where: { $0.command.emergency }) {
            recent = nil
            let mode = try await emergency(receipt.command)
            guard var latest = journal, latest.owner.revision == revision else { return }
            latest.invalidateConfirmations()
            latest.acknowledgeEmergency(receipt, mode: mode)
            try save(latest)
        }
    }

    /// Keep polling while a deployment or another ordinary command awaits host work.
    /// A single worker owns the ordinary inbox and its uncertain marker.
    private func dispatchOrdinary(_ revision: UUID, wait: Bool) async throws {
        guard ordinary == nil, let state = journal, state.owner.revision == revision,
              state.uncertain != nil || !state.inbox.isEmpty else { return }
        if wait {
            try await drain(revision)
            return
        }
        let id = generation
        ordinary = Task {
            defer { if generation == id { ordinary = nil } }
            // On a failed write the next cycle sees the still-durable receipt or claim.
            try? await drain(revision)
        }
    }

    /// Claim before crossing the host boundary. An interrupted operation is never retried blindly.
    private func drain(_ revision: UUID) async throws {
        if var state = journal, state.owner.revision == revision, !Task.isCancelled, state.uncertain != nil {
            state.uncertain = nil
            state.enqueue(.text("A previous command was interrupted. Verify the result in Octopod."), studio: studio, now: clock())
            try save(state)
        }
        while var state = journal, state.owner.revision == revision, let receipt = state.inbox.first,
              !receipt.command.emergency, !Task.isCancelled {
            // A short answer can choose a local session or accept an offer.
            // Wait for the bot echo. Pause and emergencies still take priority.
            if let posting, recent?.answer == posting.delivery,
               case .chat = receipt.command { return }
            state.inbox.removeFirst()
            if let expiry = receipt.expires, expiry <= clock() {
                state.enqueue(.text("Expired. Send a fresh instruction."), studio: studio, now: clock())
                try save(state)
                continue
            }
            state.uncertain = receipt.update
            if receipt.command == .pause { state.invalidateConfirmations() }
            try save(state)
            let preceding: UUID?
            if let message = receipt.message, let verified = recent?.verified, message > verified {
                preceding = recent?.request
            } else {
                preceding = nil
            }
            let exchange = Exchange(id: UUID(), preceding: preceding)
            recent = Reply(request: exchange.id)
            let id = generation
            let result = await Exchange.$current.withValue(exchange) {
                await handle(receipt.command) { [weak self] text in
                    _ = await self?.queue(text, direct: revision, request: exchange.id, generation: id)
                }
            }
            guard generation == id, !Task.isCancelled, var latest = journal, latest.owner.revision == revision else { return }
            latest.uncertain = nil
            latest.enqueue(result, studio: studio, now: clock())
            try save(latest)
            // A local list or clarification can be the referent of "the second
            // one". As for deferred chat, only a verified delivery can qualify.
            if case .text(let body) = result, recent?.request == exchange.id, latest.outbox.last?.text == body {
                recent?.answer = latest.outbox.last?.id
            }
        }
    }

    /// Only this task posts in automatic mode. A poll can stay open while a
    /// reply arrives. Poll cycles also wake us when a retry becomes due.
    private func wakeSender() {
        guard sender == nil, verified != nil, let revision = journal?.owner.revision,
              nextDelivery(revision) != nil else { return }
        let id = generation
        sender = Task {
            defer { if generation == id { sender = nil } }
            while generation == id, let api = verified, nextDelivery(revision) != nil,
                  (try? key.read()) == api.token {
                do {
                    try await deliver(api, revision)
                    if generation == id { try await dispatchOrdinary(revision, wait: false) }
                }
                catch { return } // A failed journal write leaves recovery to the next poll.
            }
        }
    }

    private func nextDelivery(_ revision: UUID) -> TelegramJournal.Delivery? {
        let now = clock()
        guard let state = journal, state.owner.revision == revision,
              !state.inbox.contains(where: { $0.command.emergency || $0.command == .pause }),
              state.retryAfter ?? .distantPast <= now else { return nil }
        let hour = calendar.component(.hour, from: now)
        return state.outbox.first(where: {
            ($0.echoRetryAfter ?? .distantPast) <= now && (!$0.routine || (7..<22).contains(hour))
        })
    }

    private func deliver(_ api: TelegramAPI, _ revision: UUID) async throws {
        guard let state = journal, let item = nextDelivery(revision) else { return }
        let id = generation
        let button = item.action == nil ? nil : UUID().uuidString
        if let expiry = item.expires, expiry <= clock() {
            var updated = state
            updated.outbox.removeAll { $0.id == item.id }
            try save(updated)
            return
        }
        posting = .init(delivery: item.id, button: button, text: item.text)
        defer { if generation == id { posting = nil } }
        do {
            // A notice about other work also breaks an implicit reference.
            recent?.verified = nil
            let sent = try await api.post(item.text, chat: state.owner.chat, button: button)
            guard generation == id, var latest = journal, latest.owner.revision == revision else { return }
            // A concurrent emergency, expiry or eviction must win over the
            // in-flight send. Never restore its remaining parts or handle.
            guard let index = latest.outbox.firstIndex(where: { $0.id == item.id }) else { return }
            latest.retryAfter = nil
            guard sent.sent(by: state.owner.bot, to: state.owner.chat, body: item.text) else {
                // A reported success may already be visible. Retry just this part once,
                // with a fresh handle, then discard the whole remaining preview.
                if latest.outbox[index].echoRetryAfter == nil {
                    latest.outbox[index].echoRetryAfter = clock().addingTimeInterval(15)
                } else {
                    latest.outbox.remove(at: index)
                }
                try save(latest)
                return
            }
            if var pending = item.followUps, !pending.isEmpty {
                var next = pending.removeFirst()
                next.followUps = pending.isEmpty ? nil : pending
                latest.outbox[index] = next
            } else {
                latest.outbox.remove(at: index)
            }
            if let button, let action = item.action, let expiry = item.expires, expiry > clock() {
                if let tap = posting?.tap, tap.message == sent.message_id {
                    // Consume instead of arming the card. The ordinary worker
                    // rechecks expiry and host revision before taking action.
                    latest.inbox.append(.init(update: tap.update, date: clock(), command: .confirm(action), expires: expiry))
                    try save(latest)
                    try await dispatchOrdinary(revision, wait: false)
                    await api.clear(chat: state.owner.chat, message: tap.message, callback: tap.query)
                    return
                }
                latest.cards[TelegramJournal.digest(button)] = .init(
                    message: sent.message_id, action: action, expires: expiry,
                    binding: TelegramJournal.Card.binding(item.text, action: action, revision: revision))
            }
            try save(latest)
            if recent?.answer == item.id { recent?.verified = sent.message_id }
        } catch {
            guard generation == id, var latest = journal, latest.owner.revision == revision else { return }
            var delay = 15
            if case TelegramError.retry(let seconds) = error { delay = max(delay, seconds) }
            latest.retryAfter = clock().addingTimeInterval(Double(delay))
            try save(latest)
        }
    }
}
