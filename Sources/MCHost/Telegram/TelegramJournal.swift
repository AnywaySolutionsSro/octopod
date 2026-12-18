import CryptoKit
import Foundation
import MCProtocol

/// One atomic snapshot in the private host folder. The host lock serializes writers.
struct TelegramJournal: Codable {
    struct Owner: Codable {
        let revision: UUID
        let bot: Int64
        let user: Int64
        let chat: Int64
        let since: Date
    }

    struct Receipt: Codable {
        let update: Int64
        let date: Date
        let command: TelegramCommand
        let expires: Date?
        // Earlier journals lack this proof of message order.
        var message: Int64?
    }

    struct Card: Codable {
        let message: Int64
        let action: String
        let expires: Date
        let binding: String?

        static func binding(_ text: String, action: String, revision: UUID) -> String {
            digest("\(revision.uuidString):\(digest(text)):\(action)")
        }
    }

    struct Delivery: Codable {
        var id = UUID()
        let text: String
        var action: String?
        var expires: Date?
        var routine = false
        // A non-nil deadline also records that this part used its one echo retry.
        var echoRetryAfter: Date?
        // Only the last message carries the action. An older reader that
        // ignores this field can show a prefix, but cannot confirm it.
        var followUps: [Delivery]?

        var briefing: Bool {
            routine && (text.hasPrefix("Morning briefing\n") || text.hasPrefix("Evening briefing\n"))
        }

        var safeForReplay: Bool {
            safe(text) && (followUps ?? []).allSatisfy(\.safeForReplay)
        }
    }

    /// Ephemeral evidence only. A restart cannot turn an unverified tap into
    /// an instruction, even when its incoming update ID was already saved.
    struct Posting {
        let delivery: UUID
        let button: String?
        let text: String
        var tap: (update: Int64, message: Int64, query: String)?
    }

    let owner: Owner
    var offset: Int64
    var lastPoll: Date?
    var lastUpdate: Date?
    var freshAfter: Date?
    var received = Set<Int64>()
    var inbox = [Receipt]()
    var cards = [String: Card]()
    var outbox = [Delivery]()
    var retryAfter: Date?
    var uncertain: Int64?

    /// Older snapshots may have accepted text the current privacy filter withholds.
    /// Keep a multipart preview together, including parts not yet sent.
    mutating func recheckQueuedText() {
        let count = inbox.count + outbox.count
        inbox.removeAll { receipt in
            if case .chat(let text) = receipt.command { return !Self.safe(text) }
            return false
        }
        outbox.removeAll { !$0.safeForReplay }
        if inbox.count + outbox.count != count {
            append(Delivery(text: Self.withheld))
        }
    }

    mutating func invalidateConfirmations() {
        inbox.removeAll { pending in
            if case .confirm = pending.command { return true }
            return false
        }
        cards.removeAll()
        outbox.removeAll { $0.action != nil || $0.followUps != nil }
    }

    static func revokeReceipt(_ mode: ManagerMode?) -> String {
        "Standing grants revoked. Manager mode was \(mode?.rawValue ?? "unavailable") when checked afterward."
    }

    mutating func acknowledgeEmergency(_ receipt: Receipt, mode: ManagerMode?) {
        inbox.removeAll { $0.update == receipt.update }
        let text = receipt.command == .stop ? "Manager stopped or already off." : Self.revokeReceipt(mode)
        append(Delivery(text: text))
    }

