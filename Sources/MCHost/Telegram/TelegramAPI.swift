import Foundation
import LocalAuthentication
import Security

public enum TelegramRequest: Codable, Equatable, Sendable {
    case status, begin(String), check, confirm(UUID), unlink
}

public enum TelegramResponse: Codable, Equatable, Sendable {
    case disabled, failed(String)
    case challenge(bot: Int64, code: String)
    case matched(studio: String, bot: Int64, user: Int64, chat: Int64, revision: UUID)
    case linked(studio: String, bot: Int64, user: Int64, chat: Int64, lastPoll: Date?)
}

public enum TelegramCommand: Codable, Equatable, Sendable {
    case status, pending, pause, stop, revoke, resume, chat(String), confirm(String)
}

public enum TelegramReply: Sendable {
    /// The asynchronous completion owns the only reply.
    case deferred
    case text(String), preview(summary: String, action: String)
}

enum TelegramError: Error {
    case invalid, credentials, refused, unreachable, identity, retry(Int)

    static func rateLimit(_ delay: Int?) -> Self {
        .retry(delay.flatMap { $0 > 0 ? $0 : nil } ?? 15)
    }
}

struct TelegramToken {
    let backend: any KeychainBackend

    private var identity: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.missioncontrol.telegram",
            kSecAttrAccount as String: "studio-bot",
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read() throws -> String {
        var query = identity
        query[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        let (status, data) = backend.copyData(query)
        guard status == errSecSuccess, let data, let token = String(data: data, encoding: .utf8) else {
            throw TelegramError.credentials
        }
        return token
    }

    func store(_ token: String) throws {
        let changes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = backend.update(identity, with: changes)
        if status == errSecItemNotFound {
            var item = identity
            for (name, value) in changes { item[name] = value }
            status = backend.add(item)
        }
        guard status == errSecSuccess else { throw TelegramError.credentials }
    }

    func delete() throws {
        let status = backend.delete(identity)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TelegramError.credentials }
    }
}

struct TelegramUser: Decodable {
    let id: Int64
    let is_bot: Bool
}

struct TelegramMessage: Decodable {
    struct Chat: Decodable {
        let id: Int64
        let type: String
    }

    struct Origin: Decodable {}
    let message_id: Int64
    let date: Int64
    let chat: Chat
    let from: TelegramUser?
    let text: String?
    let edit_date: Int64?
    let forward_origin: Origin?
    let forward_date: Int64?
    let via_bot: TelegramUser?
    let reply_to_message: Origin?
    let external_reply: Origin?
    let quote: Origin?

    var direct: Bool {
        chat.type == "private" && chat.id > 0 && message_id > 0 && date > 0 && edit_date == nil
            && forward_origin == nil && forward_date == nil && via_bot == nil
            && reply_to_message == nil && external_reply == nil && quote == nil
    }

    func sent(by bot: Int64, to chatID: Int64, body: String) -> Bool {
        direct && chat.id == chatID && from?.id == bot && from?.is_bot == true
            && text?.utf8.elementsEqual(body.utf8) == true
    }
}

struct TelegramUpdate: Decodable {
    struct Callback: Decodable {
        let id: String
        let from: TelegramUser
        let message: TelegramMessage?
        let data: String?
    }
    let update_id: Int64
    let message: TelegramMessage?
    let callback_query: Callback?
}

/// The Bot API requires the token in the URL. Keep URL-bearing failures inside this adapter.
enum TelegramHTTPS {
    static func sender(configuration: URLSessionConfiguration = URLSessionExchanger.makeConfiguration()) -> TelegramAPI.Send {
        { request in
            let session = URLSession(configuration: configuration, delegate: URLSessionExchanger.NoRedirects(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let status = (response as? HTTPURLResponse)?.statusCode else { throw TelegramError.invalid }
                switch status {
                case 200, 429: break
                case 401, 404: throw TelegramError.refused
                case 408, 500..<600: throw TelegramError.unreachable
                default: throw TelegramError.invalid
                }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 4 * 1024 * 1024 else { throw TelegramError.invalid }
                    data.append(byte)
                }
                if status == 429 {
                    let error = try? JSONDecoder().decode(RateLimit.self, from: data)
                    throw TelegramError.rateLimit(error?.parameters.retry_after)
                }
                return data
            } catch let error as TelegramError {
                throw error
            } catch {
                throw TelegramError.unreachable
            }
        }
    }

    private struct RateLimit: Decodable {
        struct Parameters: Decodable { let retry_after: Int }
        let parameters: Parameters
    }
}

struct TelegramAPI: Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> Data
    let token: String
    let send: Send

    init(_ token: String, send: @escaping Send) throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.wholeMatch(of: /[0-9]{1,20}:[A-Za-z0-9_-]{20,128}/) != nil else {
            throw TelegramError.credentials
        }
        self.token = token
        self.send = send
    }

    private struct Result<T: Decodable>: Decodable {
        struct Parameters: Decodable { let retry_after: Int }
        let ok: Bool
        let result: T?
        let error_code: Int?
        let parameters: Parameters?
    }

    private func call<T: Decodable>(_ method: String, _ body: [String: Any] = [:]) async throws -> T {
        let url = URL(string: "https://api.telegram.org/bot\(token)/\(method)")!
        var request = URLRequest(url: url, timeoutInterval: method == "getUpdates" ? 30 : 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await send(request)
        guard let answer = try? JSONDecoder().decode(Result<T>.self, from: data) else { throw TelegramError.invalid }
        if answer.parameters != nil || answer.error_code == 429 { throw TelegramError.rateLimit(answer.parameters?.retry_after) }
        guard answer.ok else { throw TelegramError.refused }
        guard let value = answer.result else { throw TelegramError.invalid }
        return value
    }

    func verify() async throws -> Int64 {
        let bot: TelegramUser = try await call("getMe")
        guard bot.is_bot, bot.id > 0, token.hasPrefix("\(bot.id):") else { throw TelegramError.identity }
        return bot.id
    }

    func poll(_ offset: Int64, timeout: Int = 15) async throws -> [TelegramUpdate] {
        try await call("getUpdates", [
            "offset": offset, "timeout": timeout, "allowed_updates": ["message", "callback_query"],
        ])
    }

    func post(_ text: String, chat: Int64, button: String?) async throws -> TelegramMessage {
        var body: [String: Any] = [
            "chat_id": chat, "text": text, "link_preview_options": ["is_disabled": true], "protect_content": true,
        ]
        if let button {
            body["reply_markup"] = ["inline_keyboard": [[["text": "Confirm", "callback_data": button]]]]
        }
        return try await call("sendMessage", body)
    }

    func clear(chat: Int64, message: Int64, callback: String) async {
        let _: Bool? = try? await call("answerCallbackQuery", ["callback_query_id": callback])
        let _: TelegramMessage? = try? await call("editMessageReplyMarkup", [
            "chat_id": chat, "message_id": message, "reply_markup": ["inline_keyboard": []],
        ])
    }
}
