import MCProtocol
import SwiftUI

struct AlfredMemorySection: View {
    let state: ManagerState
    let send: (ManagerCommand) -> Void
    @State private var draft = ""
    @State private var project: UUID?
    @State private var editing: (text: String, info: AlfredMemoryInfo)?
    @State private var submitted: (text: String, project: UUID?)?

    private var allowed: Bool { state.authority(.learn) != .forbidden }
    private var projects: [StudioResource] {
        state.inventory?.resources.filter { $0.status == .managed && $0.provider } ?? []
    }

    /// A correction keeps its original scope even if the picker previously held a different one.
    private var scope: UUID? {
        if let editing { return editing.info.project }
        return project
    }

    private var scopeUnavailable: Bool {
        guard let scope else { return false }
        return !projects.contains { $0.id == scope }
    }

    private var correctionIndex: Int? {
        guard let editing, state.memoryInfo(for: editing.text)?.source == editing.info.source else { return nil }
        return state.learned.firstIndex(of: editing.text)
    }

    private var change: ManagerCommand? {
        guard !scopeUnavailable, draft != editing?.text, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.utf8.count <= 500, !draft.contains(where: \.isNewline) else { return nil }
        if editing != nil { return correctionIndex.map { .correctMemory($0, draft) } }
        if let project { return .rememberFor(project, draft) }
        return .remember(draft)
    }

    var body: some View {
        Section("Alfred’s voice") {
            Text("Tell Alfred “less sarcasm”, “be more direct” or “give me more detail”. Each changes one preference. Approvals and incidents stay literal.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Reset personality") { send(.resetVoice) }
        }
        Section("Agreements and preferences") {
            if !allowed {
                Text("Learning is off. Alfred won’t use these memories. You can still forget them.")
            }
            ForEach(state.learned, id: \.self) { text in
                row(text)
            }
            if allowed {
                if let editing {
                    LabeledContent("Correcting · \(state.memoryScope(for: editing.text))") { Text(verbatim: editing.text) }
                    if correctionIndex == nil {
                        Text("This memory changed. Cancel and select it again.").foregroundStyle(.secondary)
                    } else if scopeUnavailable {
                        Text("This project is unavailable for memory.").foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Remember for", selection: $project) {
                        Text("All projects").tag(UUID?.none)
                        ForEach(projects) { item in
                            Text(verbatim: item.path).tag(Optional(item.id))
                        }
                        if scopeUnavailable {
                            Text("Project unavailable").tag(project).disabled(true)
                        }
                    }
                }
                TextField("Preference or agreement", text: $draft)
                    .onChange(of: state.learned, confirmSubmission)
                HStack {
                    Button(editing == nil ? "Remember" : "Save correction") {
                        if let change {
                            submitted = (draft, scope)
                            send(change)
                        }
                    }
                    .disabled(change == nil)
                    if editing != nil {
                        Button("Cancel", action: reset)
                    }
                }
            }
            Text("Pinned memories are considered on every chat in scope. Forget removes the memory here. Chat history and Telegram copies are separate.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ text: String) -> some View {
        let info = state.memoryInfo(for: text)
        let pinned = info?.pinned == true
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: text).textSelection(.enabled)
            HStack {
                Text(verbatim: state.memoryScope(for: text))
                if let info {
                    Text(info.confirmed, style: .date)
                    Text(verbatim: String(info.source.uuidString.prefix(8)))
                    if info.supersedes != nil { Text("Corrected") }
                }
                Spacer()
                if let index = state.learned.firstIndex(of: text) {
                    if allowed, let info {
                        if !text.lowercased().hasPrefix("voice: ") {
                            Button(pinned ? "Unpin" : "Pin") { send(.pinMemory(index, !pinned)) }
                        }
                        Button("Correct") {
                            editing = (text, info)
                            submitted = nil
                            draft = text
                        }
                    }
                    Button("Forget") { send(.forget(index)) }
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The Studio collapses whitespace before saving. A different scope or predecessor
    /// means the same words came from a different edit.
    private func confirmSubmission(before: [String], after: [String]) {
        guard let submitted, draft == submitted.text, scope == submitted.project else { return }
        let text = draft.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !before.contains(text), after.contains(text), let info = state.memoryInfo(for: text), info.project == scope,
              editing == nil || info.supersedes == editing?.info.source else { return }
        reset()
    }

    private func reset() {
        editing = nil
        submitted = nil
        draft = ""
    }
}
