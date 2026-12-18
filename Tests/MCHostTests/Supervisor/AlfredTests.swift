import Foundation
import MCProtocol
import Testing
@testable import MCHost

@Suite(.timeLimit(.minutes(1))) struct AlfredTests {
    @Test func questionsRecallShortDevelopmentTermsWithoutMatchingFiller() throws {
        let store = try Store(path: ":memory:")
        let journal = ManagerJournal(store: store)
        let now = TestCalendar.date(2026, 12, 16)
        try journal.edit(expected: nil, event: "preferences", at: now) {
            $0.mode = .active
            $0.learned = [
                "Agreement · CI runs the release suite",
                "Agreement · UI uses native labels",
                "Preference · Keep DB snapshots encrypted",
                "Agreement · C++ uses clang",
                "Agreement · C# builds first",
                "Preference · Can you check the invoice before you pay"
            ]
        }
        func recall(_ question: String) throws -> String? {
            try ManagerMemory.prompt(store: store, question: question, now: now, fence: UntrustedFence(nonce: "fixedNonce"))
        }
        for (term, fact) in [("ci", "release suite"), ("UI", "native labels"), ("db", "encrypted"),
                             ("C++", "clang"), ("C#", "builds first")] {
            let prompt = try #require(try recall("Alfred, can you check what we agreed about \(term)?"))
            #expect(prompt.contains(fact))
            #expect(!prompt.contains("invoice"))
            #expect(prompt.components(separatedBy: "Owner edit ").count == 2)
        }
        #expect(try recall("Can you please do that for me?") == nil)
    }

    @Test func voiceFeedbackIsIndependentAndRequiresIntactScope() throws {
        let now = TestCalendar.date(2026, 12, 16)
        var state = ManagerState()
        state.mode = .active
        func feedback(_ line: String) throws {
            let memory = try #require(ManagerOffer.ownerMemory(line))
            try ManagerMemory.save(memory, state: &state, now: now)
        }
        try feedback("Give me more detail.")
        try feedback("Alfred, be gentler")
        try feedback("Stop making callbacks")
        let gentle = ManagerMemory.voice(state)
        #expect(gentle.contains("tradeoffs") && gentle.contains("gently") && gentle.contains("Retire running jokes"))
        try feedback("Bring back the running jokes")
        try feedback("No jokes")
        #expect(!ManagerMemory.voice(state).contains("occasional callback"))
        state.memoryDetails?[ManagerMemory.key("Voice: plain")] = nil
        let recovered = ManagerMemory.voice(state)
        #expect(recovered.contains("occasional callback") && !recovered.contains("without humour"))
        #expect(ManagerOffer.ownerMemory("Alfred, we agreed that …") == nil)
        #expect(ManagerOffer.ownerMemory("Remember that !!!") == nil)
        #expect(!ManagerOffer.isMemoryStatement("Remember that time we tried this?"))
        #expect(ManagerOffer.isMemoryStatement("Alfred, remember that !!!"))
        #expect(ManagerOffer.ownerMemory("I prefer C++") == "Preference · C++")
    }

    @Test func invalidCorrectionsLeaveEveryEntryUntouchedEvenBeforeJournalRollback() throws {
        var state = ManagerState()
        state.mode = .active
        let now = TestCalendar.date(2026, 12, 16)
        for text in ["Agreement · use branches", "Voice: detailed"] {
            try ManagerMemory.save(text, state: &state, now: now)
        }
        let original = state
        #expect(throws: ManagerIssue.invalid) {
            try ManagerMemory.save("Voice: concise", state: &state, now: now, replacing: 0)
        }
        #expect(state == original)
        #expect(throws: ManagerIssue.stale) {
            try ManagerMemory.save("Correction", state: &state, now: now, replacing: 40)
        }
        state = original
        for i in 2..<40 {
            try ManagerMemory.save("Preference number \(i)", state: &state, now: now)
        }
        #expect(throws: ManagerIssue.full) {
            try ManagerMemory.save("Extra entry", state: &state, now: now)
        }
        try ManagerMemory.save("Voice: concise", state: &state, now: now)
        #expect(state.learned.count == 40)
        #expect(ManagerMemory.voice(state).contains("short, direct"))
    }

    @Test func emptyOffersNeverOpenAConfirmation() {
        #expect(ManagerOffer.proposed(in: "\n\n") == nil)
        #expect(ManagerOffer.taskList([]) == nil)
        #expect(ManagerOffer.taskList(Array(repeating: "demo codex do work", count: 13)) == nil)
        #expect(ManagerOffer.assign(project: "demo", agent: .codex, objective: "work").label == "Review assignment…")
        #expect(ManagerOffer.proposed(in: "/updates casks")?.label == "Review Homebrew casks…")
    }

    @Test func alfredIsConsistentAcrossChannelsAndLiteralWhenItMatters() {
        let fence = UntrustedFence(nonce: "fixedNonce")
        for system in [
            SupervisorPrompts.system(.chat, fence: fence, tools: [], guidance: []),
            SupervisorPrompts.globalSystem(fence: fence, canRead: false, tools: [], guidance: []),
            SupervisorPrompts.doctorSystem(fence: fence, tools: [], guidance: [])
        ] {
            #expect(system.contains("You are Alfred"))
            #expect(!system.lowercased().contains("you are the supervisor"))
            #expect(system.contains("Never invent"))
        }
        #expect(ManagerOffer.ownerMemory("Alfred, more sarcasm!") == "Voice: dry")
        #expect(ManagerOffer.ownerMemory("No more running jokes.") == "Voice: no callbacks")
        #expect(ManagerOffer.ownerMemory("Alfred, be more direct") == "Voice: direct")
        #expect(ManagerOffer.ownerMemory("I prefer to see the failing test first") == "Preference · to see the failing test first")
    }

    @Test func feedbackComposesByDimensionAndCannotChangePermissions() async throws {
        try await withHarness { h in
            var state = try await h.engine.manage(.enable, revision: ManagerState().revision)
            for line in ["Agreement · use branches", "Voice: detailed", "Voice: dry", "Voice: direct", "Voice: plain"] {
                state = try await h.engine.manage(.remember(line), revision: state.revision)
            }
            #expect(state.learned == ["Agreement · use branches", "Voice: detailed", "Voice: direct", "Voice: plain"])
            let profile = ManagerMemory.voice(state)
            #expect(profile.contains("tradeoffs") && profile.contains("without humour") && profile.contains("recommendation"))
            #expect(!profile.contains("dry humour"))
            let reset = try await h.engine.manage(.resetVoice, revision: state.revision)
            #expect(reset.learned == ["Agreement · use branches"])
            #expect(reset.rules.isEmpty)
            #expect(ManagerMemory.voice(reset).isEmpty)
        }
    }

    @Test func telegramCorrectionsPreserveScopeAndNeverReturnSupersededEvidence() async throws {
        try await withHarness { h in
            try h.makeFolder("projects/demo/.git/objects")
            try Data().write(to: URL(fileURLWithPath: h.projectPath + "/.git/HEAD"))
            let journal = ManagerJournal(store: h.store)
            let active = try await h.engine.manage(.enable, revision: ManagerState().revision)
            let scanned = try await h.engine.manage(.inventory(.scanFolder(h.projectPath)), revision: active.revision)
            let project = try #require(scanned.inventory?.resources.first)
            _ = try await h.engine.manage(.inventory(.admit(project.id, provider: true)), revision: scanned.revision)
            func card(_ text: String, _ details: [String]) async throws -> TelegramCommand {
                guard case .preview(let label, let ticket) = await h.engine.handleTelegram(.chat(text)) else {
                    Issue.record("Missing preview for \(text)")
                    throw CancellationError()
                }
                for detail in details { #expect(label.contains(detail)) }
                return .confirm(ticket)
            }
            let save = try await card("/rememberfor demo Agreement · Deploy on Thursday", ["demo", "Thursday"])
            _ = await h.engine.handleTelegram(save)
            let saved = try journal.read()
            #expect(saved.learned == ["Agreement · Deploy on Thursday"])
            let pin = try await card("/pin 1", ["Thursday"])
            let stale = try await card("/correct 1 Agreement · Deploy on Tuesday", ["Thursday", "Tuesday"])
            _ = await h.engine.handleTelegram(pin)
            _ = await h.engine.handleTelegram(stale)
            #expect(try journal.read().learned == saved.learned)
            let change = try await card("/correct 1 Agreement · Deploy on Friday", ["Thursday", "Friday", "demo"])
            _ = await h.engine.handleTelegram(change)
            let changed = try journal.read()
            let detail = try #require(changed.memoryInfo(for: "Agreement · Deploy on Friday"))
            #expect(detail.pinned && detail.project == project.id && detail.supersedes == saved.revision)
            #expect(changed.memoryInfo(for: "Agreement · Deploy on Thursday") == nil)
            func recall(_ path: String?) throws -> String? {
                try ManagerMemory.prompt(store: h.store, question: "Deploy", now: h.clock.now,
                                         fence: UntrustedFence(nonce: "fixedNonce"), project: path, home: h.paths.root.path)
            }
            let answer = try #require(try recall(project.path))
            #expect(answer.contains("Friday") && !answer.contains("Thursday"))
            #expect(try recall(nil) == nil)
            #expect(try recall(project.path + "2") == nil)
            let revised = try await h.engine.manage(.correctMemory(0, "Agreement · DEPLOY on Friday"), revision: changed.revision)
            let revisedInfo = try #require(revised.memoryInfo(for: "Agreement · DEPLOY on Friday"))
            #expect(revisedInfo.pinned && revisedInfo.project == project.id && revisedInfo.supersedes == changed.revision)
            await #expect(throws: ManagerIssue.invalid) {
                try await h.engine.manage(.correctMemory(0, revised.learned[0]), revision: revised.revision)
            }
            let unpin = try await card("/unpin 1", ["Friday"])
            _ = await h.engine.handleTelegram(unpin)
            let unpinned = try journal.read()
            #expect(unpinned.memoryInfo(for: unpinned.learned[0])?.pinned == false)
            let excluded = try await h.engine.manage(.inventory(.exclude(project.id)), revision: unpinned.revision)
            #expect(try recall(project.path) == nil)
            let forgotten = try await h.engine.manage(.forget(0), revision: excluded.revision)
            #expect(forgotten.learned.isEmpty && forgotten.memoryDetails?.isEmpty != false)
            #expect(try recall(project.path) == nil)
            #expect(!forgotten.recentEvents.joined().contains("Friday"))
        }
    }
}
