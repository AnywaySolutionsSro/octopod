import SwiftUI

/// A closing panel stays in the layout until its width reaches zero. The same
/// animation moves the sidebar, sessions list, inspector and Alfred's goals column.
struct PanelMotion: Equatable {
    private(set) var isOpen: Bool
    private(set) var isMoving = false
    private(set) var generation = 0

    init(isOpen: Bool) {
        self.isOpen = isOpen
    }

    /// The panel and sidebar share a curve so their edges move in step.
    /// Under Reduce Motion the panel switches immediately.
    static func animation(reduceMotion: Bool) -> Animation? {
        Motion.sidebar(reduceMotion: reduceMotion)
    }

    /// Number each move so a reversal can ignore its predecessor's completion.
    mutating func begin() -> Int {
        generation += 1
        isMoving = true
        return generation
    }

    /// The panel's new place.
    mutating func place(open: Bool) {
        isOpen = open
    }

    /// The move numbered `generation` settled. An older move, overtaken by a newer one,
    /// settles nothing.
    mutating func settle(_ generation: Int) {
        if generation == self.generation {
            isMoving = false
        }
    }

    /// Under Reduce Motion the panel switches in a single update.
    @MainActor static func move(_ motion: Binding<PanelMotion>, to open: Bool, animation: Animation?) {
        guard motion.wrappedValue.isOpen != open else { return }
        let generation = motion.wrappedValue.begin()
        guard let animation else {
            motion.wrappedValue.place(open: open)
            motion.wrappedValue.settle(generation)
            return
        }
        withAnimation(animation, completionCriteria: .removed) {
            motion.wrappedValue.place(open: open)
        } completion: {
            motion.wrappedValue.settle(generation)
        }
    }
}

extension EnvironmentValues {
    /// Pause automatic scroll corrections while layout rewraps the conversation.
    @Entry var conversationResizing = false
}

extension View {
    /// A window drag and several panels can overlap. Only the last one to
    /// finish lets a following list correct the lazy stack's height estimate.
    func conversationResizing(_ moving: Bool) -> some View {
        transformEnvironment(\.conversationResizing) { $0 = $0 || moving }
    }
}
