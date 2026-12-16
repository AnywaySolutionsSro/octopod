import AppKit
import MCProtocol
import SwiftTerm
import SwiftUI

/// TERM1: one Studio terminal's window content. SwiftTerm draws the shell that runs on the
/// Studio (`StudioTerminals`); while it is not running, a line over it says why. While the app
/// is locked the terminal view is not in the window at all (so it has no keyboard, selection or
/// menu commands), only the lock cover is; the view waits in `cache`.
struct StudioTerminalView: View {
    let terminals: StudioTerminals
    let id: UUID
    /// The app lock is on: the terminal is covered.
    var isLocked: Bool = false
    /// Where the terminal view is kept while it is out of the window.
    var cache = RemoteTerminalCache()
    @Environment(\.terminalSurface) private var surface
    @Environment(\.terminalFont) private var font
    @Environment(\.colorScheme) private var colorScheme

    static let lockedTitle = "Octopod is locked"
    static let lockedMessage = "Unlock Octopod in its main window to see this terminal."
    static let locatingText = "Finding the folder on the Studio…"
    static let openingText = "Starting the shell on the Studio…"

    var body: some View {
        let theme = TerminalTheme.forScheme(colorScheme)
        ZStack(alignment: .bottom) {
            if isLocked {
                EmptyStateView(symbol: "lock.fill", title: Self.lockedTitle, message: Self.lockedMessage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            } else {
                unlocked(theme)
            }
        }
        .frame(minWidth: 320, minHeight: 180)
    }

    @ViewBuilder private func unlocked(_ theme: TerminalTheme) -> some View {
        switch surface {
        case .live:
            RemoteTerminalHost(terminals: terminals, id: id, theme: theme, font: font, cache: cache)
        case .preview:
            Color(nsColor: theme.background)
        }
        if let status = Self.status(of: terminals.terminal(id)) {
                Text(verbatim: status)
                    .font(Typography.secondary)
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, Metrics.md)
                    .padding(.vertical, Metrics.sm)
                    .background(.regularMaterial, in: Capsule())
                    .padding(Metrics.md)
                    .accessibilityAddTraits(.updatesFrequently)
        }
    }

    /// The line over the terminal, or nil while the shell runs.
    static func status(of terminal: StudioTerminals.Terminal?) -> String? {
        switch terminal?.phase {
        case .locating?: locatingText
        case .opening?: openingText
        case .running?: terminal?.notice
        case .ended(let text)?: text
        case nil: StudioTerminals.closedText
        }
    }
}

/// SwiftTerm's view for a Studio terminal: it takes the keyboard when it appears and when
/// clicked, so typing goes straight to the shell.
final class RemoteTerminalView: TerminalView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeKeyboard()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        takeKeyboard()
    }

    /// After the current event: SwiftUI moves its own focus while handling it.
    func takeKeyboard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.firstResponder !== self else { return }
            window.makeFirstResponder(self)
        }
    }
}

/// What the terminal view tells the model: what was typed and its size in cells. A program on
/// the Studio cannot write this Mac's clipboard (`clipboardCopy` keeps its default, nothing) and
/// opens nothing here: links are not tracked (`linkReporting = .none`), and a request to open
/// one does nothing.
@MainActor
final class RemoteTerminalBridge: TerminalViewDelegate {
    let terminals: StudioTerminals
    let id: UUID

    init(terminals: StudioTerminals, id: UUID) {
        self.terminals = terminals
        self.id = id
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        terminals.input(id, Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        terminals.resized(id, to: TerminalSize(columns: newCols, rows: newRows))
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
}

/// The terminal views of a window, kept while the app lock takes them out of it: their screen
/// and scrollback survive, and they go on being fed.
@MainActor
final class RemoteTerminalCache {
    private var views: [UUID: RemoteTerminalView] = [:]

    func view(_ id: UUID, make: () -> RemoteTerminalView) -> RemoteTerminalView {
        if let kept = views[id] { return kept }
        let made = make()
        views[id] = made
        return made
    }

    func remove(_ id: UUID) {
        views[id] = nil
    }

    var count: Int { views.count }
}

/// Hosts `RemoteTerminalView` and feeds it the terminal's output.
struct RemoteTerminalHost: NSViewRepresentable {
    let terminals: StudioTerminals
    let id: UUID
    let theme: TerminalTheme
    var font: TerminalFont = .standard
    var cache = RemoteTerminalCache()

    func makeCoordinator() -> RemoteTerminalBridge {
        RemoteTerminalBridge(terminals: terminals, id: id)
    }

    func makeNSView(context: Context) -> RemoteTerminalView {
        let view = cache.view(id) { makeTerminal(bridge: context.coordinator) }
        // A view back from the cache answers to this host's bridge (the delegate is weak).
        view.terminalDelegate = context.coordinator
        return view
    }

    func makeTerminal(bridge: RemoteTerminalBridge) -> RemoteTerminalView {
        let view = RemoteTerminalView(frame: .zero)
        view.font = font.resolve()
        view.wantsLayer = true
        theme.apply(to: view)
        view.linkReporting = .none
        view.terminalDelegate = bridge
        terminals.attach(id) { [weak view] data in view?.feed(byteArray: ArraySlice(data)) }
        return view
    }

    func updateNSView(_ view: RemoteTerminalView, context: Context) {
        theme.apply(to: view)
        applyFont(to: view)
    }

    /// Only on a change: setting SwiftTerm's font re-measures and resizes the terminal.
    func applyFont(to view: TerminalView) {
        let resolved = font.resolve()
        if view.font != resolved { view.font = resolved }
    }
}
