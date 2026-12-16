import MCProtocol
import SwiftUI

/// A menu of parallel limits (PAR1): "Default (…)" when the place has one to follow, then
/// "No limit" and each of `ParallelLimitsModel.choices`. Its label is a chip.
struct ParallelMenu: View {
    let title: String
    /// What following the default means here; nil where there is no default to follow.
    let defaultTitle: String?
    let help: String
    let choose: (ParallelChoice?) -> Void

    var body: some View {
        Menu {
            if let defaultTitle {
                ChoiceButton(value: nil, choose: choose) { Text(verbatim: defaultTitle) }
            }
            ChoiceButton(value: .noLimit, choose: choose) { Text(verbatim: ParallelChoice.noLimit.label) }
            ForEach(ParallelLimitsModel.choices, id: \.self, content: choice)
        } label: {
            Chip(text: title, tone: .neutral, symbol: "arrow.triangle.branch")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .accessibilityLabel(Text(verbatim: title))
    }

    func choice(_ limit: Int) -> ChoiceButton<ParallelChoice?, Text> {
        ChoiceButton(value: .limit(limit), choose: choose) { Text(verbatim: ParallelChoice.limit(limit).label) }
    }
}

/// Settings › Agents › New sessions: the default limit.
struct ParallelDefaultRow: View {
    let parallel: ParallelLimitsModel

    static let detail = "How many subagents and background tasks a new session may run at once. Octopod tells the agent "
        + "the number and asks it to split independent work up to it. A project can choose its own on its page."

    var body: some View {
        SettingsRow(title: "Parallel work", detail: Self.detail) {
            ParallelMenu(
                title: parallel.defaultChoice.label, defaultTitle: nil,
                help: "The default for new sessions; a session keeps the limit it started with", choose: choose)
        }
    }

    func choose(_ choice: ParallelChoice?) {
        parallel.setDefault(choice ?? .noLimit)
    }
}

/// The project page's header: the project's own limit, or the default.
struct ProjectParallelMenu: View {
    let parallel: ParallelLimitsModel
    let projectPath: String

    var body: some View {
        if parallel.isOffered {
            ParallelMenu(
                title: parallel.projectTitle(projectPath), defaultTitle: "Default (" + parallel.defaultChoice.label + ")",
                help: "How many subagents and background tasks new sessions in this project may run at once", choose: choose)
        }
    }

    func choose(_ choice: ParallelChoice?) {
        parallel.setChoice(choice, forProject: projectPath)
    }
}

/// New session › Options: this session's limit, or its project's. Only a host that keeps
/// limits is offered one.
struct ParallelOptionRow: View {
    let parallel: ParallelLimitsModel
    let projectPath: String?

    static let none = "none"

    var body: some View {
        if parallel.isOffered {
            OptionLine(
                title: "Parallel",
                choices: [(Self.none, ParallelChoice.noLimit.label)]
                    + ParallelLimitsModel.choices.map { (String($0), String($0)) },
                selected: Self.selectedId(parallel.newSessionChoice), onChoose: choose)
            .help(parallel.defaultLabel(forProject: projectPath) + " · applies to this session from its start")
        }
    }

    /// The chip a choice selects: nil for the default, `none` for no limit.
    static func selectedId(_ choice: ParallelChoice?) -> String? {
        guard let choice else { return nil }
        return choice.value.map(String.init) ?? none
    }

    func choose(_ id: String?) {
        parallel.newSessionChoice = id.map { Int($0).map(ParallelChoice.limit) ?? .noLimit }
    }
}

/// The inspector's notice for a session over its parallel limit: shown, never acted on.
/// Nothing for nil.
struct OverLimitNote: View {
    let notice: String?

    var body: some View {
        if let notice {
            Label {
                Text(verbatim: notice)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(Typography.small.weight(.medium))
            .foregroundStyle(Palette.warning)
            .accessibilityElement(children: .combine)
        }
    }
}
