import Foundation
import MCProtocol
import Observation

/// A parallel limit as a setting chooses it (PAR1): no limit, or at most `n` subagents and
/// background tasks at once.
public enum ParallelChoice: Hashable, Sendable {
    case noLimit
    case limit(Int)

    /// The limit a start sends; nil for no limit.
    public var value: Int? {
        if case .limit(let limit) = self { return limit }
        return nil
    }

    /// "No limit", "4 at once".
    public var label: String {
        value.map { "\($0) at once" } ?? "No limit"
    }

    /// As kept in `UserDefaults`: 0 for no limit. Nil for a value out of range.
    init?(stored: Int) {
        if stored == 0 {
            self = .noLimit
        } else if ParallelLimit.isValid(stored) {
            self = .limit(stored)
        } else {
            return nil
        }
    }

    var stored: Int { value ?? 0 }
}

/// How many subagents and background tasks new sessions may run at once (PAR1): the default
/// (Settings › Agents), each project's own choice (the project page), and New session's
/// choice for the session being started. Kept on this Mac, like the default model. A session
/// gets its limit when it starts and keeps it; the host tells its agent.
@MainActor
@Observable
public final class ParallelLimitsModel {
    /// The limits the menus offer.
    public static let choices = [1, 2, 3, 4, 6, 8, 12, 16]

    /// The default for new sessions; `.noLimit` until the user picks one.
    public private(set) var defaultChoice: ParallelChoice = .noLimit
    /// Each project's own choice, by path; a project without one follows the default.
    public private(set) var projectChoices: [String: ParallelChoice] = [:]
    /// New session's choice for the session being started; nil follows its project.
    public var newSessionChoice: ParallelChoice?
    /// The host keeps limits (`HostFeature.parallelLimit`). Without it nothing is offered or sent.
    public internal(set) var isOffered = false

    @ObservationIgnored private var defaults: SessionDefaults?

    public init() {}

    func useDefaults(_ defaults: SessionDefaults) {
        self.defaults = defaults
        defaultChoice = defaults.parallelDefault
        projectChoices = defaults.parallelProjects
        newSessionChoice = nil
    }

    public func setDefault(_ choice: ParallelChoice) {
        defaultChoice = choice
        defaults?.save(parallelDefault: choice)
    }

    /// nil goes back to the default.
    public func setChoice(_ choice: ParallelChoice?, forProject path: String) {
        var choices = projectChoices
        choices[path] = choice
        projectChoices = choices
        defaults?.save(parallelProjects: choices)
    }

    /// What a session started in `path` gets: the project's choice, else the default.
    public func choice(forProject path: String?) -> ParallelChoice {
        path.flatMap { projectChoices[$0] } ?? defaultChoice
    }

    /// The limit a start in `path` sends: `override` (New session's), else the project's,
    /// else the default; nil for no limit, and always nil while the host does not keep limits.
    public func limit(forProject path: String?, override: ParallelChoice? = nil) -> Int? {
        guard isOffered else { return nil }
        return (override ?? choice(forProject: path)).value
    }

    // MARK: Text

    /// "Default (4 at once)": what following the default means for `path`'s menus.
    public func defaultLabel(forProject path: String?) -> String {
        "Default (" + (path.flatMap { projectChoices[$0] } ?? defaultChoice).label + ")"
    }

    /// The project menu's title: "Parallel · 4", "Parallel · No limit".
    public func projectTitle(_ path: String) -> String {
        "Parallel · " + (choice(forProject: path).value.map(String.init) ?? "No limit")
    }

    /// "2 of 4" when the session has a limit, else the count alone.
    public nonisolated static func count(_ running: Int, limit: Int?) -> String {
        limit.map { "\(running) of \($0)" } ?? "\(running)"
    }

    /// The notice for a session that runs more than its limit; nil within it. Octopod stops
    /// nothing: the agent was asked to stay within the limit, and only its own cap enforces it.
    public nonisolated static func overLimitNotice(running: Int, limit: Int?) -> String? {
        guard let limit, running > limit else { return nil }
        return "\(running) running, over this session’s limit of \(limit). Octopod stops nothing; the agent was asked to stay within it."
    }
}

/// New sessions' parallel limits (PAR1), on this Mac: the default and each project's choice.
extension SessionDefaults {
    static let parallelDefaultKey = "MissionControl.sessionParallelLimit"
    static let parallelProjectsKey = "MissionControl.projectParallelLimits"

    /// Unset or out of range reads as no limit.
    var parallelDefault: ParallelChoice {
        ParallelChoice(stored: defaults.integer(forKey: Self.parallelDefaultKey)) ?? .noLimit
    }

    func save(parallelDefault choice: ParallelChoice) {
        defaults.set(choice.stored, forKey: Self.parallelDefaultKey)
    }

    /// Each project's choice; entries that are not a stored choice are left out.
    var parallelProjects: [String: ParallelChoice] {
        let stored = defaults.dictionary(forKey: Self.parallelProjectsKey) ?? [:]
        return stored.compactMapValues { ($0 as? Int).flatMap(ParallelChoice.init(stored:)) }
    }

    func save(parallelProjects choices: [String: ParallelChoice]) {
        defaults.set(choices.mapValues(\.stored), forKey: Self.parallelProjectsKey)
    }
}
