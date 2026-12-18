import Foundation
import MCProtocol
import Security
import Synchronization
import Testing
@testable import MCHost

private let fakeToken = "9191919191:" + String(repeating: "a_", count: 18)
private let ownerID: Int64 = 8_080_808_080
private let chatID: Int64 = 7_070_707_070
private let botID: Int64 = 9_191_919_191
private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func quoted(_ text: String) -> String {
    String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
}

private func message(
    _ text: String, from: Int64 = ownerID, chat: Int64 = chatID, kind: String = "private",
    bot: Bool = false, extra: String = "", date: Int = 1_800_000_010, id: Int = 77
) -> String {
    """
    {"message_id":\(id),"date":\(date),"from":{"id":\(from),"is_bot":\(bot)},
     "chat":{"id":\(chat),"type":"\(kind)"},"text":\(quoted(text))\(extra)}
    """
}

private func update(_ id: Int, _ message: String, field: String = "message") -> String {
    "{\"update_id\":\(id),\"\(field)\":\(message)}"
}

private func callback(_ id: Int, _ handle: String, from: Int64 = ownerID, msg: Int = 77, source: String? = nil) -> String {
    let source = source ?? message("Preview", from: botID, bot: true).replacingOccurrences(of: ":77,", with: ":\(msg),")
    return update(id, """
        {"id":"query","from":{"id":\(from),"is_bot":false},"message":\(source),"data":"\(handle)"}
        """, field: "callback_query")
}

