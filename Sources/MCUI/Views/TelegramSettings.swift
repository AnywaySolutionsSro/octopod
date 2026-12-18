import MCHost
import SwiftUI

struct TelegramSettings: View {
    let send: @MainActor (TelegramRequest) async -> TelegramResponse?
    @State private var response: TelegramResponse?
    @State private var verificationFailure: String?
    @State private var token = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Telegram").font(.headline)
            Text("Use a dedicated bot. Anyone with access to this private chat can control this Studio and confirm decisions. Telegram stores messages in the cloud.")
                .fixedSize(horizontal: false, vertical: true)
            switch response {
            case nil: ProgressView().controlSize(.small)
            case .disabled:
                if let verificationFailure {
                    Text(verificationFailure).fixedSize(horizontal: false, vertical: true)
                }
                SecureField("Bot token", text: $token)
                Button("Verify bot") {
                    let value = token
                    token = ""
                    request(.begin(value))
                }.disabled(token.isEmpty)
            case .failed(let reason):
                Text(reason).fixedSize(horizontal: false, vertical: true)
                Button("Refresh") { request(.status) }
            case .challenge(let bot, let code):
                Text("Send this code alone in a private message to bot \(String(bot)) within five minutes.")
                Text(verbatim: code).monospaced().textSelection(.enabled)
                Button("Check for message") { request(.check) }
            case .matched(let studio, let bot, let user, let chat, let revision):
                identity(studio, bot, user, chat)
                Text("Verify all IDs and check for the reply in your private chat before allowing control.")
                Button("Allow this chat to control Studio") { request(.confirm(revision)) }
            case .linked(let studio, let bot, let user, let chat, let lastPoll):
                identity(studio, bot, user, chat)
                Text("Last successful poll · \(lastPoll?.formatted() ?? "Waiting for connection")")
                Text("Send /status to test the connection.")
                Button("Refresh") { request(.status) }
            }
            if response != nil && response != .disabled {
                Button("Unlink Telegram", role: .destructive) { request(.unlink) }
            }
        }
        .disabled(busy)
        .task { response = await send(.status) ?? .failed("Studio unavailable.") }
    }

    private func identity(_ studio: String, _ bot: Int64, _ user: Int64, _ chat: Int64) -> some View {
        Text(verbatim: "\(studio) · Bot \(bot) · User \(user) · Chat \(chat)").textSelection(.enabled)
    }

    private func request(_ action: TelegramRequest) {
        busy = true
        verificationFailure = nil
        Task {
            let result = await send(action) ?? .failed("Studio unavailable.")
            if case .begin = action, case .failed(let reason) = result {
                verificationFailure = reason
            } else {
                response = result
            }
            busy = false
        }
    }
}