    func write(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    static func safe(_ text: String, limit: Int = 4000) -> Bool {
        guard text.utf16.count <= limit, text.contains(where: { !$0.isWhitespace }),
              !SupervisorText.hasHiddenScalars(text), !privatePath(text) else { return false }
        let quoted = text.replacingOccurrences(of: "'", with: "\"")
        guard LogRedaction.redact(quoted) == quoted,
              !text.contains(/[0-9]{1,20}:[A-Za-z0-9_-]{16,}|-----BEGIN |(?i:--(?:token|password|api[-_]key|user)|-u)\s+\S/) else { return false }
        // Keep decision UUIDs usable outside URLs. Scan links separately,
        // including percent-encoded credentials and webhook paths.
        let masked = text.replacing(/\b[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12}\b/, with: "ID")
        guard ConfigRedactor.hideTokens(masked) == masked else { return false }
        return text.matches(of: /[A-Za-z][A-Za-z0-9+.-]{0,31}:\/\/[^\s"'<>]+/).allSatisfy { match in
            let link = String(match.output)
            guard let decoded = link.removingPercentEncoding else { return false }
            return !privatePath(decoded) && ConfigRedactor.redactLine(decoded) == decoded
        }
    }

    private static func privatePath(_ text: String) -> Bool {
        text.contains(/(?i:\/users\/|file:\/\/|(?:^|[\s\/])\.(?:ssh|aws|codex|claude|env)\b)/)
    }

    /// Validate the complete disclosure before splitting. A long indivisible
    /// line cannot be presented unambiguously, so refuse the whole preview.
    static func previewParts(_ summary: String) -> [String]? {
        guard safe(summary, limit: 6 * 3780) else { return nil }
        if summary.utf16.count < 3780 { return [summary] }
        var parts = [String]()
        var page = ""
        var count = 0
        for line in summary.split(separator: "\n", omittingEmptySubsequences: false) {
            let size = line.utf16.count
            guard size < 3780 else { return nil }
            if count + size >= 3780 {
                guard parts.count < 5, !page.isEmpty else { return nil }
                parts.append(page)
                page = ""
                count = 0
            }
            if count > 0 { page.append("\n") }
            page.append(contentsOf: line)
            count += size + 1
        }
        parts.append(page)
        return parts.allSatisfy { $0.contains { !$0.isWhitespace } } ? parts : nil
    }

    private static func preview(_ summary: String, action: String, studio: String, expiry: Date) -> Delivery? {
        guard action.contains(where: { !$0.isWhitespace }), !studio.contains(where: \.isNewline),
              safe(studio), let parts = previewParts(summary) else { return nil }
        let ref = UUID().uuidString.prefix(8)
        var messages = [Delivery]()
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            let header = parts.count == 1 ? studio : "\(studio) · \(ref) · Part \(index + 1)/\(parts.count)"
            let note = last && parts.count > 1 ? "Confirm all \(parts.count) parts of \(ref) together. " : ""
            let text = "\(header)\n\(part)\n\(note)Once only. Expires \(expiry.ISO8601Format())."
            guard safe(text) else { return nil }
            messages.append(Delivery(text: text, action: last ? action : nil, expires: expiry))
        }
        var first = messages.removeFirst()
        if !messages.isEmpty { first.followUps = messages }
        return first
    }

    private static let withheld = "Content withheld. Review it in Octopod."

    mutating func enqueue(_ reply: TelegramReply, studio: String, now: Date, routine: Bool = false, expires: Date? = nil) {
        outbox.removeAll { ($0.expires ?? .distantFuture) <= now }
        let item: Delivery
        switch reply {
        case .deferred: return
        case .text(let text):
            var textItem = Delivery(text: Self.safe(text) ? text : Self.withheld, expires: expires, routine: routine)
            if routine {
                textItem.expires = now.addingTimeInterval(textItem.briefing ? 7200 : 86400)
                if textItem.briefing { outbox.removeAll { $0.briefing } }
            }
            item = textItem
        case .preview(let summary, let action):
            let expiry = now.addingTimeInterval(120)
            item = Self.preview(summary, action: action, studio: studio, expiry: expiry) ?? Delivery(text: Self.withheld)
        }
        append(item)
    }

    private mutating func append(_ item: Delivery) {
        if item.routine && outbox.contains(where: { $0.routine && $0.text == item.text }) { return }
        if outbox.count >= 256 { outbox.remove(at: outbox.firstIndex(where: \.routine) ?? 0) }
        outbox.append(item)
    }

    func pollOffset(at now: Date) -> Int64 {
        // After a quiet week Telegram can choose a lower update ID.
        now.timeIntervalSince(lastUpdate ?? owner.since) >= 6 * 86400 ? 0 : offset
    }

    mutating func receive(_ updates: [TelegramUpdate], now: Date, posting: inout Posting?) -> [TelegramUpdate.Callback] {
        let gap = now.timeIntervalSince(lastPoll ?? owner.since) >= 86400
        if gap {
            // A backlog can span multiple polls, including polls after a restart.
            freshAfter = now
            invalidateConfirmations()
            append(Delivery(text: "Telegram may have missed messages. Check /status and resend instructions."))
        }
        lastPoll = now
        cards = cards.filter { $0.value.expires > now }
        var callbacks = [TelegramUpdate.Callback]()
        // The saved offset excludes all earlier batches. Within this batch
        // accept each ID at most once, even if the order changes. A quiet
        // week starts a new sequence where IDs can be reused.
        let floor = pollOffset(at: now)
        if !updates.isEmpty {
            received.removeAll()
            offset = floor
        }
        for update in updates where update.update_id >= floor && update.update_id < Int64.max {
            guard received.insert(update.update_id).inserted else { continue }
            offset = max(offset, update.update_id + 1)
            lastUpdate = now
            if let message = update.message, message.direct, message.chat.id == owner.chat,
               let sender = message.from, sender.id == owner.user, !sender.is_bot,
               let text = message.text, Double(message.date) > owner.since.timeIntervalSince1970 {
                let date = Date(timeIntervalSince1970: Double(message.date))
                let command: TelegramCommand
                switch text {
                case "/status": command = .status
                case "/pending": command = .pending
                case "/pause": command = .pause
                case "/stop": command = .stop
                case "/revoke": command = .revoke
                case "/resume": command = .resume
                default:
                    guard Self.safe(text) else {
                        append(Delivery(text: "Send a fresh plain text request without secrets or a supported command."))
                        continue
                    }
                    command = .chat(text)
                }
                let emergency = command == .stop || command == .revoke
                let expires = emergency ? nil : date.addingTimeInterval(900)
                if !emergency && (gap || date <= (freshAfter ?? owner.since) || date.timeIntervalSince(now) > 60) {
                    append(Delivery(text: "Please send a fresh instruction."))
                    continue
                }
                inbox.append(Receipt(update: update.update_id, date: date, command: command, expires: expires,
                                     message: message.message_id))
            } else if let query = update.callback_query, !query.id.isEmpty, query.from.id == owner.user, !query.from.is_bot,
                      let message = query.message, message.direct, message.chat.id == owner.chat,
                      message.from?.id == owner.bot, message.from?.is_bot == true,
                      let text = message.text, let data = query.data {
                // Telegram may show a button before sendMessage returns. The
                // sender still has to verify this exact bot message and ID.
                if posting?.button == data, posting?.text.utf8.elementsEqual(text.utf8) == true {
                    if posting?.tap == nil {
                        posting?.tap = (update.update_id, message.message_id, query.id)
                    }
                    continue
                }
                let digest = Self.digest(data)
                guard let card = cards[digest], card.message == message.message_id,
                      card.binding == Card.binding(text, action: card.action, revision: owner.revision) else {
                    append(Delivery(text: "Invalid, expired or already used. Check /status or /pending."))
                    continue
                }
                cards.removeValue(forKey: digest)
                callbacks.append(query)
                inbox.append(Receipt(update: update.update_id, date: now, command: .confirm(card.action), expires: card.expires))
            }
        }
        inbox.sort { $0.command.priority > $1.command.priority }
        return callbacks
    }
}

extension TelegramCommand {
    var emergency: Bool { self == .stop || self == .revoke }
    var priority: Int { self == .stop ? 3 : (self == .revoke ? 2 : (self == .pause ? 1 : 0)) }
}
