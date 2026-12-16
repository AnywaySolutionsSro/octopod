import Foundation
import MCProtocol
import SwiftUI
import Testing
@testable import MCUI

/// PAR1 in the client: the default, each project's choice and New session's, what a start
/// sends, and how a session's limit is shown.
@MainActor
@Suite(.snapshots(record: .missing))
struct ParallelLimitTests {
    let sent = SentMessages()
    let scratch = ScratchDefaults()

    func makeModel(offered: Bool = true) -> AppModel {
        let sent = sent
        let model = Models.typical()
        model.onSend = { sent.record($0) }
        model.useSessionDefaults(SessionDefaults(defaults: scratch.defaults))
        model.apply(hostFeatures: offered ? [.parallelLimit] : [])
        return model
    }

    /// The `parallelLimit` of the last start or resume sent.
    var lastLimit: Int?? {
        switch sent.all.last {
        case .startSession(_, _, _, _, _, _, _, _, _, _, let limit)?: limit
        case .resumeConversation(_, _, _, _, _, _, _, let limit)?: limit
        default: nil
        }
    }

    // MARK: Choices and defaults

    @Test func aChoiceReadsAsItIsStored() {
        #expect(ParallelChoice(stored: 0) == .noLimit)
        #expect(ParallelChoice(stored: 4) == .limit(4))
        #expect(ParallelChoice(stored: 17) == nil)
        #expect(ParallelChoice(stored: -2) == nil)
        #expect(ParallelChoice.limit(4).stored == 4 && ParallelChoice.noLimit.stored == 0)
        #expect(ParallelChoice.limit(4).label == "4 at once" && ParallelChoice.noLimit.label == "No limit")
        #expect(ParallelChoice.noLimit.value == nil)
    }

    @Test func theDefaultsAreKeptOnThisMac() {
        let defaults = SessionDefaults(defaults: scratch.defaults)
        #expect(defaults.parallelDefault == .noLimit)
        defaults.save(parallelDefault: .limit(6))
        #expect(defaults.parallelDefault == .limit(6))
        scratch.defaults.set(99, forKey: SessionDefaults.parallelDefaultKey)
        #expect(defaults.parallelDefault == .noLimit)
        defaults.save(parallelProjects: ["/a": .limit(2), "/b": .noLimit])
        #expect(defaults.parallelProjects == ["/a": .limit(2), "/b": .noLimit])
        scratch.defaults.set(["/a": 3, "/c": 40, "/d": "x"], forKey: SessionDefaults.parallelProjectsKey)
        #expect(defaults.parallelProjects == ["/a": .limit(3)])
    }

    @Test func aProjectFollowsTheDefaultUntilItChoosesItsOwn() {
        let model = makeModel()
        let parallel = model.parallel
        #expect(parallel.choice(forProject: "/p") == .noLimit)
        parallel.setDefault(.limit(4))
        #expect(parallel.choice(forProject: "/p") == .limit(4))
        #expect(parallel.choice(forProject: nil) == .limit(4))
        parallel.setChoice(.limit(2), forProject: "/p")
        #expect(parallel.limit(forProject: "/p") == 2)
        #expect(parallel.limit(forProject: "/p", override: .noLimit) == nil)
        #expect(parallel.limit(forProject: "/q") == 4)
        #expect(parallel.projectTitle("/p") == "Parallel · 2")
        #expect(parallel.defaultLabel(forProject: "/p") == "Default (2 at once)")
        #expect(parallel.defaultLabel(forProject: nil) == "Default (4 at once)")
        parallel.setChoice(.noLimit, forProject: "/p")
        #expect(parallel.projectTitle("/p") == "Parallel · No limit")
        parallel.setChoice(nil, forProject: "/p")
        #expect(parallel.projectChoices["/p"] == nil)
        // Read again from the same defaults: the choices were kept.
        let again = ParallelLimitsModel()
        parallel.setChoice(.limit(8), forProject: "/r")
        again.useDefaults(SessionDefaults(defaults: scratch.defaults))
        #expect(again.defaultChoice == .limit(4) && again.projectChoices == ["/r": .limit(8)])
    }

    @Test func aHostThatKeepsNoLimitsIsSentNone() {
        let model = makeModel(offered: false)
        model.parallel.setDefault(.limit(4))
        #expect(model.parallel.limit(forProject: "/p") == nil)
        model.startSession(projectPath: "/p", prompt: "go")
        #expect(lastLimit == .some(nil))
    }

    // MARK: Starts

    @Test func aStartSendsTheSessionsThenTheProjectsThenTheDefaultLimit() {
        let model = makeModel()
        model.parallel.setDefault(.limit(4))
        model.startSession(projectPath: "/p", prompt: "go")
        #expect(lastLimit == 4)
        model.parallel.setChoice(.limit(2), forProject: "/p")
        model.startSession(projectPath: "/p", prompt: "go")
        #expect(lastLimit == 2)
        model.startSession(projectPath: "/p", prompt: "go", parallelChoice: .noLimit)
        #expect(lastLimit == .some(nil))
    }

