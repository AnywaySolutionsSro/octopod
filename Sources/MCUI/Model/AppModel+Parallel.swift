import Foundation
import MCProtocol

/// A session's parallel limit as its host reports it (PAR1, `SessionLifecycleState`).
extension AppModel {
    /// The most subagents and background tasks session `id` may run at once; nil for none,
    /// and from a host that does not keep limits.
    public func parallelLimit(of id: String) -> Int? {
        agents.lifecycles[id]?.parallelLimit
    }
}
