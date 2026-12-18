import SwiftUI

/// A keyboard command can select an item that a lazy stack hasn't built yet.
/// The reader belongs to the enclosing scroll view, so the target doesn't
/// need to be on screen to receive the request.
private struct RevealCard: ViewModifier {
    let store: AssistantCardStore
    let surface: CardSurface
    let contains: (UUID) -> Bool

    private var message: UUID? {
        guard store.focusedSurface == surface, let id = store.focused else { return nil }
        // A board shortcut can focus a cached brief before its project loads.
        guard let target = store.record(id: id)?.messageId, contains(target) else { return nil }
        return target
    }

    func body(content: Content) -> some View {
        ScrollViewReader { reader in
            content
                .task(id: message) {
                    // Let the scroll view register newly arrived messages
                    // before asking it to reveal a card from the board.
                    guard let message else { return }
                    await Task.yield()
                    if !Task.isCancelled { reader.scrollTo(message) }
                }
        }
    }
}

private struct RevealSuggestion: ViewModifier {
    let store: SuggestionsStore?

    private var selected: String? {
        guard let store, store.hasKeyboard else { return nil }
        return store.selection
    }

    func body(content: Content) -> some View {
        ScrollViewReader { reader in
            content
                .onChange(of: selected, initial: true) { _, target in
                    if let target { reader.scrollTo(target) }
                }
                .onChange(of: store?.armed) { _, target in
                    // The command appeared below the row. Include it in the viewport.
                    if let target { reader.scrollTo(target) }
                }
        }
    }
}

extension View {
    func revealFocusedCard<Message: Identifiable>(
        _ store: AssistantCardStore, on surface: CardSurface, among messages: [Message]
    ) -> some View where Message.ID == UUID {
        modifier(RevealCard(store: store, surface: surface) { id in messages.contains { $0.id == id } })
    }

    func revealSelectedSuggestion(_ store: SuggestionsStore?) -> some View {
        modifier(RevealSuggestion(store: store))
    }
}

/// Leave the end of each discussion in ordinary layout. A lazy stack can
/// reach its estimated bottom before it has created the last few messages.
/// Keep a visible row under the same ForEach while the following messages
/// arrive, so its picker, selection and horizontal scroll position survive.
struct ThreadHistory<Message: Identifiable, Row: View>: View {
    let messages: [Message]
    @ViewBuilder let row: (Message) -> Row

    // Read only on a subsequent update. Scrolling does not invalidate the thread.
    private final class Visible {
        var ids: Set<Message.ID> = []
    }
    @State private var visible = Visible()

    var body: some View {
        let older = messages.dropLast(2)
        let split = older.firstIndex { visible.ids.contains($0.id) } ?? older.endIndex
        if split > 0 {
            LazyVStack(alignment: .leading, spacing: Metrics.md) {
                ForEach(messages[..<split], content: row)
            }
        }
        ForEach(messages[split...]) { message in
            row(message)
                .onScrollVisibilityChange(threshold: 0.001) { shown in
                    if shown {
                        visible.ids.insert(message.id)
                    } else {
                        visible.ids.remove(message.id)
                    }
                }
                .onDisappear { visible.ids.remove(message.id) }
        }
    }
}
