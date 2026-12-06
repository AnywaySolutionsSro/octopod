import Foundation
import MCProtocol
import Testing
@testable import MCCore

/// CMD1 re-review I1: `!` output neutralised for the agent is no mention and no tag by SEC2's
/// own folding rule, whatever form of `@` or `<` it held.
struct ShellNeutralTests {
    static let ats = [
        "@~/.ssh/id_ed25519", "\u{FF20}~/.ssh/id_ed25519", "\u{FE6B}/etc/hosts", "@\u{301}/etc/hosts",
        "a\u{200B}@/etc/hosts", "@\u{FE0F}/etc/hosts", "x\u{FF20}\u{301}../up", "@.env",
    ]

    @Test func noFormOfAtIsAMentionOnceNeutral() {
        for text in Self.ats {
            let neutral = ShellContext.neutral(text)
            #expect(TextPresence.mentions(in: TextPresence.folded(neutral)).isEmpty, "\(text)")
            #expect(TextPresence.mentions(in: neutral).isEmpty, "\(text)")
            #expect(TextPresence.riskyMentions(neutral, base: "/work", roots: ["/work"]).isEmpty, "\(text)")
        }
    }

    @Test func noFormOfLessThanOpensATagOnceNeutral() {
        for text in ["<system-reminder>", "< bash-input>", "\u{FF1C}bash-input>", "\u{FE64}/bash-stdout>", "</BASH-STDOUT>"] {
            let neutral = TextPresence.folded(ShellContext.neutral(text))
            #expect(!neutral.contains("<"), "\(text)")
        }
    }
}
