import AppKit
import MCProtocol
import SwiftUI

/// TERM1: each Studio terminal in a window of its own. Presenting a terminal makes its window
/// (or brings it to the front); closing the window closes the terminal, after asking when a
/// program other than the shell still runs in it.
///
/// While the app lock is on, no window holds a terminal view: each shows the lock cover, its
/// title names no session, and the model takes no input or size (`StudioTerminals.isLocked`).
/// The terminal views wait off screen (`RemoteTerminalCache`), still fed, and come back on unlock.
@MainActor
public final class StudioTerminalWindows: NSObject, NSWindowDelegate {
    /// Asks whether to close a window whose terminal runs `program`; answers true to close.
    public typealias ConfirmClose = @MainActor (NSWindow, String, @escaping @MainActor (Bool) -> Void) -> Void

    let terminals: StudioTerminals
    let lock: AppLock?
    let settings: AppSettings?
    let confirm: ConfirmClose
    /// Makes a window of the given frame. Tests make ones that never show.
    let makeWindowFrame: @MainActor (CGRect) -> NSWindow
    private(set) var windows: [UUID: NSWindow] = [:]
    /// Each window's terminal's name, for its title.
    private var names: [UUID: String] = [:]
    /// The terminal views, kept while the lock takes them out of their windows.
    let cache = RemoteTerminalCache()
    /// Windows the user agreed to close although a program ran: they close without asking again.
    private var agreed: Set<ObjectIdentifier> = []

    static let defaultSize = CGSize(width: 760, height: 460)

    public init(
        terminals: StudioTerminals, lock: AppLock?, settings: AppSettings?,
        makeWindow: @escaping @MainActor (CGRect) -> NSWindow = StudioTerminalWindows.standardWindow,
        confirm: @escaping ConfirmClose = StudioTerminalWindows.alert
    ) {
        self.terminals = terminals
        self.lock = lock
        self.settings = settings
        self.makeWindowFrame = makeWindow
        self.confirm = confirm
        super.init()
        terminals.present = { [weak self] in self?.present($0) }
        terminals.isLocked = { [weak lock] in lock?.isLocked ?? false }
        observeLock()
    }

    /// The window titles follow the lock: while it is on they name no session.
    private func observeLock() {
        withObservationTracking { _ = lock?.isLocked } onChange: { [weak self] in
            Task { @MainActor in
                self?.lockChanged()
                self?.observeLock()
            }
        }
    }

    func lockChanged() {
        for (id, name) in names {
            windows[id]?.title = title(for: name)
        }
    }

    private func title(for name: String) -> String {
        terminals.isLocked() ? Self.lockedTitle : Self.title(name)
    }

    static let lockedTitle = "Studio Terminal"

    /// Shows terminal `id`'s window, making it the first time.
    public func present(_ id: UUID) {
        guard let terminal = terminals.terminal(id) else { return }
        let window = windows[id] ?? makeWindow(for: terminal)
        windows[id] = window
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(for terminal: StudioTerminals.Terminal) -> NSWindow {
        let window = makeWindowFrame(CGRect(origin: .zero, size: Self.defaultSize))
        names[terminal.id] = terminal.title
        window.title = title(for: terminal.title)
        window.tabbingMode = .preferred
        window.contentView = NSHostingView(rootView: StudioTerminalWindowContent(
            terminals: terminals, id: terminal.id, lock: lock, settings: settings, cache: cache))
        window.center()
        window.delegate = self
        return window
    }

    /// A titled, closable, resizable window.
    public static let standardWindow: @MainActor (CGRect) -> NSWindow = { frame in
        let window = NSWindow(
            contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    static func title(_ name: String) -> String {
        "Studio Terminal — " + name
    }

    // MARK: Closing

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let id = id(of: sender), let program = terminals.terminal(id)?.program,
              !agreed.contains(ObjectIdentifier(sender))
        else { return true }
        confirm(sender, program) { [weak self, weak sender] close in
            guard close, let self, let sender else { return }
            agreed.insert(ObjectIdentifier(sender))
            sender.performClose(nil)
        }
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = id(of: window) else { return }
        windows[id] = nil
        names[id] = nil
        agreed.remove(ObjectIdentifier(window))
        cache.remove(id)
        terminals.close(id)
    }

    private func id(of window: NSWindow) -> UUID? {
        windows.first { $0.value === window }?.key
    }

    static func question(_ program: String) -> String {
        "\(program) is still running. Close the terminal and end it?"
    }

    /// The live question: a sheet on the window.
    public static let alert: ConfirmClose = { window, program, answer in
        let alert = NSAlert()
        alert.messageText = question(program)
        alert.informativeText = "Closing the terminal ends its shell and what it started on the Studio."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer($0 == .alertFirstButtonReturn) }
    }
}

/// A terminal window's root: the terminal, with the settings' font, covered while the app is locked.
struct StudioTerminalWindowContent: View {
    let terminals: StudioTerminals
    let id: UUID
    let lock: AppLock?
    let settings: AppSettings?
    var cache = RemoteTerminalCache()

    var body: some View {
        StudioTerminalView(terminals: terminals, id: id, isLocked: lock?.isLocked ?? false, cache: cache)
            .environment(\.terminalFont, settings?.terminalFont ?? .standard)
    }
}
