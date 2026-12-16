import AppKit
import MCProtocol
import SwiftUI

/// "Run on the Studio" above the editor while the draft starts with `!` (CMD1).
struct ShellModeLabel: View {
    static let text = "Run on the Studio"
    static let hint = "Return runs this in the session's folder on the Studio. Start with \\! to send a “!” to the agent."

    var body: some View {
        HStack(spacing: Metrics.xs) {
            Image(systemName: "terminal").font(.system(size: 10, weight: .semibold))
            Text(verbatim: Self.text).font(Typography.chip).tracking(Typography.chipTracking)
        }
        .foregroundStyle(Palette.signal)
        .help(Self.hint)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: Self.text))
    }
}

/// What a card's buttons do.
struct ShellRunActions {
    var toggle: (UUID) -> Void
    var stop: (UUID) -> Void
    var dismiss: (UUID) -> Void

    @MainActor
    init(model: AppModel, sessionId: String) {
        toggle = { model.toggleShellRun($0, sessionId: sessionId) }
        stop = { model.stopShellRun($0, sessionId: sessionId) }
        dismiss = { model.dismissShellRun($0, sessionId: sessionId) }
    }
}

/// A `!` command in the conversation (CMD2): its card, drawn again only when the run changed,
/// so a reply streaming below it never redraws it. The actions are the same for every run
/// of a session, so they are not compared.
struct ShellRunRow: View, Equatable {
    let run: ShellRunView
    let actions: ShellRunActions

    nonisolated static func == (lhs: ShellRunRow, rhs: ShellRunRow) -> Bool {
        lhs.run == rhs.run
    }

    var body: some View {
        ShellRunCard(run: run, actions: actions)
    }
}

/// One `!` command: `$ command`, the folder, the status, the monospaced output (folded with
/// the chevron), Copy, Stop while it runs, and × to put the card away.
struct ShellRunCard: View {
    let run: ShellRunView
    let actions: ShellRunActions
    var pasteboard: NSPasteboard = .general

    static let agentNote = "Goes to the agent with your next message. Close the card (×) to keep it back."
    static let terminalHint =
        "This command may need a terminal (a sign-in, a password or a prompt). Octopod runs commands without one, so it cannot answer. Run it in a terminal on the Studio, for example over SSH."

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sm) {
            header
            if run.isExpanded, !run.output.isEmpty {
                Scrolling {
                    Text(verbatim: run.output).font(Typography.monoSmall).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if run.truncated {
                Text(verbatim: "Output past \(ShellLimits.maxOutputBytes >> 10) KB is not shown.")
                    .font(Typography.small).foregroundStyle(Palette.textTertiary)
            }
            if run.goesToAgent {
                Text(verbatim: Self.agentNote).font(Typography.small).foregroundStyle(Palette.textTertiary)
            }
            if run.needsTerminalHint {
                Text(verbatim: Self.terminalHint).font(Typography.small).foregroundStyle(Palette.warning)
            }
        }
        .padding(Metrics.md)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous), fill: Palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Command \(run.command), \(run.status)"))
    }

    private var header: some View {
        HStack(spacing: Metrics.sm) {
            Button(action: toggle) {
                Image(systemName: run.isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
            .accessibilityLabel(run.isExpanded ? "Hide output" : "Show output")
            VStack(alignment: .leading, spacing: Metrics.xxs) {
                Text(verbatim: "$ " + run.command).font(Typography.mono).textSelection(.enabled)
                Text(verbatim: [run.status, run.directory].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Typography.small).foregroundStyle(statusColor).lineLimit(1)
            }
            Spacer(minLength: Metrics.sm)
            if run.phase == .running {
                Button("Stop", action: stop).buttonStyle(PillStyle(kind: .deny))
                    .disabled(run.isStopping)
                    .help("Stop the command and everything it started")
            }
            Button("Copy", action: copy).buttonStyle(PillStyle(kind: .outline))
                .help("Copy the command and its output")
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textTertiary)
            .accessibilityLabel("Close")
            .help("Close, stop the command, and keep its output from the agent")
        }
    }

    private var statusColor: Color {
        switch run.phase {
        case .exited(0): Palette.success
        case .starting, .running: Palette.textSecondary
        default: Palette.danger
        }
    }

    func toggle() { actions.toggle(run.id) }
    func stop() { actions.stop(run.id) }
    func dismiss() { actions.dismiss(run.id) }

    /// Copies `$ command` and the output as shown.
    func copy() {
        pasteboard.clearContents()
        pasteboard.setString(Self.copied(run), forType: .string)
    }

    static func copied(_ run: ShellRunView) -> String {
        run.output.isEmpty ? "$ " + run.command : "$ " + run.command + "\n" + run.output
    }
}
