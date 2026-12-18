import Foundation
import Testing
@testable import MCProtocol

struct ReleaseOfferTests {
    @Test func aFailedUpdateDigestCannotCreateAConfirmation() {
        let item = Suggestion(id: "tool", kind: .brewFormula, subject: "tool", projectPath: nil,
                              title: "Tool", detail: "", urgency: .info, facts: "1 → 2",
                              action: .runUpdate(command: ["brew", "upgrade", "tool"]), firstSeen: .now)
        #expect(ManagerUpdates(.formulae, from: [item]) != nil)
        let failed = ManagerUpdates(.formulae, from: [item], only: nil, allPages: false) { _ in
            throw CocoaError(.fileWriteUnknown)
        }
        #expect(failed == nil)
    }

    @Test func emptyAssignmentIsRejectedAndUpdateLabelsIdentifyTheirSource() {
        #expect(ManagerTask.listEntry(project: "demo", agent: .claude, line: " \t ", index: 0) == nil)
        #expect(ManagerOffer.update(.formulae).label == "Review Homebrew formulae…")
        #expect(ManagerOffer.update(.npm).label == "Review npm updates…")
    }
}
