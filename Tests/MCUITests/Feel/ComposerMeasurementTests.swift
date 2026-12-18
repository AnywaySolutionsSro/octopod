import AppKit
import Testing
@testable import MCUI

@MainActor
@Suite(.testWindows, .serialized)
struct ComposerMeasurementTests {
    /// An empty editor is the common case when changing sessions. Across
    /// widths it needs just the font's minimum height, no second text layout.
    @Test func emptyEditorsOnlyMeasureTheMinimum() throws {
        let editor = ComposerTextView.make(font: ComposerEditor.font, width: 400, height: 20)
        let storage = try #require(editor.textStorage)
        let before = storage.layoutManagers.count
        let line = try #require(editor.layoutManager).defaultLineHeight(for: ComposerEditor.font)
        for width: CGFloat in [1, 200, 400, 600] {
            #expect(ComposerTextView.fit(editor, width: width, lines: 2...10) == (2 * line).rounded(.up))
        }
        #expect(storage.layoutManagers.count == before)
        editor.string = "One\nTwo"
        #expect(ComposerTextView.fit(editor, width: 400, lines: ComposerEditor.lines) == (2 * line).rounded(.up))
        let wraps = editor.rewrapCount
        editor.string = ""
        #expect(ComposerTextView.fit(editor, width: 500, lines: ComposerEditor.lines) == line.rounded(.up))
        #expect(editor.rewrapCount == wraps)
    }

    /// The sizing pass may lay out a prefix. The real text view must still
    /// keep the full draft and selection. A different line limit at the same
    /// width needs a fresh measurement.
    @Test func measuringOnlyWrapsTheLinesThatCanChangeTheHeight() throws {
        let editor = ComposerTextView.make(font: ComposerEditor.font, width: 400, height: 20)
        let layout = try #require(editor.layoutManager)
        let storage = try #require(editor.textStorage)
        let line = layout.defaultLineHeight(for: ComposerEditor.font)
        let draft = String(repeating: "A line of text.\n", count: 800)
        editor.string = draft
        let selection = NSRange(location: draft.utf16.count - 5, length: 4)
        editor.setSelectedRange(selection)
        for width: CGFloat in [400, 370, 340, 400] {
            let height = ComposerTextView.fit(editor, width: width, lines: ComposerEditor.lines)
            #expect(height == (10 * line).rounded(.up))
            let measuring = try #require(storage.layoutManagers.first { $0 !== layout })
            let container = try #require(measuring.textContainers.first)
            let measured = measuring.glyphRange(for: container)
            #expect(measured.length > 0 && measured.length <= "A line of text.\n".utf16.count * 10)
            #expect(editor.selectedRange() == selection)
            #expect(editor.string == draft)
        }
        #expect(ComposerTextView.fit(editor, width: 400, lines: 1...14) == (14 * line).rounded(.up))
        editor.string = "One\nTwo\nThree"
        #expect(ComposerTextView.fit(editor, width: 400, lines: 1...14) == (3 * line).rounded(.up))
    }

    /// Compare the capped height with TextKit's full layout for line breaks,
    /// fallback glyphs and wrapping. The last line can exceed the remaining
    /// space even when the previous lines fit.
    @Test func measuredHeightMatchesTheFullDraft() throws {
        let editor = ComposerTextView.make(font: ComposerEditor.font, width: 400, height: 20)
        let layout = try #require(editor.layoutManager)
        let container = try #require(editor.textContainer)
        let line = layout.defaultLineHeight(for: ComposerEditor.font)
        for text in ["one\n", "a\nb\nc", "e\u{301} / 🐙\n\n🙂", String(repeating: "abc 你好 👩‍💻 ", count: 100)] {
            editor.string = text
            for width: CGFloat in [90, 421, 620] {
                editor.setFrameSize(CGSize(width: width, height: 200))
                layout.ensureLayout(for: container)
                let full = layout.usedRect(for: container).height
                for maximum in [1, 3, 10, 100] {
                    let height = ComposerTextView.fit(editor, width: width, lines: 1...maximum)
                    #expect(height == min(max(full, line), line * CGFloat(maximum)).rounded(.up))
                }
            }
        }
    }
}
