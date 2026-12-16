import AppKit
import MCProtocol
import SnapshotTesting
import SwiftTerm
import SwiftUI
import Testing
@testable import MCUI

/// TERM1: each terminal in a window of its own, closing it asks only while a program other
/// than the shell runs, the view feeds and reports to the model, and the window's states.
@MainActor
@Suite(.testWindows, .snapshots(record: .missing))
struct StudioTerminalWindowTests {
    let sent = SentMessages()

    /// Windows that never show.
    static func window(_ frame: CGRect) -> NSWindow {
        TestWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    }

    func terminals() -> StudioTerminals {
        let sent = sent
        return StudioTerminals(send: { sent.record($0) }) { _, _, _, body in body(nil) }
    }

    /// A running terminal of `place`.
    func running(_ terminals: StudioTerminals, _ place: TerminalPlace = .home) throws -> UUID {
        let id = try #require(terminals.begin(place, title: "atelier"))
        terminals.apply(.terminalDirectory(place: place, directory: "/w"))
        terminals.apply(.terminalOpened(terminalId: id, directory: "/w"))
        return id
    }

    @Test func aTerminalGetsAWindowOfItsOwnThatClosesIt() throws {
        let terminals = terminals()
        let windows = StudioTerminalWindows(terminals: terminals, lock: nil, settings: nil, makeWindow: Self.window) { _, _, answer in answer(true) }
        let id = try running(terminals)
        terminals.present(id)
        let window = try #require(windows.windows[id])
        #expect(window.title == "Studio Terminal — atelier" && window.isVisible)
        // Presented again: the same window.
        windows.present(id)
        #expect(windows.windows.count == 1)
        windows.present(UUID())
        #expect(windows.windows.count == 1)
        window.performClose(nil)
        #expect(windows.windows.isEmpty && terminals.terminals.isEmpty)
        #expect(sent.all.last == .closeTerminal(terminalId: id))
    }

