import AppKit
import MCProtocol
import SwiftUI

/// The Thread, always docked on the right of the project page: the chat and its cards,
/// scrolled to the newest, with the composer below. Until the supervisor is set up it says
/// where to do that instead. It is never narrower than `CardTextLayout.minColumnWidth`.
struct ProjectThreadColumn: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        if model.offersSharedAlfred {
            VStack(spacing: Metrics.sm) {
                Picker("Conversation", selection: Binding(
                    get: { page.showsProjectThread }, set: model.chooseProjectThread
                )) {
                    Text("Alfred").tag(false)
                    Text("Project thread").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Alfred follows you across Octopod. Project thread keeps discussions and cards for this project.")
                if page.showsProjectThread {
                    projectConversation
                } else {
                    SupervisorPanel(model: model, panel: model.supervisorPanel, isDocked: true)
                }
            }
        } else {
            projectConversation
        }
    }

    @ViewBuilder private var projectConversation: some View {
        if page.isNotConfigured {
            SupervisorNotConfigured()
        } else {
            VStack(spacing: Metrics.md) {
                ScrollView {
                    ProjectThreadView(model: model, page: page)
                        .padding(.horizontal, Metrics.xxs)
                }
                .scrollIndicators(.never)
                .defaultScrollAnchor(.bottom)
                .revealFocusedCard(model.assistantCards, on: .project, among: page.thread)
                ThreadComposer(model: model, page: page)
            }
            .frame(minWidth: CardTextLayout.minColumnWidth)
        }
    }
}

/// The discussion with the supervisor: your messages on the right in the accent tint, the
/// supervisor's in the reading column, as in the session view. A session the
/// supervisor proposes follows its message as a card the user may start.
struct ProjectThreadView: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.md) {
            HStack {
                SectionLabel(title: "Thread")
                Spacer(minLength: Metrics.sm)
                NewConversationButton(model: model, thread: page.projectPath)
            }
            .padding(.horizontal, Metrics.xs)
            if page.thread.isEmpty {
                Text("Ask the supervisor anything about this project, or Discuss an idea.")
                    .font(Typography.secondary)
                    .foregroundStyle(Palette.textTertiary)
                    .padding(.horizontal, Metrics.xs)
            }
            ThreadHistory(messages: page.thread) { message in
                // One row per message, including all its actions.
                VStack(alignment: .leading, spacing: Metrics.md) {
                    ThreadBubble(message: message, about: page.idea(message.ideaId)?.title)
                    if let proposal = message.proposal {
                        ProposalCard(
                            model: model, messageId: message.id, proposal: proposal,
                            ideaTitle: page.idea(proposal.ideaId)?.title)
                            .padding(.trailing, Metrics.xxl)
                    }
                    if let proposal = message.logoProposal {
                        LogoProposalCard(model: model, messageId: message.id, proposal: proposal)
                            .padding(.trailing, Metrics.xxl)
                    }
                    if let proposal = message.cleanup {
                        CleanupProposalCard(model: model, messageId: message.id, proposal: proposal)
                            .padding(.trailing, Metrics.xxl)
                    }
                    if let proposal = message.replyProposal {
                        ReplyProposalCard(model: model, messageId: message.id, proposal: proposal)
                            .padding(.trailing, Metrics.xxl)
                    }
                    if let card = model.assistantCard(messageId: message.id, action: message.action) {
                        AssistantCard(model: model, messageId: message.id, kind: card, surface: .project)
                            .padding(.trailing, Metrics.xxl)
                    } else if !ThreadActionCards.kinds(message.actions, surface: .project).isEmpty {
                        ThreadActionCards(model: model, messageId: message.id, proposals: message.actions, surface: .project)
                            .padding(.trailing, Metrics.xxl)
                    }
                }
            }
            if let draft = model.threadStreams.draft(for: page.projectPath) {
                ThreadDraftRow(draft: draft)
            }
        }

    }
}

struct ThreadBubble: View {
    let message: ThreadBubbleModel
    @Environment(\.renderProbe) private var probe
    /// The title of the idea the message is about, while it is on the page.
    let about: String?

    private var isUser: Bool { message.role == .user }

    var body: some View {
        let _ = probe?.note(.projectMessage)
        HStack(spacing: 0) {
            if isUser {
                Spacer(minLength: Metrics.xxl * 2)
            }
            VStack(alignment: isUser ? .trailing : .leading, spacing: Metrics.xs) {
                if let about {
                    Label {
                        Text(verbatim: about).lineLimit(1)
                    } icon: {
                        Image(systemName: "lightbulb")
                    }
                    .font(Typography.small)
                    .foregroundStyle(Palette.textTertiary)
                }
                let body = ProjectMarkdown(
                    text: message.body, font: Typography.body, color: Palette.textPrimary, rendersMarkdown: !isUser)
                if isUser {
                    body
                        .padding(.horizontal, Metrics.lg)
                        .padding(.vertical, Metrics.md)
                        .flatLayer(BubbleShape.user(), fill: Palette.accentSoft, stroke: Palette.accent.opacity(0.25))
                } else {
                    body
                }
            }
        }
    }
}

