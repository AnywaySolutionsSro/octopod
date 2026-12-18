import Foundation
import MCHost

/// What keeps a fixture benchmark (`--benchmark-fixture`, the Studio loop) away from
/// everything of the owner's: it gets settings of its own, emptied at launch, and none of
/// the parts that reach the system (notifications, login item, updater, relaunch agent, SSH
/// keys, offline cache, logs, Finder), and its host folder is a temporary one that nothing
/// opens, since no role starts (`AppShell.startFixture`).
public enum BenchmarkIsolation {
    /// The fixture run's settings domain: never the app's own.
    public static let defaultsSuite = "app.missioncontrol.octopod-benchmark"

    /// The fixture run's settings, emptied.
    public static func freshDefaults(suite: String = defaultsSuite) -> UserDefaults {
        // nil only for the app's own bundle id or the global domain, which `suite` never is;
        // falling back to the standard defaults would reach the owner's settings.
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// Launch options whose host folder is `root` (a temporary folder nothing creates): the
    /// standard folder, and its migration from the old name, are never touched.
    public static func launchOptions(root: URL) -> LaunchOptions {
        LaunchOptions(hostOnly: false, hostRoot: root)
    }

    /// `FileManager`'s temporary folder, one per process.
    public static func temporaryRoot(processId: Int32 = ProcessInfo.processInfo.processIdentifier) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("octopod-benchmark-\(processId)", isDirectory: true)
    }
}

extension AppEnvironment {
    /// This environment for a fixture benchmark: `defaults` for every setting, and nothing
    /// that reaches the system.
    public func isolatedForBenchmark(defaults: UserDefaults) -> AppEnvironment {
        var copy = self
        copy.store = RoleStore(defaults: defaults)
        copy.sidebarPreferences = SidebarPreferences(defaults: defaults)
        copy.sessionDefaults = SessionDefaults(defaults: defaults)
        copy.notificationCenter = nil
        copy.loginService = nil
        copy.studioAgent = nil
        copy.makeUpdater = { _ in nil }
        copy.relaunchAgent = nil
        copy.sshControlDirectory = { nil }
        copy.sweepOrphanedForwards = {}
        copy.reconnectTriggers = { nil }
        copy.offlineCache = nil
        copy.access = nil
        copy.userLogs = nil
        copy.revealer = nil
        copy.installUndoKey = { _ in nil }
        return copy
    }
}