    @Test func newSessionOffersItsOwnChoiceAndForgetsItNextTime() {
        let model = makeModel()
        model.parallel.setDefault(.limit(4))
        model.beginNewSession()
        let path = model.newSessionProjectPath
        #expect(model.newSessionOptionsSummary.hasSuffix(" · 4 at once"))
        ParallelOptionRow(parallel: model.parallel, projectPath: path).choose("8")
        #expect(model.parallel.newSessionChoice == .limit(8))
        #expect(model.newSessionOptionsSummary.hasSuffix(" · 8 at once"))
        model.newSessionPrompt = "Split the tests"
        model.submitNewSession()
        #expect(lastLimit == 8)
        model.beginNewSession()
        #expect(model.parallel.newSessionChoice == nil)
        ParallelOptionRow(parallel: model.parallel, projectPath: path).choose(ParallelOptionRow.none)
        #expect(model.parallel.newSessionChoice == .noLimit)
        #expect(!model.newSessionOptionsSummary.contains("at once"))
        ParallelOptionRow(parallel: model.parallel, projectPath: path).choose(nil)
        #expect(model.parallel.newSessionChoice == nil)
    }

    @Test func aResumeCarriesTheLimitToo() {
        let model = makeModel()
        model.parallel.setChoice(.limit(3), forProject: "/p")
        model.resume(projectPath: "/p", agent: .claude, conversationId: "c", mode: .rules)
        #expect(lastLimit == 3)
        model.resume(projectPath: "/p", agent: .claude, conversationId: "c", mode: .rules, parallelChoice: .limit(6))
        #expect(lastLimit == 6)
    }

    // MARK: Menus

    @Test func theMenusSetWhatTheyShow() {
        let model = makeModel()
        ParallelDefaultRow(parallel: model.parallel).choose(.limit(12))
        #expect(model.parallel.defaultChoice == .limit(12))
        ParallelDefaultRow(parallel: model.parallel).choose(nil)
        #expect(model.parallel.defaultChoice == .noLimit)
        ProjectParallelMenu(parallel: model.parallel, projectPath: "/p").choose(.limit(1))
        #expect(model.parallel.projectChoices["/p"] == .limit(1))
        var chosen: [ParallelChoice?] = []
        let menu = ParallelMenu(title: "t", defaultTitle: nil, help: "h") { chosen.append($0) }
        menu.choice(3).pick()
        #expect(chosen == [.limit(3)])
    }

    // MARK: A session's limit

    @Test func aSessionsLimitComesFromItsLifecycle() {
        let model = makeModel()
        #expect(model.parallelLimit(of: "s1") == nil)
        model.apply(.sessionLifecycle(SessionLifecycleState(
            sessionId: "s1", needsLogin: false, model: nil, effort: nil, restartAvailable: false, busy: false, parallelLimit: 4)))
        #expect(model.parallelLimit(of: "s1") == 4)
    }

    @Test func runningWorkIsCountedAgainstTheLimit() {
        #expect(RunningAgentsChip.tone(5, limit: 4) == .danger)
        #expect(RunningAgentsChip.tone(4, limit: 4) == .accent && RunningAgentsChip.tone(9, limit: nil) == .accent)
        #expect(ParallelOptionRow.selectedId(nil) == nil)
        #expect(ParallelOptionRow.selectedId(.noLimit) == ParallelOptionRow.none)
        #expect(ParallelOptionRow.selectedId(.limit(3)) == "3")
        #expect(RunningAgentsChip.text(1, limit: nil) == "1 agent")
        #expect(RunningAgentsChip.text(3, limit: nil) == "3 agents")
        #expect(RunningAgentsChip.text(2, limit: 4) == "2 of 4 agents")
        #expect(RunningAgentsChip.text(1, limit: 1) == "1 of 1 agent")
        #expect(RunningAgentsChip.help(2, limit: 4).hasPrefix("2 agents running · at most 4 at once"))
        #expect(InspectorAgentsSection.count(rows: 3, running: 2, limit: 4) == "2 of 4 running")
        #expect(InspectorAgentsSection.count(rows: 3, running: 2) == "2 running")
        #expect(InspectorAgentsSection.count(rows: 3, running: 0, limit: 4) == "3")
        #expect(ParallelLimitsModel.overLimitNotice(running: 4, limit: 4) == nil)
        #expect(ParallelLimitsModel.overLimitNotice(running: 5, limit: nil) == nil)
        let notice = ParallelLimitsModel.overLimitNotice(running: 5, limit: 4) ?? ""
        #expect(notice.contains("over this session’s limit of 4") && notice.contains("stops nothing"))
    }

    // MARK: Views

    @Test func theParallelControls() {
        let model = makeModel()
        model.parallel.setDefault(.limit(4))
        model.parallel.setChoice(.limit(2), forProject: "/p")
        model.parallel.newSessionChoice = .limit(8)
        let view = Canvas(alignment: .top) {
            VStack(alignment: .leading, spacing: 16) {
                ParallelDefaultRow(parallel: model.parallel)
                ProjectParallelMenu(parallel: model.parallel, projectPath: "/p")
                ParallelOptionRow(parallel: model.parallel, projectPath: "/p")
                OverLimitNote(notice: ParallelLimitsModel.overLimitNotice(running: 5, limit: 4))
            }
            .frame(width: 520)
        }
        assertAppearances(of: view, size: CGSize(width: 600, height: 300), named: "parallel-controls")
    }

    @Test func theProjectMenuIsHiddenFromAHostWithoutLimits() {
        let model = makeModel(offered: false)
        let view = Canvas(alignment: .top) {
            HStack { ProjectParallelMenu(parallel: model.parallel, projectPath: "/p"); Text("Ports") }
        }
        assertAppearances(of: view, size: CGSize(width: 200, height: 60), named: "parallel-hidden")
    }
}
