import AppKit
import MCHost
import SwiftUI

/// Settings › General, on the Studio only: staying awake, recovering sessions and the
/// relaunch agent.
struct StudioCard: View {
    @Bindable var resilience: StudioResilience

    var body: some View {
        SettingsCard(title: "Studio") {
            SettingsRow(
                title: "Keep the Studio awake while sessions run",
                detail: "Holds off idle sleep while any session works or waits on you. The display may still sleep."
            ) {
                SettingsSwitch(isOn: $resilience.keepAwake)
            }
            Divider().overlay(Palette.stroke)
            SettingsRow(
                title: "Resume interrupted sessions automatically",
                detail: "After a crash or a restart, continue each conversation as soon as the host starts. Nothing is sent again; approvals are asked again."
            ) {
                SettingsSwitch(isOn: $resilience.autoResume)
            }
            Divider().overlay(Palette.stroke)
            if let service = resilience.service {
                StudioServiceRow(service: service, relaunch: resilience.relaunchAfterCrash)
                AwayRow(resilience: resilience)
            }
            if resilience.service?.registered != true && resilience.service?.link == nil {
                SettingsRow(
                    title: "Restart Octopod if it quits unexpectedly",
                    detail: "Adds a LaunchAgent for your account (no admin rights) that opens the app at login, in place of the login item, and again after a crash. From your next login."
                ) {
                    SettingsSwitch(isOn: $resilience.relaunchAfterCrash)
                        .disabled(!resilience.canRelaunch)
                }
                if !resilience.canRelaunch {
                    SettingsNote(symbol: "info.circle.fill", text: "Only the installed app can restart itself.")
                }
            }
            if let problem = resilience.problem {
                SettingsNote(symbol: "exclamationmark.triangle.fill", text: problem, color: Palette.warning)
            }
        }
    }
}

struct AwayRow: View {
    let resilience: StudioResilience

    var title: String {
        switch resilience.away {
        case .off: "Off"
        case .on: "Until turned off"
        case .until(let date): "Until " + date.formatted(date: .abbreviated, time: .shortened)
        }
    }

    var body: some View {
        SettingsRow(title: "Away mode", detail: "Prevent idle sleep between jobs until the host stops or the timer ends. Display sleep and locking still work.") {
            Menu(title, content: choices)
                .fixedSize()
                .disabled(resilience.changingAway)
        }
        .task(id: resilience.away) {
            if case .until(let date) = resilience.away {
                do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow + 1))) }
                catch { return }
            }
            await resilience.setAway()
        }
    }

    @ViewBuilder func choices() -> some View {
        Button("Off") { change(.off) }
        ForEach([1, 4, 8, 24], id: \.self) { hours in
            Button(hours == 1 ? "1 hour" : "\(hours) hours") {
                change(.until(Date().addingTimeInterval(Double(hours) * 3600)))
            }
        }
        Button("Until turned off") { change(.on) }
    }

    private func change(_ mode: AwayMode) {
        Task { await resilience.setAway(mode) }
    }
}

struct StudioServiceRow: View {
    let service: StudioService
    let relaunch: Bool
    @State private var confirmStop = false
    @State private var confirmStart = false

    var detail: String {
        if service.status == .requiresApproval { return "Approve in System Settings › General › Login Items, then quit and reopen Octopod." }
        if service.status == .notFound { return "Reinstall the signed app to restore the Studio service." }
        if service.healthy { return "Connected. Quitting Octopod leaves the host running. Stop the service before checking for app updates." }
        if service.registered {
            return service.link == nil ? "Registered. Quit and reopen Octopod to finish switching hosts."
                : "Waiting for the service. Run Check Now below to check the connection."
        }
        if service.link != nil { return "Service stopped. Quit and reopen Octopod to host in the app." }
        if relaunch { return "Turn off Restart Octopod below before switching." }
        return "Run the host at login and after quitting the app. This Mac must stay logged in, awake and online for remote access."
    }

    var body: some View {
        SettingsRow(title: "Studio service", detail: detail) {
            if service.registered {
                request("Stop Studio service…", $confirmStop)
                    .confirmationDialog("Stop Studio service?", isPresented: $confirmStop, actions: stop, message: stopWarning)
            } else {
                request("Enable Studio service…", $confirmStart)
                    .disabled(relaunch || service.link != nil || service.status == .notFound)
                    .confirmationDialog("Enable Studio service?", isPresented: $confirmStart, actions: enable, message: enableWarning)
            }
        }
        .task { await service.check() }
        if let problem = service.problem {
            SettingsNote(symbol: "exclamationmark.triangle.fill", text: problem, color: Palette.warning)
        }
    }

