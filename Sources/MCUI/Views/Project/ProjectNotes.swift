import MCProtocol
import SwiftUI

/// The project's notes (the Notes tab): each note the user saved, with Delete, and a field to
/// add one. Every later supervisor run of the project reads them. The list shows what the
/// host last sent; adding or deleting asks the host, and the list follows its answer.
struct ProjectNotes: View {
    let model: AppModel
    let page: ProjectPageStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sm) {
            HStack(spacing: Metrics.sm) {
                SectionLabel(title: "Notes")
                Text(verbatim: Self.count(page))
                    .font(Typography.small)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, Metrics.xs)
            VStack(alignment: .leading, spacing: Metrics.xs) {
                if page.notes.isEmpty {
                    Text("No notes yet. Add what the supervisor should always keep in mind about this project.")
                        .font(Typography.secondary)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(page.notes) { note in
                    ProjectNoteRow(model: model, note: note)
                }
                NoteField(model: model, page: page)
            }
            .padding(Metrics.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flatLayer(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
    }

    /// "3 of 20".
    static func count(_ page: ProjectPageStore) -> String {
        "\(page.noteCount) of \(SupervisorNoteLimits.maxNotes)"
    }
}

/// One saved note and its Delete.
struct ProjectNoteRow: View {
    let model: AppModel
    let note: ProjectNoteModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
            Text(verbatim: note.text)
                .font(Typography.secondary)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: delete) {
                Image(systemName: "trash")
            }
            .buttonStyle(PillStyle(kind: .quiet))
            .disabled(model.connection != .connected)
            .help("Delete this note")
        }
    }

    func delete() {
        model.deleteNote(note.id)
    }
}

/// "Add a note…": Return or Add sends it; the field empties once it is sent. When the project
/// has its twenty notes, it says so instead. Its text is the page's (`noteDraft`), so it stays
/// while the tabs change; ⌘5 asks it to take the keyboard (`noteFieldWantsKeyboard`).
struct NoteField: View {
    let model: AppModel
    @Bindable var page: ProjectPageStore
    @FocusState private var focused: Bool

    var body: some View {
        if !page.noteFieldShows {
            Chip(text: NoteSaveBlock.full.label, tone: .neutral, symbol: nil)
                .onAppear(perform: page.noteFieldTookKeyboard)
        } else {
            HStack(spacing: Metrics.sm) {
                SetupField(placeholder: "Add a note…", text: $page.noteDraft, mono: false)
                    .focused($focused)
                    .onSubmit(submit)
                    .onChange(of: focused, reportFocus)
                    .onChange(of: page.noteFieldWantsKeyboard, initial: true, takeKeyboard)
                    .onDisappear(perform: endEditing)
                Button(action: submit) {
                    Text("Add")
                }
                .buttonStyle(PillStyle(kind: .outline))
                .disabled(!Self.canAdd(page.noteDraft, in: model, page: page))
                .help("Save this note for the project; every later run reads it")
            }
        }
    }

    /// The trimmed text would be sent (`AppModel.canAddNote`).
    static func canAdd(_ text: String, in model: AppModel, page: ProjectPageStore) -> Bool {
        model.canAddNote(text.trimmingCharacters(in: .whitespacesAndNewlines), on: page)
    }

    func submit() {
        guard Self.canAdd(page.noteDraft, in: model, page: page) else { return }
        model.addNote(page.noteDraft)
        page.noteDraft = ""
    }

    /// ⌘5's request: the field takes the keyboard and the request is used up.
    func takeKeyboard() {
        guard page.noteFieldWantsKeyboard else { return }
        focused = true
        page.noteFieldTookKeyboard()
    }

    func reportFocus() {
        model.setEditing(.noteText, focused)
    }

    func endEditing() {
        model.setEditing(.noteText, false)
    }
}
