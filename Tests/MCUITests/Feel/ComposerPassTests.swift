import AppKit
import Observation
import SwiftUI
import Testing
@testable import MCUI

/// PERF2: the composer's `body` runs when what it shows changes (its draft, its focus, its
/// values), never on a pass of the window's graph that changes none of them: a side panel's
/// move changes the environment above it on every step, and a resize lays the window out on
/// every frame.
@MainActor
@Suite(.testWindows)
struct ComposerPassTests {
    /// What changes around the composer: an environment value set above it, and a sibling's
    /// text.
    @Observable final class Pulse {
        var change: CGFloat?
        var tick = 0
    }

    /// Sets the environment above content it does not build.
    struct PulseEnvironment: ViewModifier {
        let pulse: Pulse

        func body(content: Content) -> some View {
            content.environment(\.conversationWidthChange, pulse.change)
        }
    }

    struct PulseText: View {
        let pulse: Pulse

        var body: some View {
            Text(verbatim: "\(pulse.tick)")
        }
    }

    static let session = "s-9b10"

    static func model() -> AppModel {
        let model = AppModel(now: Fixtures.now, clock: { Fixtures.now })
        model.apply(.connected)
        model.apply(.event(seq: 1, .snapshot(sessions: Fixtures.sessions, pending: [])))
        return model
    }

    static func window(model: AppModel, pulse: Pulse, probe: RenderProbe) -> NSWindow {
        let composer = Composer(
            text: PassedBinding(get: { model.composerDraft(for: session) }, set: { model.setComposerDraft($0, for: session) }),
            isFocused: PassedBinding(get: { model.isComposerFocused }, set: { model.isComposerFocused = $0 }),
            agent: .claude, permissionMode: .rules, onSend: {})
        let view = VStack {
            PulseText(pulse: pulse)
            composer.modifier(PulseEnvironment(pulse: pulse))
        }
        .environment(\.renderProbe, probe)
        .frame(width: 600, height: 300)
        let window = TestWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// Steps of a panel's move and passes of the graph draw nothing of the composer; a change
    /// of its draft or its focus draws it again.
    @Test func theComposerDrawsAgainOnlyForWhatItShows() async throws {
        let model = Self.model()
        let pulse = Pulse()
        let probe = RenderProbe()
        let window = Self.window(model: model, pulse: pulse, probe: probe)
        defer { window.close() }
        let host = try #require(window.contentView)
        #expect(probe.count(.composer) == 1)

        for step in 1...5 {
            pulse.change = -CGFloat(step) * 10
            pulse.tick = step
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        pulse.change = nil
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        #expect(probe.count(.composer) == 1)

        model.setComposerDraft("hello", for: Self.session)
        #expect(await eventually {
            host.layoutSubtreeIfNeeded()
            return probe.count(.composer) >= 2
        }, "\(probe.count(.composer))")
        let drawn = probe.count(.composer)
        model.isComposerFocused = true
        #expect(await eventually {
            host.layoutSubtreeIfNeeded()
            return probe.count(.composer) > drawn
        }, "\(probe.count(.composer))")
    }

    /// The wrapper reads and writes through its closures, and hands them on as a binding; a
    /// constant keeps its value.
    @Test func aPassedBindingReadsAndWritesThroughItsClosures() {
        var value = 1
        let passed = PassedBinding(get: { value }, set: { value = $0 })
        #expect(passed.wrappedValue == 1)
        passed.wrappedValue = 2
        #expect(value == 2)
        passed.projectedValue.wrappedValue = 3
        #expect(value == 3 && passed.wrappedValue == 3)
        let constant = PassedBinding.constant("x")
        constant.wrappedValue = "y"
        #expect(constant.wrappedValue == "x")
    }
}
