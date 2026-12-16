import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The window is being resized live: the user drags one of its edges
    /// (`NSWindow.willStartLiveResizeNotification` until `didEndLiveResizeNotification`).
    /// An open conversation keeps its frame until the drag ends (PERF2, `ConversationGlide`).
    @Entry var windowLiveResize = false
}

/// Reports when its window starts and ends a live resize, from the window's own
/// notifications: AppKit posts them around a drag of the window's edge, and around an
/// animated frame change (the transitions benchmark's, `BenchmarkWindow.animateResize`). It
/// draws nothing and takes no clicks.
struct LiveResizeReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> LiveResizeView {
        LiveResizeView(onChange: onChange)
    }

    func updateNSView(_ view: LiveResizeView, context: Context) {
        view.onChange = onChange
    }
}

/// Watches the live resizes of the window it is in; a view that leaves its window during
/// one reports its end.
final class LiveResizeView: NSView {
    var onChange: (Bool) -> Void
    private(set) var isResizing = false
    private var observers: [NSObjectProtocol] = []

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        report(false)
        guard let window else { return }
        observers = [
            (NSWindow.willStartLiveResizeNotification, true), (NSWindow.didEndLiveResizeNotification, false),
        ].map { name, resizing in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report(resizing) }
            }
        }
    }

    /// Tells `onChange` when the window's state changes; a repeated report says nothing.
    func report(_ resizing: Bool) {
        guard resizing != isResizing else { return }
        isResizing = resizing
        onChange(resizing)
    }
}