private final class BotProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let fixture = request.value(forHTTPHeaderField: "X-Fixture")
        if fixture == "offline" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url]))
            return
        }
        let status = Int(fixture ?? url.lastPathComponent) ?? 200
        let response: URLResponse = fixture == "nonHTTP"
            ? URLResponse(url: url, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
            : HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body: Data
        switch fixture ?? url.path {
        case "success":
            body = Data("""
                {"ok":true,"result":{"id":9191919191,"is_bot":true,"first_name":"Fixture",
                "username":"fixture_bot","can_join_groups":true,"can_read_all_group_messages":false,
                "supports_inline_queries":false,"can_connect_to_business":false,"has_main_web_app":false}}
                """.utf8)
        case "wrongBot": body = Data(#"{"ok":true,"result":{"id":12,"is_bot":true}}"#.utf8)
        case "notBot": body = Data(#"{"ok":true,"result":{"id":9191919191,"is_bot":false}}"#.utf8)
        case "broken": body = Data("invalid \(url.absoluteString)".utf8)
        case "refused", "401", "404":
            body = Data("""
                {"ok":false,"error_code":401,"description":"\(url.absoluteString)"}
                """.utf8)
        case "429": body = Data(#"{"ok":false,"error_code":429,"parameters":{"retry_after":29}}"#.utf8)
        case "limited": body = Data(#"{"ok":false,"error_code":429}"#.utf8)
        case "briefLimit": body = Data(#"{"ok":false,"error_code":429,"parameters":{"retry_after":1}}"#.utf8)
        case "/429" where url.query == nil: body = Data(#"{"ok":false,"parameters":{"retry_after":29}}"#.utf8)
        case "/large": body = Data(repeating: 0, count: 4 * 1024 * 1024 + 1)
        default: body = Data(#"{"ok":true}"#.utf8)
        }
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func getMe(_ fixture: String) -> TelegramAPI.Send {
        let config = URLSessionExchanger.makeConfiguration()
        config.protocolClasses = [BotProtocol.self]
        let send = TelegramHTTPS.sender(configuration: config)
        return { request in
            #expect(request.url?.absoluteString == "https://api.telegram.org/bot\(fakeToken)/getMe")
            #expect(request.httpMethod == "POST")
            var tagged = request
            tagged.setValue(fixture, forHTTPHeaderField: "X-Fixture")
            return try await send(tagged)
        }
    }
}

private actor FakeBot {
    var updates = [String]()
    var offsets = [Int64]()
    var commands = [TelegramCommand]()
    var texts = [String]()
    var button: String?
    var preview: String?
    var offline = false
    var rateLimit = false
    var changedReceipt = false
    var deferred: TelegramBridge.DirectReply?
    private var hooks = [String: @Sendable () async throws -> Void]()

    func before(_ method: String, _ hook: @escaping @Sendable () async throws -> Void) { hooks[method] = hook }
    func limit() { rateLimit = true }
    func changeReceipt() { changedReceipt = true }
    func setOffline(_ value: Bool) { offline = value }

    func queue(_ items: [String]) {
        updates = items.map { $0.replacingOccurrences(of: quoted("Preview"), with: quoted(preview ?? "Preview")) }
    }
    func handle(_ command: TelegramCommand, reply: @escaping TelegramBridge.DirectReply) -> TelegramReply {
        deferred = reply
        commands.append(command)
        if command == .resume { return .preview(summary: "Resume all work", action: "resume-revision-42") }
        return .text("Done")
    }

    func send(_ request: URLRequest) async throws -> Data {
        let url = try #require(request.url)
        #expect(url.absoluteString == "https://api.telegram.org/bot\(fakeToken)/\(url.lastPathComponent)")
        #expect(request.httpMethod == "POST")
        if offline { throw URLError(.notConnectedToInternet) }
        try await hooks.removeValue(forKey: url.lastPathComponent)?()
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result: String
        switch url.lastPathComponent {
        case "getMe": result = "{\"id\":\(botID),\"is_bot\":true}"
        case "getUpdates":
            offsets.append(try #require(body["offset"] as? Int64))
            result = "[" + updates.joined(separator: ",") + "]"
            updates.removeAll()
        case "sendMessage":
            #expect(body["chat_id"] as? Int64 == chatID)
            if rateLimit {
                rateLimit = false
                return Data(#"{"ok":false,"parameters":{"retry_after":30}}"#.utf8)
            }
            let text = try #require(body["text"] as? String)
            texts.append(text)
            #expect(body["protect_content"] as? Bool == true)
            #expect((body["link_preview_options"] as? [String: Bool])?["is_disabled"] == true)
            if let markup = body["reply_markup"] as? [String: [[[String: String]]]] {
                button = markup["inline_keyboard"]?.first?.first?["callback_data"]
                preview = text
            }
            result = message(changedReceipt ? "Changed text" : text, from: botID, bot: true)
            changedReceipt = false
        case "answerCallbackQuery": result = "true"
        case "editMessageReplyMarkup": result = message("Cleared", from: botID, bot: true)
        default: throw TelegramError.invalid
        }
        return Data("{\"ok\":true,\"result\":\(result)}".utf8)
    }
}

private final class Rig: Sendable {
    let keys = RecordingKeychain()
    let bot = FakeBot()
    let now = Mutex(epoch)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        keys.updateStatus = errSecItemNotFound
        keys.copyResult = (errSecSuccess, Data(fakeToken.utf8))
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func bridge(
        automatic: Bool = false, emergency: TelegramBridge.Emergency? = nil, handle: TelegramBridge.Handle? = nil,
        send: TelegramAPI.Send? = nil
    ) -> TelegramBridge {
        TelegramBridge(directory: root, studio: "Studio", keychain: keys, send: send ?? { try await self.bot.send($0) },
                       clock: { self.now.withLock { $0 } }, automatic: automatic, calendar: TestCalendar.utc,
                       emergency: emergency ?? { command in
                           _ = await self.bot.handle(command, reply: { _ in })
                           return .stopped
                       },
                       handle: handle ?? { command, reply in await self.bot.handle(command, reply: reply) })
    }

    func pair(emergency: TelegramBridge.Emergency? = nil) async throws -> TelegramBridge {
        let bridge = bridge(emergency: emergency)
        await bridge.start()
        #expect(await bridge.setup(.status) == .disabled)
        #expect(keys.calls.isEmpty)
        guard case .challenge(let botIDReceived, let code) = await bridge.setup(.begin(fakeToken)) else {
            throw TelegramError.invalid
        }
        #expect(botIDReceived == botID)
        await bot.queue([update(1, message(code, kind: "group"))])
        #expect(await bridge.setup(.check) == .challenge(bot: botID, code: code))
        await bot.queue([update(2, message(code))])
        guard case .matched(let studio, let verifiedBot, let user, let chat, let revision) = await bridge.setup(.check) else {
            throw TelegramError.invalid
        }
        #expect(studio == "Studio" && verifiedBot == botID && user == ownerID && chat == chatID)
        _ = await bridge.setup(.confirm(UUID()))
        #expect(keys.calls.isEmpty)
        await bot.queue([update(3, message("/resume"))])
        let linked = TelegramResponse.linked(studio: studio, bot: botID, user: ownerID, chat: chatID, lastPoll: nil)
        #expect(await bridge.setup(.confirm(revision)) == linked)
        #expect(keys.calls.map(\.call) == ["update", "add"])
        now.withLock { $0 = epoch.addingTimeInterval(10) }
        return bridge
    }
}

@Suite struct TelegramTests {
    @Test(.timeLimit(.minutes(1)))
    func releaseStoppingDuringPersistedInboxRecoveryPreventsPolling() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await paired.stop()
        let file = rig.root.appendingPathComponent("telegram.json")
        var state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
        state.inbox.append(.init(update: 4, date: epoch, command: .status, expires: nil))
        try state.write(to: file)
        let before = await rig.bot.offsets
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let bridge = rig.bridge(handle: { _, _ in
            signal.finish()
            for await _ in gate {}
            return .text("Stale")
        })
        await bridge.start()
        let poll = Task { try await bridge.cycle() }
        for await _ in entered {}
        await bridge.stop()
        release.finish()
        try await poll.value
        #expect(await rig.bot.offsets == before)
        #expect(await !rig.bot.texts.contains("Stale"))
    }

    @Test(.timeLimit(.minutes(1)))
    func releaseSenderRetainsTheLastDurableOutboxOnWriteFailure() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        try await paired.cycle()
        await paired.stop()
        let file = rig.root.appendingPathComponent("telegram.json")
        let backup = rig.root.appendingPathComponent("before.json")
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let polling = Mutex(false)
        await rig.bot.before("getUpdates") {
            polling.withLock { $0 = true }
            for await _ in gate {}
        }
        let bridge = rig.bridge(automatic: true)
        await bridge.start()
        try #require(await eventually { polling.withLock { $0 } })
        await rig.bot.before("sendMessage") {
            try FileManager.default.moveItem(at: file, to: backup)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        }
        await bridge.notifyDecision("Pending receipt")
        try #require(await eventually { await rig.bot.texts.contains("Pending receipt") })
        try #require(await eventually { await !bridge.isSending })
        await bridge.stop()
        let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: backup))
        #expect(state.outbox.contains { $0.text == "Pending receipt" })
    }

    @Test(.timeLimit(.minutes(1)))
    func earlySessionSelectionWaitsForDelivery() async throws {
        try await withHarness { host in
            let id = try await host.start(mode: .bypass)
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let rig = try Rig()
            let paired = try await rig.pair()
            try await paired.cycle()
            await paired.stop()
            let (post, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let engine = host.engine
            let bridge = rig.bridge(automatic: true, handle: { command, reply in
                _ = await rig.bot.handle(command, reply: reply)
                return await engine.handleTelegram(command, reply: reply)
            }, send: { request in
                if request.url?.lastPathComponent == "getUpdates" { try await Task.sleep(for: .milliseconds(5)) }
                let result = try await rig.bot.send(request)
                if request.url?.lastPathComponent == "sendMessage" { for await _ in post {} }
                return result
            })
            await rig.bot.queue([update(4, message("Show my sessions", id: 76))])
            await bridge.start()
            try #require(await eventually { await rig.bot.texts.contains { $0.contains(id) } })
            await rig.bot.queue([update(5, message("Tell the first one to check the logs", id: 78))])
            try #require(await eventually { await rig.bot.offsets.last == 6 })
            #expect(await rig.bot.commands == [.chat("Show my sessions")])
            release.finish()
            #expect(await eventually { await rig.bot.preview?.contains("check the logs") == true })
            await bridge.stop()
            #expect(host.agents.agent(of: id)?.calls.sends.isEmpty == true)
        }
    }

    @Test(arguments: [true, false])
    func naturalFollowUpOnlyTargetsTheVerifiedList(verified: Bool) async throws {
        try await withHarness { host in
            let id = try await host.start(mode: .bypass)
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let rig = try Rig()
            let paired = try await rig.pair()
            await paired.stop()
            let engine = host.engine
            let bridge = rig.bridge(handle: { command, reply in await engine.handleTelegram(command, reply: reply) })
            await bridge.start()
            try await bridge.cycle()
            if !verified { await rig.bot.changeReceipt() }
            await rig.bot.queue([update(4, message("Show my sessions", id: 76))])
            try await bridge.cycle()
            try await bridge.cycle()
            #expect(await rig.bot.texts.contains { $0.contains(id) && $0.contains("Allow everything") })
            await rig.bot.queue([update(5, message("Tell the first one to check the logs", id: 78))])
            try await bridge.cycle()
            try await bridge.cycle()
            #expect(host.agents.agent(of: id)?.calls.sends.isEmpty == true)
            if verified {
                let button = try #require(await rig.bot.button)
                #expect(await rig.bot.preview?.contains("without further approval") == true)
                await rig.bot.queue([callback(6, button), callback(7, button)])
                try await bridge.cycle()
                #expect(host.agents.agent(of: id)?.calls.sends == ["check the logs"])
            } else {
                #expect(await rig.bot.button == nil)
            }
            await bridge.stop()
        }
    }

    enum EarlyResponse: CaseIterable {
        case confirm, accept, wrongEcho, wrongAnswer, expired, stop, revoke, pause, unlinked, stale
    }

    @Test(.timeLimit(.minutes(1)), arguments: EarlyResponse.allCases)
    func earlyResponseWaitsForVerifiedEcho(_ scenario: EarlyResponse) async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
            defer { host.cleanup() }
            let active = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let rig = try Rig()
            let paired = try await rig.pair()
            try await paired.cycle()
            await paired.stop()
            let (post, release) = AsyncStream<Void>.makeStream()
            let echoPending = Mutex(false)
            let proposal = scenario == .accept || scenario == .wrongAnswer
            let engine = host.engine
            let bridge = rig.bridge(automatic: true, handle: { command, reply in
                _ = await rig.bot.handle(command, reply: reply)
                return await engine.handleTelegram(command, reply: reply)
            }, send: { request in
                if request.url?.lastPathComponent == "getUpdates" { try await Task.sleep(for: .milliseconds(5)) }
                let result = try await rig.bot.send(request)
                if request.url?.lastPathComponent == "sendMessage" {
                    echoPending.withLock { $0 = true }
                    for await _ in post {}
                }
                return result
            })
            if proposal { service.http.enqueue(.reply(Responses.text("/remember Release on Fridays"))) }
            if scenario == .wrongEcho || scenario == .wrongAnswer { await rig.bot.changeReceipt() }
            let initial = proposal ? "Suggest a schedule" : "/remember Release on Fridays"
            await rig.bot.queue([update(4, message(initial, id: 76))])
            await bridge.start()
            defer { release.finish() }
            try #require(await eventually { echoPending.withLock { $0 } })
            if proposal {
                await rig.bot.queue([update(5, message("do it", id: 78))])
            } else {
                let button = try #require(await rig.bot.button)
                await rig.bot.queue([callback(5, button), callback(6, button)])
            }
            try #require(await eventually { await rig.bot.offsets.last == (proposal ? 6 : 7) })
            let journal = ManagerJournal(store: host.store)
            #expect(try journal.read().learned.isEmpty)
            #expect(await rig.bot.commands == [.chat(initial)])
            let control: TelegramCommand? = switch scenario {
            case .pause: .pause
            case .stop: .stop
            case .revoke: .revoke
            default: nil
            }
            if let control {
                await rig.bot.queue([update(7, message("/" + String(describing: control), id: 79))])
                try #require(await eventually { await rig.bot.commands.contains(control) })
            }
            if scenario == .expired { rig.now.withLock { $0.addTimeInterval(121) } }
            if scenario == .stale { _ = try await engine.manage(.limit(4), revision: active.revision) }
            if scenario == .unlinked { #expect(await bridge.setup(.unlink) == .disabled) }
            let count = await rig.bot.offsets.count
            release.finish()
            if scenario != .unlinked {
                try #require(await eventually { await rig.bot.offsets.count >= count + 5 })
            }
            await bridge.stop()
            #expect(try journal.read().learned == (scenario == .confirm ? ["Release on Fridays"] : []))
            if proposal {
                #expect(await rig.bot.commands.last == .chat("do it"))
                #expect(await (rig.bot.button != nil) == (scenario == .accept))
            } else {
                let decisions = await rig.bot.commands.filter { if case .confirm = $0 { return true }; return false }
                #expect(decisions.count == (scenario == .confirm || scenario == .stale ? 1 : 0))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func automaticDeliveryDuringABlockedPollUsesOneSender() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        try await paired.cycle()
        await paired.stop()
        let (poll, resumePoll) = AsyncStream<Void>.makeStream()
        let (post, resumePost) = AsyncStream<Void>.makeStream()
        defer { resumePost.finish(); resumePoll.finish() }
        let polling = Mutex(false)
        let posting = Mutex(false)
        await rig.bot.before("getUpdates") {
            await rig.bot.before("getUpdates") {
                polling.withLock { $0 = true }
                for await _ in poll {}
            }
        }
        let bridge = rig.bridge(automatic: true, handle: { command, reply in
            _ = await rig.bot.handle(command, reply: reply)
            return .deferred
        })
        await rig.bot.queue([update(4, message("Question"))])
        await bridge.start()
        try #require(await eventually { polling.withLock { $0 } })
        try #require(await eventually { await rig.bot.deferred != nil })
        let before = await rig.bot.texts
        let reply = try #require(await rig.bot.deferred)
        await rig.bot.before("sendMessage") {
            posting.withLock { $0 = true }
            for await _ in post {}
        }
        await reply("Completed answer")
        for _ in 0..<200 where !posting.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(posting.withLock { $0 })
        await bridge.notifyDecision("Urgent")
        try await Task.sleep(for: .milliseconds(20))
        #expect(await !rig.bot.texts.contains("Urgent"))
        resumePost.finish()
        for _ in 0..<200 {
            if await rig.bot.texts.contains("Urgent") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await rig.bot.texts == before + ["Completed answer", "Urgent"])
        await bridge.stop()
    }

    @Test func immediateCompletionBeforeClaimClearsQueuesOnlyOneReply() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        try await paired.cycle()
        await paired.stop()
        let before = await rig.bot.texts
        let bridge = rig.bridge(handle: { _, reply in
            await reply("Immediate answer")
            return .deferred
        })
        await bridge.start()
        await rig.bot.queue([update(4, message("Question"))])
        for _ in 0..<3 { try await bridge.cycle() }
        #expect(await rig.bot.texts == before + ["Immediate answer"])
        let file = rig.root.appendingPathComponent("telegram.json")
        let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
        #expect(state.uncertain == nil && state.outbox.isEmpty)
    }

    @Test(arguments: [-1, 0])
    func nonpositiveRetryUsesFallback(seconds: Int) async throws {
        let api = try TelegramAPI(fakeToken, send: { _ in
            Data("{\"ok\":false,\"parameters\":{\"retry_after\":\(seconds)}}".utf8)
        })
        do {
            _ = try await api.verify()
            Issue.record("Expected rate limit")
        } catch TelegramError.retry(let delay) { #expect(delay == 15) }
    }

    @Test func verificationTrimsPastedWhitespaceAndChecksTheFullBotIDBeforeChallenge() async throws {
        let rig = try Rig()
        let bridge = rig.bridge(send: BotProtocol.getMe("success"))
        guard case .challenge(let bot, let code) = await bridge.setup(.begin(" \t\(fakeToken)\r\n")) else {
            Issue.record("Expected a challenge for the verified bot")
            return
        }
        #expect(bot == botID && !code.isEmpty)
        #expect(rig.keys.calls.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.root.path).isEmpty)
    }

    @Test func aMalformedPasteNeverLeavesTheStudio() async throws {
        let rig = try Rig()
        let bridge = rig.bridge(send: { _ in
            Issue.record("Invalid paste reached the transport")
            throw TelegramError.invalid
        })
        for value in [" \n", "Bot: \(fakeToken)", "\(fakeToken) extra", "\(fakeToken)\n\(fakeToken)",
                      fakeToken.replacingOccurrences(of: ":", with: ": "), "\(fakeToken)/getMe"] {
            guard case .failed(let reason) = await bridge.setup(.begin(value)) else { throw TelegramError.invalid }
            #expect(reason.contains("Paste") && reason.contains("BotFather"))
            #expect(!reason.contains(fakeToken) && !reason.contains("Keychain"))
        }
        #expect(await bridge.setup(.status) == .disabled)
        #expect(rig.keys.calls.isEmpty)
    }

    @Test func verificationExplainsFailuresWithoutExposingTheTokenOrTheResponse() async throws {
        let rig = try Rig()
        for (fixture, outcome) in [
            ("401", "rejected"), ("404", "rejected"), ("refused", "rejected"),
            ("429", "29 seconds"), ("limited", "rate limit"), ("offline", "connection"),
            ("briefLimit", "one second"), ("408", "connection"), ("400", "reply"), ("407", "reply"),
            ("503", "connection"), ("wrongBot", "identity"), ("notBot", "identity"),
            ("broken", "reply"), ("missing", "reply"), ("nonHTTP", "reply")
        ] {
            let bridge = rig.bridge(send: BotProtocol.getMe(fixture))
            guard case .failed(let reason) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
            #expect(reason.contains(outcome), "Fixture \(fixture)")
            #expect(!reason.contains(fakeToken) && !reason.contains("api.telegram.org") && !reason.contains("Keychain"))
            #expect(await bridge.setup(.status) == .disabled)
        }
        #expect(rig.keys.calls.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.root.path).isEmpty)
    }

    @Test func aFailedVerificationCanRetryWithoutResettingSetup() async throws {
        let rig = try Rig()
        let bridge = rig.bridge()
        await rig.bot.setOffline(true)
        guard case .failed(let reason) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
        #expect(reason.contains("connection") && !reason.contains("Keychain"))
        await rig.bot.setOffline(false)
        guard case .challenge = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
        #expect(rig.keys.calls.isEmpty)
    }

    @Test func pairingIdentifiesMessageCheckKeychainAndStudioStorageFailures() async throws {
        let rig = try Rig()
        let bridge = rig.bridge()
        guard case .challenge(_, let code) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
        await rig.bot.setOffline(true)
        guard case .failed(let check) = await bridge.setup(.check) else { throw TelegramError.invalid }
        #expect(check.contains("message") && !check.contains("Keychain"))
        await rig.bot.setOffline(false)
        await rig.bot.queue([update(1, message(code))])
        guard case .matched(_, _, _, _, let revision) = await bridge.setup(.check) else { throw TelegramError.invalid }
        await rig.bot.setOffline(true)
        guard case .failed(let poll) = await bridge.setup(.confirm(revision)) else { throw TelegramError.invalid }
        #expect(poll.contains("message") && !poll.contains("Keychain"))
        #expect(rig.keys.calls.isEmpty)
        await rig.bot.setOffline(false)
        rig.keys.addStatus = errSecInteractionNotAllowed
        guard case .failed(let store) = await bridge.setup(.confirm(revision)) else { throw TelegramError.invalid }
        #expect(store.contains("Keychain") && !store.contains("connection"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.root.path).isEmpty)
        rig.keys.addStatus = errSecSuccess
        try FileManager.default.createDirectory(at: rig.root.appendingPathComponent("telegram.json"), withIntermediateDirectories: false)
        guard case .failed(let save) = await bridge.setup(.confirm(revision)) else { throw TelegramError.invalid }
        #expect(save.contains("storage") && !save.contains("connection"))
        for reason in [check, poll, store, save] {
            #expect(!reason.contains(fakeToken) && !reason.contains(rig.root.path))
        }
        guard case .matched = await bridge.setup(.status) else { throw TelegramError.invalid }
    }

    enum OfferDelivery: CaseIterable {
        case verified, beforeOffer, wrongEcho, interveningCommand, otherNotification, restarted, pairedAgain, delayedReply, localFallback
    }

    @Test(.timeLimit(.minutes(1)), arguments: OfferDelivery.allCases)
    func onlyThePairedChatCanReviewTheMostRecentVerifiedOffer(delivery: OfferDelivery) async throws {
        try await withService { service in
            let host = try EngineHarness(supervisor: service.service, sharedStore: service.store)
            defer { host.cleanup() }
            _ = try await host.engine.manage(.enable, revision: ManagerState().revision)
            let rig = try Rig()
            let paired = try await rig.pair()
            await paired.stop()
            let engine = host.engine
            let handle: TelegramBridge.Handle = { command, reply in
                await engine.handleTelegram(command, reply: reply)
            }
            let bridge = rig.bridge(handle: handle)
            await bridge.start()
            let proposal = "Here is an idea.\n/remember Release on Fridays"
            service.http.enqueue(.reply(Responses.text(proposal)))
            await rig.bot.queue([update(4, message("Suggest a schedule", id: 76))])
            try await bridge.cycle()
            await service.service.waitForRuns()
            let file = rig.root.appendingPathComponent("telegram.json")
            try #require(await eventually {
                let state = try? JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
                return state?.outbox.contains { $0.text == proposal } == true
            })
            if delivery != .delayedReply {
                for _ in 0..<2 {
                    let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
                    if delivery == .wrongEcho, state.outbox.first?.text == proposal { await rig.bot.changeReceipt() }
                    try await bridge.cycle()
                }
                #expect(await rig.bot.texts.contains(proposal))
                #expect(await !rig.bot.texts.contains("Sent to Alfred."))
            }
            if delivery == .localFallback {
                await engine.setManagerNotifier { _ in }
                #expect(try await host.telegramText(.chat("do it")).contains("fresh"))
            }
            if delivery == .verified {
                let unrelated = ",\"reply_to_message\":" + message("Different question", from: botID, bot: true, id: 33)
                await rig.bot.queue([update(5, message("do it", extra: unrelated, id: 78))])
                try await bridge.cycle()
                try await bridge.cycle()
                #expect(await rig.bot.button == nil)
            }
            if delivery == .interveningCommand {
                await rig.bot.queue([update(5, message("/status", id: 78))])
                try await bridge.cycle()
            }
            if delivery == .otherNotification { await bridge.notifyDecision("Review a different request") }
            if delivery == .restarted {
                await bridge.stop()
                await bridge.start()
            }
            if delivery == .pairedAgain {
                #expect(await bridge.setup(.unlink) == .disabled)
                guard case .challenge(_, let code) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
                await rig.bot.queue([update(5, message(code))])
                guard case .matched(_, _, _, _, let revision) = await bridge.setup(.check) else { throw TelegramError.invalid }
                _ = await bridge.setup(.confirm(revision))
                rig.now.withLock { $0.addTimeInterval(1) }
            }
            if delivery == .delayedReply { await rig.bot.limit() }
            let messageID = delivery == .beforeOffer ? 75 : 79
            await rig.bot.queue([update(6, message("do it", date: 1_800_000_011, id: messageID))])
            try await bridge.cycle()
            if delivery == .delayedReply { rig.now.withLock { $0.addTimeInterval(31) } }
            for _ in 0..<4 { try await bridge.cycle() }
            let journal = ManagerJournal(store: host.store)
            #expect(try journal.read().learned.isEmpty)
            #expect(service.http.requests.count == 1)
            if delivery == .verified {
                let button = try #require(await rig.bot.button)
                #expect(await rig.bot.preview?.contains("Release on Fridays") == true)
                await rig.bot.queue([callback(7, button), callback(8, button)])
                try await bridge.cycle()
                #expect(try journal.read().learned == ["Release on Fridays"])
            } else {
                #expect(await rig.bot.button == nil)
                #expect(await rig.bot.texts.contains(where: { $0.contains("fresh") }))
            }
        }
    }

    @Test func httpsAcceptsOnlyBoundedSuccessAndRateLimits() async throws {
        let config = URLSessionExchanger.makeConfiguration()
        config.protocolClasses = [BotProtocol.self]
        let send = TelegramHTTPS.sender(configuration: config)
        func request(_ path: String) -> URLRequest {
            URLRequest(url: URL(string: "https://fixture.invalid/\(path)")!)
        }
        #expect(try await send(request("ok")) == Data(#"{"ok":true}"#.utf8))
        for path in ["307", "large", "429?malformed"] {
            await #expect(throws: TelegramError.self) { _ = try await send(request(path)) }
        }
        do {
            _ = try await send(request("429"))
            Issue.record("Expected rate limiting")
        } catch TelegramError.retry(let seconds) {
            #expect(seconds == 29)
        }
    }

    @Test func disabledAndUnreadableStateDoNotStartTheTransport() async throws {
        let rig = try Rig()
        let bridge = TelegramBridge(directory: rig.root, studio: "Studio", keychain: rig.keys, emergency: { _ in .off },
                                    handle: { _, _ in .text("Disabled") })
        await bridge.start()
        await bridge.notifyDecision("No pairing")
        #expect(await bridge.setup(.status) == .disabled)
        // Use the fake peer even when the file is deliberately unreadable.
        let offline = rig.bridge()
        try Data("invalid".utf8).write(to: rig.root.appendingPathComponent("telegram.json"))
        await offline.start()
        await offline.start()
        #expect(await offline.setup(.status) == .failed("Cannot read Telegram state. Unlink and pair again."))
        #expect(rig.keys.calls.isEmpty)
        rig.keys.deleteStatus = errSecInteractionNotAllowed
        #expect(await offline.setup(.unlink) == .failed("Unlink incomplete. Revoke the bot token and try Unlink again."))
        rig.keys.deleteStatus = errSecItemNotFound
        #expect(await offline.setup(.unlink) == .disabled)
    }

    @Test func theProductionClockExpiresDecisionAlertsEvenWithALockedKeychain() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await paired.stop()
        // The fake Keychain always fails before a URLRequest can be constructed.
        rig.keys.copyResult = (errSecInteractionNotAllowed, nil)
        let bridge = TelegramBridge(directory: rig.root, studio: "Studio", keychain: rig.keys, emergency: { _ in .off },
                                    handle: { _, _ in .text("Disabled") })
        let earliest = Date().addingTimeInterval(900)
        await bridge.start()
        await bridge.notifyDecision("Decision")
        await bridge.stop()
        let url = rig.root.appendingPathComponent("telegram.json")
        let saved = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        let deadline = try #require(saved.outbox.last?.expires)
        #expect((earliest...Date().addingTimeInterval(900)).contains(deadline))
        #expect(saved.lastPoll == nil)
    }

    @Test func restoringAnOlderSnapshotRescreensBothDirectionsBeforeReplay() async throws {
        let rig = try Rig()
        let url = rig.root.appendingPathComponent("telegram.json")
        var state = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 3)
        state.inbox = [
            .init(update: 1, date: epoch, command: .chat("password='fixture'"), expires: epoch.addingTimeInterval(900)),
            .init(update: 2, date: epoch, command: .status, expires: epoch.addingTimeInterval(900)),
        ]
        let final = TelegramJournal.Delivery(text: "https://example.com/%68ooks/fixture", action: "unsafe", expires: epoch.addingTimeInterval(120))
        state.outbox = [.init(text: "first part", followUps: [final]), .init(text: "Safe notice")]
        try state.write(to: url)
        let bridge = rig.bridge()
        await bridge.start()
        for _ in 0..<4 { try await bridge.cycle() }
        #expect(await rig.bot.texts == ["Safe notice", "Content withheld. Review it in Octopod.", "Done"])
        #expect(await rig.bot.button == nil)
        #expect(await rig.bot.commands == [.status])
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("fixture"))
    }

    @Test func quietHoursAllowDecisionsAndNeverSendAnExpiredCard() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        try await bridge.cycle()
        rig.now.withLock { $0.addTimeInterval(14 * 3600) }
        await bridge.notify("Routine")
        await bridge.notify("Routine")
        await bridge.notifyDecision("Decision")
        await rig.bot.queue([update(4, message("/resume", date: 1_800_050_410))])
        try await bridge.cycle()
        #expect(await rig.bot.texts.last == "Decision")
        rig.now.withLock { $0.addTimeInterval(120) }
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.button == nil)
        #expect(await rig.bot.texts.last == "Decision")
        rig.now.withLock { $0.addTimeInterval(9 * 3600) }
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.texts.filter { $0 == "Routine" }.count == 1)
    }

    @Test func fullOutboxEvictsRoutineNoticesFirstAndBoundsInvalidReplies() throws {
        var state = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        state.outbox = (0..<256).map { .init(text: "reply \($0)", routine: $0 == 200) }
        state.enqueue(.text("Direct"), studio: "Studio", now: epoch)
        #expect(state.outbox.first?.text == "reply 0" && !state.outbox.contains(where: \.routine))
        let bad = try JSONDecoder().decode(TelegramUpdate.self, from: Data(update(1, message("password=abc")).utf8))
        var posting: TelegramJournal.Posting?
        _ = state.receive([bad], now: epoch, posting: &posting)
        #expect(state.outbox.first?.text == "reply 1" && state.outbox.count == 256)
        state.enqueue(.preview(summary: "Action", action: "request"), studio: String(repeating: "📍", count: 1990), now: epoch)
        #expect(state.outbox.last?.text.hasPrefix("Content withheld") == true)
    }

    @Test func pendingSetupRequiresAnUnchangedRoundTripAndUnexpiredRevision() async throws {
        let rig = try Rig()
        let bridge = rig.bridge()
        await rig.bot.before("getMe") { await bridge.stop() }
        #expect(await bridge.setup(.begin(fakeToken)) == .disabled)
        guard case .challenge(_, let code) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
        await rig.bot.queue([update(1, message(code))])
        await rig.bot.changeReceipt()
        #expect(await bridge.setup(.check) == .challenge(bot: botID, code: code))
        await rig.bot.queue([update(2, message(code))])
        guard case .matched(_, _, _, _, let revision) = await bridge.setup(.check) else { throw TelegramError.invalid }
        await rig.bot.queue([update(Int.max, message("old"))])
        guard case .failed = await bridge.setup(.confirm(revision)) else { throw TelegramError.invalid }
        await rig.bot.before("getUpdates") { rig.now.withLock { $0.addTimeInterval(300) } }
        #expect(await bridge.setup(.confirm(revision)) == .failed("Challenge expired. Start again."))
        #expect(rig.keys.calls.isEmpty)
    }

    @Test func changedDeliveryCannotActivateItsButton() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        try await bridge.cycle()
        await rig.bot.changeReceipt()
        try await bridge.cycle()
        let unusable = try #require(await rig.bot.button)
        await rig.bot.queue([callback(5, unusable)])
        try await bridge.cycle()
        #expect(await rig.bot.commands == [.resume])
        rig.now.withLock { $0.addTimeInterval(15) }
        try await bridge.cycle()
        let retry = try #require(await rig.bot.button)
        #expect(retry != unusable)
        await rig.bot.queue([callback(6, retry)])
        try await bridge.cycle()
        #expect(await rig.bot.commands == [.resume, .confirm("resume-revision-42")])
    }

    @Test func repeatedEchoMismatchesCannotBlockEmergencyRepliesAcrossRestarts() async throws {
        let rig = try Rig()
        let first = try await rig.pair()
        await rig.bot.queue([update(4, message("/status"))])
        try await first.cycle()
        await rig.bot.changeReceipt()
        await rig.bot.queue([update(5, message("/stop"))])
        try await first.cycle()
        await first.stop()

        let retry = rig.bridge()
        await retry.start()
        // The outstanding reply has no expiry. Its delay must not hold up the stop acknowledgement.
        try await retry.cycle()
        #expect(await rig.bot.texts.last == "Manager stopped or already off.")
        rig.now.withLock { $0.addTimeInterval(15) }
        await rig.bot.changeReceipt()
        await rig.bot.queue([update(6, message("/revoke"))])
        try await retry.cycle()
        await retry.stop()

        let restored = rig.bridge()
        await restored.start()
        rig.now.withLock { $0.addTimeInterval(15) }
        for _ in 0..<3 { try await restored.cycle() }
        #expect(await rig.bot.commands == [.status, .stop, .revoke])
        #expect(await rig.bot.texts.suffix(4) == [
            "Done", "Manager stopped or already off.", "Done", "Standing grants revoked. Manager mode was stopped when checked afterward.",
        ])
        let url = rig.root.appendingPathComponent("telegram.json")
        let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(state.outbox.isEmpty && state.retryAfter == nil)
    }

    @Test func twoMismatchedPreviewReceiptsDiscardBothButtonsAndAllowTheNextReply() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        try await bridge.cycle()
        await rig.bot.changeReceipt()
        try await bridge.cycle()
        let first = try #require(await rig.bot.button)
        rig.now.withLock { $0.addTimeInterval(15) }
        await rig.bot.changeReceipt()
        await rig.bot.queue([update(5, message("/pending"))])
        try await bridge.cycle()
        let second = try #require(await rig.bot.button)
        #expect(first != second)
        await rig.bot.queue([callback(6, first), callback(7, second)])
        try await bridge.cycle()
        #expect(await rig.bot.texts.last == "Done")
        #expect(await rig.bot.commands == [.resume, .pending])
        let url = rig.root.appendingPathComponent("telegram.json")
        let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(state.cards.isEmpty && state.outbox.allSatisfy { $0.action == nil })
    }

    @Test(arguments: ["getMe", "getUpdates", "sendMessage", "failedSend"])
    func unlinkDuringARequestCannotRestoreTheJournal(method: String) async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        await rig.bot.before(method == "failedSend" ? "sendMessage" : method) {
            #expect(await bridge.setup(.unlink) == .disabled)
            if method == "failedSend" { throw TelegramError.invalid }
        }
        try await bridge.cycle()
        #expect(await rig.bot.commands.isEmpty)
        #expect(await bridge.setup(.status) == .disabled)
        #expect(!FileManager.default.fileExists(atPath: rig.root.appendingPathComponent("telegram.json").path))
    }

    @Test(.timeLimit(.minutes(1)))
    func automaticPollingRecoversFromRetryThenStops() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await paired.stop()
        let automatic = rig.bridge(automatic: true)
        let (events, signal) = AsyncStream<Void>.makeStream()
        await rig.bot.before("getMe") { throw TelegramError.retry(1) }
        await rig.bot.before("getUpdates") {
            await rig.bot.before("getMe") {
                await automatic.stop()
                signal.finish()
            }
        }
        await automatic.start()
        for await _ in events {}
        #expect(await rig.bot.offsets.last == 4)
        #expect(await automatic.setup(.status) == .disabled)
    }

    @Test func aWeekOfflineKeepsOneBriefingAndRequiresFreshInstructionsAcrossRestarts() async throws {
        let rig = try Rig()
        let service = try ServiceHarness()
        defer { service.cleanup() }
        try ManagerJournal(store: service.store).edit(expected: nil, event: "enable", at: epoch) { $0.mode = .active }

        var bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume")), update(800, message("/pending"))])
        for _ in 0..<3 { try await bridge.cycle() }
        let expired = try #require(await rig.bot.button)
        await bridge.notifyDecision("Review an old decision")
        await rig.bot.setOffline(true)
        let url = rig.root.appendingPathComponent("telegram.json")
        var newest = ""
        for slot in 1...14 {
            let now = epoch.addingTimeInterval(Double(slot * 43200 + 10))
            rig.now.withLock { $0 = now }
            service.clock.advance(by: now.timeIntervalSince(service.clock.now))
            let notices = try await service.service.managerNotices()
            #expect(notices.count == 1)
            newest = try #require(notices.first)
            #expect(newest.hasPrefix(slot.isMultiple(of: 2) ? "Morning briefing" : "Evening briefing"))
            #expect(try await service.service.managerNotices().isEmpty)
            await bridge.notify(newest)
            do {
                try await bridge.cycle()
                Issue.record("The simulated network is down")
            } catch URLError.notConnectedToInternet {}
            await bridge.stop()
            let saved = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
            #expect(saved.offset == 801 && saved.outbox.map(\.text) == [newest])
            bridge = rig.bridge()
            await bridge.start()
        }

        let recovery = 1_800_604_810
        await rig.bot.setOffline(false)
        // After a quiet week the new sequence can reuse even an accepted ID.
        await rig.bot.queue([
            update(4, message("/stop")), update(4, message("/stop")),
            callback(5, expired), update(6, message("/resume", date: recovery - 10)),
        ])
        try await bridge.cycle()
        #expect(await rig.bot.offsets.last == 0)
        #expect(await rig.bot.commands == [.resume, .pending, .stop])
        await bridge.stop()
        let restored = rig.bridge()
        await restored.start()
        rig.now.withLock { $0.addTimeInterval(10) }
        // The second page has another recent command from before recovery.
        await rig.bot.queue([
            update(3, message("/status", date: recovery + 1)), update(7, message("queue this", date: recovery - 1)),
            update(8, message("/pending", date: recovery + 1)), update(9, message("/revoke")),
            update(10, message("/stop")), update(10, message("/stop")),
        ])
        try await restored.cycle()
        #expect(await rig.bot.offsets.last == 7)
        await rig.bot.queue([update(8, message("/pending", date: recovery + 1)), callback(11, expired)])
        for _ in 0..<12 { try await restored.cycle() }
        #expect(await rig.bot.offsets.last == 12)
        #expect(await rig.bot.commands == [.resume, .pending, .stop, .stop, .revoke, .pending])
        let texts = await rig.bot.texts
        #expect(texts.filter { $0.contains("briefing") } == [newest])
        #expect(texts.filter { $0.contains("may have missed") }.count == 1)
        #expect(!texts.contains("Review an old decision"))
        let state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(state.cards.isEmpty && state.outbox.isEmpty && state.inbox.isEmpty && state.uncertain == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aWeekOldApprovalCannotAnswerARealPendingDecision() async throws {
        try await withHarness { host in
            let rig = try Rig()
            let paired = try await rig.pair()
            await paired.stop()
            let (answer, row) = try await pendingRequest(host)
            let engine = host.engine
            let handle: TelegramBridge.Handle = { command, reply in
                await engine.handleTelegram(command, reply: reply)
            }
            let first = rig.bridge(handle: handle)
            await first.start()
            await rig.bot.queue([update(700, message("/approve \(row.id)"))])
            try await first.cycle()
            try await first.cycle()
            let old = try #require(await rig.bot.button)
            #expect(await rig.bot.preview?.contains(row.detail) == true)
            await first.stop()
            host.clock.advance(by: 604800)
            rig.now.withLock { $0.addTimeInterval(604800) }
            let restored = rig.bridge(handle: handle)
            await restored.start()
            await rig.bot.queue([callback(1, old), callback(2, old)])
            try await restored.cycle()
            #expect(try host.store.decision(id: row.id)?.status == .pending)
            rig.now.withLock { $0.addTimeInterval(1) }
            await rig.bot.queue([update(3, message("/deny \(row.id)", date: 1_800_604_811))])
            for _ in 0..<4 { try await restored.cycle() }
            let fresh = try #require(await rig.bot.button)
            try #require(fresh != old)
            #expect(await rig.bot.preview?.contains("Deny") == true)
            await rig.bot.queue([callback(4, old), callback(5, fresh), callback(6, fresh)])
            try await restored.cycle()
            try #require(try host.store.decision(id: row.id)?.status == .denied)
            #expect(await answer.value.verdict == .deny)
        }
    }

    @Test func briefingReplacedDuringSendIsRetained() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        try await bridge.cycle()
        await bridge.notify("Morning briefing\nEarlier")
        await rig.bot.before("sendMessage") { await bridge.notify("Morning briefing\nNewer") }
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.texts.suffix(2) == ["Morning briefing\nEarlier", "Morning briefing\nNewer"])
    }

    @Test(arguments: [ManagerMode.active, .off, .paused, .stopped, nil], [false, true])
    func revokeReceiptKeepsTheModeCheckedAfterward(mode: ManagerMode?, recover: Bool) async throws {
        try await withHarness { host in
            let grants = GrantStore(store: host.store)
            let draft = try #require(GrantDraft(scope: .controlOwnSessions, projectPath: host.projectPath, durationSeconds: 3600))
            let grant = try grants.give(draft, id: UUID(), at: host.clock.now)
            let manager = ManagerJournal(store: host.store)
            try manager.edit(expected: nil, event: "Private details", at: host.clock.now) { $0.mode = mode ?? .active }
            if mode == nil { try host.store.rawDatabase.execute("UPDATE manager_state SET body='broken'") }

            let rig = try Rig()
            let engine = host.engine
            let apply: TelegramBridge.Emergency = { try await engine.applyTelegramEmergency($0) }
            let bridge = try await rig.pair(emergency: apply)
            let file = rig.root.appendingPathComponent("telegram.json")
            await rig.bot.queue([update(4, message("/revoke"))])
            if recover {
                try host.store.rawDatabase.execute("""
                    CREATE TRIGGER skip_revoke BEFORE UPDATE OF revoked_at ON supervisor_grants
                    BEGIN SELECT RAISE(IGNORE); END
                    """)
                await #expect(throws: ManagerIssue.grantsPending) { try await bridge.cycle() }
                await bridge.stop()
                let failed = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
                #expect(failed.inbox.map(\.command) == [.revoke] && failed.outbox.isEmpty)
                #expect(try grants.live(now: host.clock.now) == [grant])
                try host.store.rawDatabase.execute("DROP TRIGGER skip_revoke")
                #expect(try await TelegramBridge.recoverEmergencies(in: rig.root, apply: apply) == .ready)
            } else {
                try await bridge.cycle()
                await bridge.stop()
            }

            let expected = "Standing grants revoked. Manager mode was \(mode?.rawValue ?? "unavailable") when checked afterward."
            let saved = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: file))
            #expect(saved.inbox.isEmpty)
            #expect(saved.outbox.map(\.text) == [expected])
            #expect(try grants.live(now: host.clock.now).isEmpty)

            // A later mode change must not rewrite a queued receipt.
            if let mode {
                #expect(try manager.read().mode == mode)
                try manager.edit(expected: nil, event: "Later change", at: host.clock.now) {
                    $0.mode = mode == .active ? .paused : .active
                }
            }
            let restored = rig.bridge(emergency: apply)
            await restored.start()
            try await restored.cycle()
            #expect(await rig.bot.texts.last == expected)
            #expect(await rig.bot.commands.isEmpty)
        }
    }

    @Test func anUnreadableManagerJournalAllowsRevokeButCannotVerifyASafetyStop() async throws {
        try await withHarness { host in
            let grants = GrantStore(store: host.store)
            let draft = try #require(GrantDraft(scope: .controlOwnSessions, projectPath: host.projectPath, durationSeconds: 3600))
            _ = try grants.give(draft, id: UUID(), at: host.clock.now)
            try host.store.rawDatabase.execute("INSERT INTO manager_state VALUES(1, 'broken')")
            #expect(try await host.telegramText(.revoke) == "Standing grants revoked. Manager mode was unavailable when checked afterward.")
            #expect(try grants.live(now: host.clock.now).isEmpty)

            let rig = try Rig()
            let engine = host.engine
            try Data("damaged".utf8).write(to: rig.root.appendingPathComponent("telegram.json"))
            await #expect(throws: DecodingError.self) {
                try await TelegramBridge.recoverEmergencies(in: rig.root) { try await engine.applyTelegramEmergency($0) }
            }
        }
    }

    @Test func startupEmergencyRecoveryIsIdempotent() async throws {
        let rig = try Rig()
        let applied = Mutex<[TelegramCommand]>([])
        let apply: TelegramBridge.Emergency = { command in
            applied.withLock { $0.append(command) }
            return .stopped
        }
        #expect(try await TelegramBridge.recoverEmergencies(in: rig.root, apply: apply) == .ready)
        let paired = try await rig.pair()
        await paired.stop()
        let failing = rig.bridge(emergency: { _ in throw TelegramError.invalid })
        await failing.start()
        await rig.bot.queue([update(4, message("/revoke")), update(5, message("/stop"))])
        await #expect(throws: TelegramError.self) { try await failing.cycle() }
        await failing.stop()
        #expect(try await TelegramBridge.recoverEmergencies(in: rig.root, apply: apply) == .stopped)
        #expect(try await TelegramBridge.recoverEmergencies(in: rig.root, apply: apply) == .ready)
        #expect(applied.withLock { $0 } == [.stop, .revoke])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func unlinkDuringDispatchCannotWriteBackToTheOldPairing(emergency: Bool) async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        try await paired.cycle()
        try await paired.cycle()
        let handle = try #require(await rig.bot.button)
        await paired.stop()
        if emergency {
            let failing = rig.bridge(emergency: { _ in throw TelegramError.invalid })
            await failing.start()
            await rig.bot.queue([update(5, message("/stop"))])
            await #expect(throws: TelegramError.self) { try await failing.cycle() }
            await failing.stop()
        } else {
            await rig.bot.queue([callback(5, handle)])
        }
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let bridge = rig.bridge(emergency: { _ in
            signal.finish()
            for await _ in gate {}
            return .stopped
        }, handle: { _, _ in
            signal.finish()
            for await _ in gate {}
            return .text("Stale")
        })
        await bridge.start()
        let task = Task { try await bridge.cycle() }
        for await _ in entered {}
        #expect(await bridge.setup(.unlink) == .disabled)
        release.finish()
        try await task.value
        #expect(!FileManager.default.fileExists(atPath: rig.root.appendingPathComponent("telegram.json").path))
    }

    @Test func aCallbackNeedsTheExactPrivatePreviewAndOneUseHandle() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(3, message("old")), update(4, message("/resume"))])
        try await bridge.cycle()
        try await bridge.cycle()
        let handle = try #require(await rig.bot.button)
        let wrongSources = [
            message("Preview", from: botID, chat: 12, bot: true),
            message("Preview", from: botID, kind: "group", bot: true),
            message("Preview", from: botID),
            message("Preview", from: 6, bot: true),
            message("Preview", from: botID, bot: true, extra: ",\"edit_date\":1"),
            message("Preview", from: botID, bot: true, extra: ",\"forward_origin\":{}"),
            message("Changed preview", from: botID, bot: true),
        ]
        await rig.bot.queue(wrongSources.enumerated().map { callback(5 + $0.offset, handle, source: $0.element) })
        try await bridge.cycle()
        #expect(await rig.bot.commands == [.resume])
        await rig.bot.queue([callback(20, handle), callback(20, handle), callback(21, handle)])
        try await bridge.cycle()
        #expect(await rig.bot.commands == [.resume, .confirm("resume-revision-42")])
    }

    @Test func untrustedTextAndPartialPreviewsCannotReachTheOwnerOrTheHandler() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        let secrets = [
            "https://example.com/?%74oken=fixture", "https://example.com/%68ooks/abc", "https://example.com/%xx",
            "file:///private/project", "/users/example/notes", "~/.ssh/config",
            "password='fixture'", "--token fixture", "ghp_0123456789", "sk_test_example1234",
        ]
        await rig.bot.queue(secrets.enumerated().map { update(4 + $0.offset, message($0.element)) } + [
            update(50, message("yes", extra: ",\"reply_to_message\":{}")),
            update(51, message("quoted instruction", extra: ",\"external_reply\":{}")),
            update(52, message("/resume", extra: ",\"via_bot\":{\"id\":2,\"is_bot\":true}")),
        ])
        try await bridge.cycle()
        #expect(await rig.bot.commands.isEmpty)
        let disk = try String(contentsOf: rig.root.appendingPathComponent("telegram.json"), encoding: .utf8)
        #expect(!disk.contains("fixture"))
        var state = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        for secret in secrets + [" \n  ", " \t", ""] {
            state.enqueue(.preview(summary: secret, action: "unsafe"), studio: "Studio", now: epoch)
        }
        state.enqueue(.preview(summary: "Action", action: " "), studio: "Studio", now: epoch)
        state.enqueue(.preview(summary: "Action", action: "unsafe"), studio: "Studio\nFake header", now: epoch)
        state.enqueue(.preview(summary: "Action", action: "unsafe"), studio: "/Users/example", now: epoch)
        #expect(state.outbox.allSatisfy { $0.text.hasPrefix("Content withheld") && $0.action == nil })
        let line = String(repeating: "📍", count: 1889) + "!"
        #expect(TelegramJournal.previewParts("Hi\nthere\n" + line) == ["Hi\nthere", line])
        #expect(TelegramJournal.previewParts(line + "\n   ") == nil)
    }

    @Test func longPreviewSurvivesRestartAndRetryBeforeTheOnlyConfirmation() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        try await paired.cycle() // Deliver the pairing greeting.
        await paired.stop()
        let lines = (1...3).map { "Task \($0) " + String(repeating: "pin 📍 ", count: 360) }
        let url = rig.root.appendingPathComponent("telegram.json")
        var state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        state.enqueue(.preview(summary: lines.joined(separator: "\n"), action: "ordered"),
                      studio: "Studio", now: epoch)
        try state.write(to: url)
        let first = rig.bridge()
        await first.start()
        try await first.cycle()
        #expect(await rig.bot.button == nil)
        await rig.bot.limit()
        try await first.cycle()
        let held = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(held.retryAfter == epoch.addingTimeInterval(40))
        #expect(held.outbox.first?.text.contains("Part 2/3") == true)
        #expect(await rig.bot.button == nil)
        #expect(held.cards.isEmpty)
        await first.stop()
        let retry = rig.bridge()
        await retry.start()
        rig.now.withLock { $0.addTimeInterval(31) }
        try await retry.cycle()
        #expect(await rig.bot.button == nil)
        try await retry.cycle()
        let sent = await rig.bot.texts.suffix(3)
        try #require(sent.count == lines.count)
        for (index, text) in sent.enumerated() {
            #expect(text.contains("Part \(index + 1)/3") && text.contains(lines[index]))
            #expect(text.utf16.count <= 4000)
        }
        let handle = try #require(await rig.bot.button)
        await rig.bot.queue([callback(4, handle), callback(5, handle)])
        try await retry.cycle()
        #expect(await rig.bot.commands == [.confirm("ordered")])
    }

    @Test func previewBoundariesPreserveEveryLineAndEmergencyDropsTheRemainingParts() throws {
        let line = String(repeating: "📍", count: 1889) + "!"
        let text = [line, line, "End"].joined(separator: "\n")
        #expect(TelegramJournal.previewParts(text) == [line, line, "End"])
        #expect(TelegramJournal.previewParts(line + "!") == nil)
        #expect(TelegramJournal.previewParts(String(repeating: line, count: 7)) == nil)
        var journal = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        journal.enqueue(.preview(summary: text, action: "ordered"), studio: "Studio", now: epoch)
        let first = try #require(journal.outbox.first)
        #expect(first.action == nil && first.followUps?.last?.action == "ordered")
        journal.invalidateConfirmations()
        #expect(journal.outbox.isEmpty)
    }

    @Test func aSensitiveLastPartOrTooManyPartsWithholdsTheEntireAction() {
        let line = String(repeating: "item ", count: 500) + "\n"
        var journal = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        for summary in [line + line + fakeToken, String(repeating: line, count: 7), line + line + "/Users/example"] {
            journal.enqueue(.preview(summary: summary, action: "denied"), studio: "Studio", now: epoch)
        }
        #expect(journal.outbox.count == 3)
        #expect(journal.outbox.allSatisfy { $0.text.hasPrefix("Content withheld") && $0.action == nil })
    }

    @Test func quarantineStopsManagementAndAllowsLocalUnlink() async throws {
        let rig = try Rig()
        let url = rig.root.appendingPathComponent("telegram.json")
        try Data("damaged".utf8).write(to: url)
        let recorded = Mutex<[TelegramCommand]>([])
        let result = try await TelegramBridge.recoverEmergencies(in: rig.root) { command in
            recorded.withLock { $0.append(command) }
            return .stopped
        }
        #expect(result == .quarantined)
        #expect(recorded.withLock { $0 } == [.stop])
        let bridge = rig.bridge()
        await bridge.start(recovery: result)
        let status = await bridge.setup(.status)
        guard case .failed(let reason) = status else { throw TelegramError.invalid }
        #expect(reason.contains("Unlink"))
        #expect(await bridge.setup(.begin(fakeToken)) == status)
        try await bridge.cycle()
        #expect(rig.keys.calls.isEmpty)
        #expect(await rig.bot.offsets.isEmpty)
        #expect(await bridge.setup(.unlink) == .disabled)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(rig.keys.calls.map(\.call) == ["delete"])
        #expect(await bridge.setup(.status) == .disabled)
    }

    @Test func durableStopsSurviveAnInterruptedDispatchAndLockedCredentials() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await paired.stop()
        let failing = rig.bridge(emergency: { _ in throw TelegramError.invalid })
        await failing.start()
        await rig.bot.queue([update(4, message("/status")), update(5, message("/stop")), update(6, message("/revoke"))])
        await #expect(throws: TelegramError.self) { try await failing.cycle() }
        await failing.stop()
        let url = rig.root.appendingPathComponent("telegram.json")
        var state = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(state.inbox.map(\.command) == [.stop, .revoke, .status])
        // The previous run also claimed an ordinary action. It cannot safely be retried.
        state.uncertain = 3
        try state.write(to: url)
        await #expect(throws: TelegramError.self) {
            _ = try await TelegramBridge.recoverEmergencies(in: rig.root) { _ in throw TelegramError.invalid }
        }
        rig.keys.copyResult = (errSecInteractionNotAllowed, nil)
        let retry = rig.bridge()
        await retry.start()
        await #expect(throws: TelegramError.self) { try await retry.cycle() }
        #expect(await rig.bot.commands == [.stop, .revoke])
        await retry.stop()
        rig.keys.copyResult = (errSecSuccess, Data(fakeToken.utf8))
        let restored = rig.bridge()
        await restored.start()
        try await restored.cycle()
        #expect(await rig.bot.commands == [.stop, .revoke, .status])
        let after = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(after.inbox.isEmpty && after.uncertain == nil)
        #expect(after.outbox.contains { $0.text.contains("interrupted") })
    }

    @Test(.timeLimit(.minutes(1)))
    func longOrdinaryWorkCannotBlockEmergencyPolling() async throws {
        let rig = try Rig()
        let paired = try await rig.pair()
        await paired.stop()
        let (events, signal) = AsyncStream<TelegramCommand>.makeStream()
        var iterator = events.makeAsyncIterator()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let bridge = rig.bridge(handle: { command, _ in
            signal.yield(command)
            if command == .chat("slow") { for await _ in gate {} }
            return .text("Done")
        })
        await bridge.start()
        await rig.bot.queue([update(4, message("slow")), update(5, message("/status"))])
        try await bridge.cycle(waitForOrdinary: false)
        #expect(await iterator.next() == .chat("slow"))
        await rig.bot.queue([update(6, message("/stop"))])
        try await bridge.cycle(waitForOrdinary: false)
        #expect(await rig.bot.commands == [.stop])
        let url = rig.root.appendingPathComponent("telegram.json")
        let during = try JSONDecoder().decode(TelegramJournal.self, from: Data(contentsOf: url))
        #expect(during.uncertain == 4 && during.inbox.map(\.command) == [.status])
        release.finish()
        #expect(await iterator.next() == .status)
        await bridge.stop()
    }

    @Test func exactOwnerAndDurableOffset() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([
            update(4, message("/resume", from: 4)), update(5, message("/resume", chat: 5)),
            update(6, message("/resume", bot: true)), update(7, message("/resume", kind: "group")),
            update(8, message("/resume", extra: ",\"forward_origin\":{}")),
            update(9, message("/resume"), field: "edited_message"),
            update(10, message("/resume"), field: "channel_post"), update(11, message("/status")),
            update(12, message("/pending")), update(13, message("/stop")), update(14, message("/revoke")),
            update(15, message("/pause")), update(16, message("yes")),
            update(17, message("/updates casks")), update(18, message("/assign example")),
        ])
        try await bridge.cycle()
        let expected: [TelegramCommand] = [.stop, .revoke, .pause, .status, .pending, .chat("yes"), .chat("/updates casks"), .chat("/assign example")]
        #expect(await rig.bot.commands == expected)
        await bridge.stop()
        let restored = rig.bridge()
        await restored.start()
        await rig.bot.queue([update(11, message("/status"))])
        try await restored.cycle()
        #expect(await rig.bot.commands == expected)
        #expect(await rig.bot.offsets == [-1, -1, -1, 4, 19])
        #expect(await restored.setup(.unlink) == .disabled)
        try await restored.cycle()
        #expect(rig.keys.calls.last?.call == "delete")
    }

    @Test func confirmationSurvivesRestartButCannotReplay() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        try await bridge.cycle()
        try await bridge.cycle()
        let handle = try #require(await rig.bot.button)
        let disk = try String(contentsOf: rig.root.appendingPathComponent("telegram.json"), encoding: .utf8)
        #expect(!disk.contains(handle) && !disk.contains(fakeToken))
        await bridge.stop()
        let restored = rig.bridge()
        await restored.start()
        await rig.bot.queue([callback(5, handle, from: 7), callback(6, handle, msg: 12)])
        try await restored.cycle()
        #expect(await rig.bot.commands == [.resume])
        await rig.bot.queue([callback(7, handle), callback(8, handle)])
        try await restored.cycle()
        await restored.stop()
        let again = rig.bridge()
        await again.start()
        await rig.bot.queue([callback(9, handle)])
        try await again.cycle()
        #expect(await rig.bot.commands == [.resume, .confirm("resume-revision-42")])
    }

    @Test(arguments: ["/stop", "/revoke", "/pause"])
    func controlsInvalidateAlreadyReceivedCallbacks(control: String) async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("/resume"))])
        try await bridge.cycle()
        try await bridge.cycle()
        let handle = try #require(await rig.bot.button)
        // Emergencies sort first even when their update arrives after the callback.
        let batch = [callback(5, handle), update(6, message(control)), update(7, message("/status"))]
        await rig.bot.queue(batch)
        try await bridge.cycle()
        await bridge.stop()
        let restored = rig.bridge()
        await restored.start()
        await rig.bot.queue([callback(8, handle)])
        try await restored.cycle()
        let expected: TelegramCommand = control == "/pause" ? .pause : (control == "/stop" ? .stop : .revoke)
        #expect(await rig.bot.commands == [.resume, expected, .status])
    }

    @Test func expiryRateLimitAndDiscontinuity() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.limit()
        await rig.bot.queue([update(800, message("/resume"))])
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.texts.count == 1)
        rig.now.withLock { $0.addTimeInterval(31) }
        try await bridge.cycle()
        try await bridge.cycle()
        let handle = try #require(await rig.bot.button)
        rig.now.withLock { $0.addTimeInterval(920) }
        await rig.bot.queue([callback(801, handle), update(802, message("/pause"))])
        try await bridge.cycle()
        rig.now.withLock { $0.addTimeInterval(604800) }
        await rig.bot.queue([update(4, message("/resume")), update(5, message("/stop"))])
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.offsets.suffix(2) == [0, 6])
        #expect(await rig.bot.commands == [.resume, .stop])
    }

    @Test func enrollmentTimeoutAndLockedKeychain() async throws {
        let rig = try Rig()
        let bridge = rig.bridge()
        _ = await bridge.setup(.begin("bad/path"))
        #expect(await bridge.setup(.status) == .disabled)
        _ = await bridge.setup(.begin(fakeToken))
        rig.now.withLock { $0.addTimeInterval(300) }
        #expect(await bridge.setup(.check) == .failed("Challenge expired. Start again."))
        let linked = try await rig.pair()
        rig.keys.copyResult = (errSecInteractionNotAllowed, nil)
        await #expect(throws: TelegramError.self) { try await linked.cycle() }
        #expect(await rig.bot.commands.isEmpty)
    }

    @Test func lateDirectRepliesCannotCrossPairings() async throws {
        let rig = try Rig()
        let bridge = try await rig.pair()
        await rig.bot.queue([update(4, message("Question"))])
        try await bridge.cycle()
        let reply = try #require(await rig.bot.deferred)
        await reply("Original reply")
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await rig.bot.texts.contains("Original reply"))
        await bridge.stop()
        await bridge.start()
        await reply("Stale after restart")
        try await bridge.cycle()
        #expect(await !rig.bot.texts.contains("Stale after restart"))
        #expect(await bridge.setup(.unlink) == .disabled)
        guard case .challenge(_, let code) = await bridge.setup(.begin(fakeToken)) else { throw TelegramError.invalid }
        await rig.bot.queue([update(5, message(code))])
        guard case .matched(_, _, _, _, let revision) = await bridge.setup(.check) else { throw TelegramError.invalid }
        _ = await bridge.setup(.confirm(revision))
        await reply("Late reply")
        try await bridge.cycle()
        try await bridge.cycle()
        #expect(await !rig.bot.texts.contains("Late reply"))
    }

    @Test func credentialAndNetworkFailuresAreClosed() async throws {
        let wrongBot = try TelegramAPI(fakeToken) { _ in
            Data(#"{"ok":true,"result":{"id":12,"is_bot":true}}"#.utf8)
        }
        await #expect(throws: TelegramError.self) { try await wrongBot.verify() }
        let failed = try TelegramAPI(fakeToken) { _ in Data(#"{"ok":false}"#.utf8) }
        await #expect(throws: TelegramError.self) { try await failed.verify() }
        let timeout = try TelegramAPI(fakeToken) { request in
            #expect(request.timeoutInterval == 30)
            throw URLError(.timedOut)
        }
        await #expect(throws: URLError.self) { try await timeout.poll(0) }
        let rig = try Rig()
        rig.keys.addStatus = errSecInteractionNotAllowed
        rig.keys.deleteStatus = errSecInteractionNotAllowed
        let key = TelegramToken(backend: rig.keys)
        #expect(throws: TelegramError.self) { try key.store(fakeToken) }
        #expect(throws: TelegramError.self) { try key.delete() }
    }

    @Test func aWeekAwayDoesNotCreateABacklog() {
        var journal = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        for day in 0..<7 {
            let time = epoch.addingTimeInterval(Double(day) * 86400)
            journal.enqueue(.text("Morning briefing\nDay \(day)"), studio: "Studio", now: time, routine: true)
            journal.enqueue(.text("Evening briefing\nDay \(day)"), studio: "Studio", now: time.addingTimeInterval(43200), routine: true)
        }
        #expect(journal.outbox.map(\.text) == ["Evening briefing\nDay 6"])
    }

    @Test func credentialURLsAndWebhooksNeverReachChat() {
        for link in [
            "https://user:pass@example.com/", "ssh://key@example.com/path",
            "https://hooks.slack.com/services/abc/123/xyz", "https://example.com/api/webhooks/123/hook",
            "https://example.com/HOOKS/secret", "http://example.com/webhook/secret",
        ] {
            #expect(!TelegramJournal.safe("Report\n" + link))
        }
        #expect(TelegramJournal.safe("/approve " + UUID().uuidString))
        #expect(TelegramJournal.safe("Read https://example.com/docs"))
    }

    @Test func sensitiveOrAmbiguousContentIsWithheld() {
        var journal = TelegramJournal(owner: .init(revision: UUID(), bot: botID, user: ownerID, chat: chatID, since: epoch), offset: 0)
        journal.enqueue(.preview(summary: fakeToken, action: "secret"), studio: "Studio", now: epoch)
        journal.enqueue(.preview(summary: String(repeating: "📍", count: 2048), action: "secret"), studio: "Studio", now: epoch)
        journal.enqueue(.text("/Users/example/path"), studio: "Studio", now: epoch, routine: true)
        journal.enqueue(.text("password=abc"), studio: "Studio", now: epoch, routine: true)
        #expect(journal.outbox.count == 3)
        #expect(journal.outbox.allSatisfy { $0.text.hasPrefix("Content withheld") && $0.action == nil })
    }
}