/// The thread composer: a multi-line editor (Return sends, Shift-Return a new line), the
/// idea being discussed, Ask for ideas and Send. It floats, like the session composer.
struct ThreadComposer: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sm + 2) {
            ZStack(alignment: .topLeading) {
                if page.draft.isEmpty {
                    Text(verbatim: Self.placeholder(page))
                        .font(Typography.body)
                        .foregroundStyle(Palette.textTertiary)
                        .allowsHitTesting(false)
                }
                ThreadEditor(model: model, page: page, focusToken: page.composerFocusToken)
                    .frame(height: 44)
            }
            if let idea = page.discussingIdea {
                discussing(idea)
            }
            HStack(spacing: Metrics.sm) {
                Button(action: askForIdeas) {
                    PillLabel(title: "Ask for ideas", symbol: "sparkles", key: nil)
                }
                .buttonStyle(PillStyle(kind: .outline))
                .fixedSize()
                .disabled(!model.canRefreshProject)
                Spacer(minLength: Metrics.sm)
                Button(action: send) {
                    PillLabel(title: "Send", symbol: nil, key: "↩")
                }
                .buttonStyle(PillStyle(kind: .primary))
                .disabled(!model.canSendThreadMessage)
            }
        }
        .padding(.horizontal, Metrics.lg)
        .padding(.vertical, Metrics.md + 2)
        .flatLayer(RoundedRectangle(cornerRadius: Metrics.layerRadius, style: .continuous), floating: true)
    }

    private func discussing(_ idea: IdeaCardModel) -> some View {
        HStack(spacing: Metrics.xs) {
            Image(systemName: "bubble.left").font(.system(size: 9, weight: .bold))
            Text(verbatim: idea.title)
                .font(Typography.small.weight(.semibold))
                .lineLimit(1)
            Button(action: stopDiscussing) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .help("Stop discussing this idea")
        }
        .foregroundStyle(Palette.accent)
        .padding(.horizontal, Metrics.sm)
        .padding(.vertical, 5)
        .background(Palette.accentSoft, in: Capsule())
    }

    static func placeholder(_ page: ProjectPageStore) -> String {
        if !page.allowsWork {
            return "The supervisor is stopped for this month."
        }
        return page.discussingIdea == nil ? "Ask the supervisor about this project…" : "What do you think of this idea?"
    }

    func askForIdeas() {
        model.requestIdeas()
    }

    func send() {
        model.sendThreadMessage()
    }

    func stopDiscussing() {
        page.stopDiscussing()
    }
}

/// The composer's AppKit text view: SwiftUI's fields cannot tell Return from Shift-Return.
struct ThreadEditor: NSViewRepresentable {
    let model: AppModel
    let page: ProjectPageStore
    let focusToken: Int

    func makeCoordinator() -> ThreadEditorCoordinator {
        ThreadEditorCoordinator(model: model, page: page)
    }

    func makeNSView(context: Context) -> NSScrollView {
        PromptEditor.scrollView(around: context.coordinator.textView)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.model = model
        context.coordinator.page = page
        context.coordinator.sync(focusToken: focusToken)
    }
}

/// Keeps the text view and the page's draft in step: Return sends, Shift-Return inserts a
/// line, Escape hands the keyboard back. A new focus token moves the keyboard here.
@MainActor
final class ThreadEditorCoordinator: NSObject, NSTextViewDelegate {
    var model: AppModel
    var page: ProjectPageStore
    let textView: PromptTextView
    private(set) var focusToken: Int

    init(model: AppModel, page: ProjectPageStore) {
        self.model = model
        self.page = page
        textView = ComposerTextView.make(font: NSFont.systemFont(ofSize: 13), width: 360, height: 60)
        focusToken = page.composerFocusToken
        super.init()
        textView.string = page.draft
        textView.delegate = self
        // Weak: the text view can outlive its coordinator, and report focus as it goes.
        textView.onFocusChange = { [weak self] focused in
            self?.model.setEditing(.threadMessage, focused)
        }
        // ⌥↑ / ⌥↓: the keyboard moves to the thread's proposal cards.
        textView.onOptionArrow = { [weak self] key in
            self?.model.threadKey(key, on: .project) ?? false
        }
    }

    /// Shows the page's draft (it is cleared after a send) and takes the keyboard when asked.
    func sync(focusToken token: Int) {
        if textView.string != page.draft {
            textView.string = page.draft
        }
        guard token != focusToken else { return }
        focusToken = token
        textView.window?.makeFirstResponder(textView)
    }

    func textDidChange(_ notification: Notification) {
        page.draft = textView.string
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        perform(selector, shift: NSApp?.currentEvent?.modifierFlags.contains(.shift) == true)
    }

    func perform(_ selector: Selector, shift: Bool) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)) where shift:
            textView.insertNewlineIgnoringFieldEditor(nil)
        case #selector(NSResponder.insertNewline(_:)):
            model.sendThreadMessage()
            sync(focusToken: focusToken)
        case #selector(NSResponder.cancelOperation(_:)) where model.stopSupervisorTurn(in: page.projectPath):
            // The Supervisor was answering: Escape stopped its turn, and the keyboard stays.
            break
        case #selector(NSResponder.cancelOperation(_:)):
            // While still editing, Escape only hands the keyboard back; the page stays.
            _ = model.perform(.cancel)
            textView.window?.makeFirstResponder(nil)
        default:
            return false
        }
        return true
    }
}