    @Test func closingAsksOnlyWhileAProgramRuns() throws {
        let terminals = terminals()
        var asked: [String] = []
        var answer = false
        let windows = StudioTerminalWindows(terminals: terminals, lock: nil, settings: nil, makeWindow: Self.window) { _, program, reply in
            asked.append(program)
            reply(answer)
        }
        let id = try running(terminals)
        windows.present(id)
        let window = try #require(windows.windows[id])
        terminals.apply(.terminalBusy(terminalId: id, program: "sleep"))
        #expect(!windows.windowShouldClose(window))
        #expect(asked == ["sleep"] && windows.windows[id] != nil)
        answer = true
        window.performClose(nil)
        #expect(asked == ["sleep", "sleep"] && windows.windows.isEmpty)
        // A window it does not know closes as asked.
        let stranger = Self.window(.zero)
        #expect(windows.windowShouldClose(stranger))
        windows.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: stranger))
        stranger.close()
        #expect(StudioTerminalWindows.question("sleep") == "sleep is still running. Close the terminal and end it?")
    }

    @Test func theViewFeedsTheTerminalAndReportsTypingAndSize() throws {
        let terminals = terminals()
        let id = try running(terminals)
        let bridge = RemoteTerminalBridge(terminals: terminals, id: id)
        let host = RemoteTerminalHost(terminals: terminals, id: id, theme: .forScheme(.dark))
        let view = host.makeTerminal(bridge: bridge)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        terminals.apply(.terminalOutput(terminalId: id, data: Data("hello".utf8)))
        bridge.send(source: view, data: ArraySlice(Array("ls\r".utf8)))
        bridge.sizeChanged(source: view, newCols: 99, newRows: 33)
        bridge.setTerminalTitle(source: view, title: "t")
        bridge.hostCurrentDirectoryUpdate(source: view, directory: nil)
        bridge.scrolled(source: view, position: 0)
        bridge.rangeChanged(source: view, startY: 0, endY: 0)
        #expect(sent.all.contains(.terminalInput(terminalId: id, data: Data("ls\r".utf8))))
        #expect(sent.all.last == .resizeTerminal(terminalId: id, size: TerminalSize(columns: 99, rows: 33)))
        let menlo = TerminalFont(family: "Menlo", size: 15)
        let other = RemoteTerminalHost(terminals: terminals, id: id, theme: .forScheme(.light), font: menlo)
        other.applyFont(to: view)
        other.applyFont(to: view)
        #expect(view.font == menlo.resolve())
    }

    @Test func theTerminalTakesTheKeyboard() async throws {
        let window = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let other = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        let terminal = RemoteTerminalView(frame: CGRect(x: 0, y: 40, width: 300, height: 200))
        window.contentView?.addSubview(other)
        window.contentView?.addSubview(terminal)
        #expect(await eventually { window.firstResponder === terminal })
        window.makeFirstResponder(other)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 50, y: 100), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        terminal.mouseDown(with: click)
        #expect(await eventually { window.firstResponder === terminal })
        terminal.takeKeyboard()
        terminal.removeFromSuperview()
        terminal.takeKeyboard()
    }

    @Test func theLiveViewStartsFeedingWhenRendered() throws {
        let terminals = terminals()
        let id = try running(terminals)
        let pane = StudioTerminalView(terminals: terminals, id: id).frame(width: 400, height: 200)
        let controller = NSHostingController(rootView: pane)
        controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
        controller.view.layoutSubtreeIfNeeded()
        // The view attached: output reaches it, nothing is held.
        terminals.apply(.terminalOutput(terminalId: id, data: Data("x".utf8)))
        #expect(terminals.terminal(id)?.phase == .running)
    }

    @Test func theAppsWindowsAreTitledClosableAndResizable() {
        let window = StudioTerminalWindows.standardWindow(CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(window.styleMask.isSuperset(of: [.titled, .closable, .resizable]) && !window.isVisible)
        window.close()
    }

    /// Security review H1: while the app is locked the window holds no terminal view (no
    /// keyboard, selection or copy) and its title names no session; the view comes back, with
    /// what it showed, on unlock.
    @Test func theLockTakesTheTerminalOutOfTheWindow() async throws {
        let terminals = terminals()
        let id = try running(terminals)
        let scratch = ScratchDefaults()
        let lock = AppLock(preferences: LockPreferences(defaults: scratch.defaults), authenticator: FakeAuthenticator())
        lock.activate()
        await lock.unlock()
        let windows = StudioTerminalWindows(terminals: terminals, lock: lock, settings: nil, makeWindow: Self.window) { _, _, a in a(true) }
        windows.present(id)
        let window = try #require(windows.windows[id])
        #expect(window.title == "Studio Terminal — atelier")
        func terminalViews() -> [RemoteTerminalView] {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.subviews(of: window.contentView).compactMap { $0 as? RemoteTerminalView }
        }
        #expect(await eventually { terminalViews().count == 1 })
        let shown = try #require(terminalViews().first)
        lock.lockNow()
        #expect(lock.isLocked && terminals.isLocked())
        #expect(await eventually { window.title == StudioTerminalWindows.lockedTitle })
        #expect(await eventually { terminalViews().isEmpty })
        #expect(window.firstResponder !== shown)
        // Fed while out of the window; back on unlock, the same view.
        terminals.apply(.terminalOutput(terminalId: id, data: Data("while locked".utf8)))
        await lock.unlock()
        #expect(await eventually { window.title == "Studio Terminal — atelier" })
        #expect(await eventually { terminalViews().first === shown })
        #expect(windows.cache.count == 1)
        window.performClose(nil)
        #expect(windows.cache.count == 0)
    }

    static func subviews(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { subviews(of: $0) }
    }

    @Test func linksFromTheStudioOpenNothing() throws {
        let terminals = terminals()
        let id = try running(terminals)
        let bridge = RemoteTerminalBridge(terminals: terminals, id: id)
        let view = RemoteTerminalHost(terminals: terminals, id: id, theme: .forScheme(.dark)).makeTerminal(bridge: bridge)
        #expect(view.linkReporting == .none)
        bridge.requestOpenLink(source: view, request: TerminalLinkRequest(link: "file:///etc/passwd", params: [:], isExplicit: true))
    }

    @Test func theCloseQuestionIsASheetOnTheWindow() async throws {
        let window = TestWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        var answers: [Bool] = []
        StudioTerminalWindows.alert(window, "sleep") { answers.append($0) }
        #expect(await eventually { window.attachedSheet != nil })
        let sheet = try #require(window.attachedSheet)
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        #expect(await eventually { answers == [true] })
    }

    @Test func states() throws {
        let terminals = terminals()
        let locating = try #require(terminals.begin(.home, title: "Home"))
        let id = try running(terminals, .session(id: "s"))
        terminals.apply(.terminalEnded(terminalId: id, end: .exited(1)))
        let size = CGSize(width: 520, height: 220)
        func pane(_ id: UUID, locked: Bool = false) -> some View {
            StudioTerminalWindowContent(terminals: terminals, id: id, lock: nil, settings: nil)
                .environment(\.terminalSurface, .preview)
                .overlay { if locked { StudioTerminalView(terminals: terminals, id: id, isLocked: true).environment(\.terminalSurface, .preview) } }
                .frame(width: size.width, height: size.height)
        }
        assertAppearances(of: pane(locating), size: size, named: "terminal-locating")
        assertAppearances(of: pane(id), size: size, named: "terminal-ended")
        assertAppearances(of: pane(id, locked: true), size: size, named: "terminal-locked")
    }
}
