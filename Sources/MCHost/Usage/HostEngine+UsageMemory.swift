import Foundation
import MCProtocol

/// Keeping each agent's last windows across restarts (`UsageMemory`, `usage.json`). Every
/// reading the engine keeps is written; `forgetUsage` writes the file without the agent, so
/// another account's numbers never come back. At start the kept readings are restored with
/// the time they were read: clients show them as old readings, not live ones. Nothing here
/// starts a probe.
extension HostEngine {
    /// Writes what is held of every agent's windows now.
    func saveUsage() {
        let entries = [AgentKind.claude, .codex].compactMap { agent -> UsageMemory.Entry? in
            guard let held = limits[agent] else { return nil }
            let windows = held.windows.prefix(UsageMemory.maxWindows).compactMap { window -> UsageMemory.Window? in
                let key = UsageState.WindowKey(agent, window)
                return UsageWindow(
                    usedPercent: window.usedPercent, resetsAt: window.resetsAt, windowMinutes: window.windowMinutes,
                    observedAt: window.observedAt, model: window.model, resetEarlyAt: usageState.earlyResets[key]
                ).map { UsageMemory.Window(window: $0, probed: usageState.probedWindows[key] == true) }
            }
            return UsageMemory.Entry(
                agent: agent, windows: windows, rejected: held.rejected, usingOverage: held.usingOverage,
                observedAt: held.observedAt)
        }
        do {
            try UsageMemory(agents: entries).save(to: paths.usageMemory)
        } catch {
            log("host: keeping the usage failed: \(error)")
        }
    }

    /// Takes back the readings the last run kept, for the agents none is held of yet.
    func restoreUsage() {
        let memory: UsageMemory?
        do {
            memory = try UsageMemory.load(from: paths.usageMemory)
        } catch {
            log("host: the kept usage could not be read; it is not known until it is read again: \(error)")
            return
        }
        for entry in memory?.agents ?? [] where entry.agent != .unknown && limits[entry.agent] == nil {
            restore(entry)
        }
    }

    private func restore(_ entry: UsageMemory.Entry) {
        let agent = entry.agent
        let windows = entry.windows.compactMap { kept -> UsageWindow? in
            let key = UsageState.WindowKey(agent, kept.window)
            usageState.probedWindows[key] = kept.probed
            if let early = kept.window.resetEarlyAt { usageState.earlyResets[key] = early }
            return UsageWindow(
                usedPercent: kept.window.usedPercent, resetsAt: kept.window.resetsAt,
                windowMinutes: kept.window.windowMinutes, observedAt: kept.window.observedAt, model: kept.window.model)
        }
        let held = AgentLimits(
            windows: windows, rejected: entry.rejected, usingOverage: entry.usingOverage, observedAt: entry.observedAt)
        limits[agent] = held
        if agent == .claude {
            let observed = Self.subscriptionUsage(held)
            if observed.fiveHourPercent != nil || observed.sevenDayPercent != nil { usage = observed }
        }
        log("host: \(agent.rawValue)'s usage as last read at \(entry.observedAt) is shown until it is read again")
    }
}