    func request(_ title: LocalizedStringKey, _ confirmation: Binding<Bool>) -> some View {
        Button(title) { confirmation.wrappedValue = true }
    }

    func enable() -> some View { Button("Enable Studio service", action: service.enable) }
    func stop() -> some View { Button("Stop Studio service", role: .destructive, action: service.stop) }

    func enableWarning() -> Text {
        Text("Replaces the app login item. Quit and reopen once to switch hosts. Finish direct sessions and terminal work before quitting. Brokered sessions can reconnect. The host can run while the screen is locked.")
    }

    func stopWarning() -> Text {
        Text("Removes the service at login. Stopping a running service disconnects all clients, closes hosted terminals, ends direct sessions and stops Telegram. Brokered sessions may continue. Reopen Octopod to host in the app.")
    }
}

/// Settings › General, on the Studio only: what decides whether the MacBook can reach it,
/// each with the exact command that fixes it. The app only reads; you run the commands.
struct ReadinessCard: View {
    let resilience: StudioResilience
    var pasteboard: NSPasteboard = .general

    var body: some View {
        SettingsCard(title: "Remote access readiness") {
            HStack(alignment: .center, spacing: Metrics.lg) {
                Text("Read from this Mac; nothing is changed. Copy a command and run it in Terminal.")
                    .font(Typography.small)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Metrics.md)
                Button(action: check) {
                    PillLabel(title: resilience.readiness == nil ? "Check Now" : "Check Again", symbol: "checklist", key: nil)
                }
                .buttonStyle(PillStyle(kind: .outline))
                .fixedSize()
                .disabled(resilience.isChecking)
            }
            if let items = resilience.readiness {
                ReadinessChecklist(items: items, combinedFix: resilience.combinedPowerFix, pasteboard: pasteboard)
            }
        }
    }

    func check() {
        Task { await resilience.checkReadiness() }
    }
}

/// The checklist itself: one row per item, then one command for every power fix.
struct ReadinessChecklist: View {
    let items: [ReadinessItem]
    let combinedFix: String?
    var pasteboard: NSPasteboard = .general

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            ForEach(items) { item in
                ReadinessRow(item: item, pasteboard: pasteboard)
            }
            if let combinedFix {
                Divider().overlay(Palette.stroke)
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    Text("All power settings at once")
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    CopyableCommand(command: combinedFix, pasteboard: pasteboard)
                }
            }
        }
    }
}

struct ReadinessRow: View {
    let item: ReadinessItem
    let pasteboard: NSPasteboard

    var body: some View {
        let style = Self.style(for: item.state)
        HStack(alignment: .firstTextBaseline, spacing: Metrics.md) {
            Image(systemName: style.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(style.color)
                .frame(width: 16)
                .accessibilityLabel(Text(verbatim: style.label))
            VStack(alignment: .leading, spacing: Metrics.xs) {
                HStack(spacing: Metrics.sm) {
                    Text(verbatim: item.title)
                        .font(Typography.bodyEmphasis)
                        .foregroundStyle(Palette.textPrimary)
                    Text(verbatim: style.label)
                        .font(Typography.chip)
                        .tracking(Typography.chipTracking)
                        .foregroundStyle(style.color)
                }
                Text(verbatim: item.detail)
                    .font(Typography.small)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fix = item.fix, item.state != .ok {
                    CopyableCommand(command: fix, pasteboard: pasteboard)
                }
            }
        }
    }

    static func style(for state: ReadinessItem.State) -> (symbol: String, color: Color, label: String) {
        switch state {
        case .ok: ("checkmark.circle.fill", Palette.success, "OK")
        case .warning: ("exclamationmark.triangle.fill", Palette.warning, "WARNING")
        case .unknown: ("questionmark.circle.fill", Palette.textTertiary, "UNKNOWN")
        }
    }
}

/// A command in a monospaced well with a Copy button.
struct CopyableCommand: View {
    let command: String
    let pasteboard: NSPasteboard

    private var well: RoundedRectangle {
        RoundedRectangle(cornerRadius: Metrics.wellRadius, style: .continuous)
    }

    var body: some View {
        HStack(spacing: Metrics.sm) {
            Text(verbatim: command)
                .font(Typography.monoSmall)
                .foregroundStyle(Palette.textPrimary)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Metrics.sm)
            Button(action: copy) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textSecondary)
            .help("Copy")
        }
        .padding(.horizontal, Metrics.md)
        .frame(height: 28)
        .background(Palette.well, in: well)
        .overlay(well.strokeBorder(Palette.stroke, lineWidth: 1))
    }

    func copy() {
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
    }
}
