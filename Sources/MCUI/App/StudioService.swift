import Foundation
import MCHost
import MCUpdate
import Observation
import ServiceManagement

/// Sparkle may only start a check when no service owns this bundle. The reverse
/// check in enable() also protects an in-flight download or postponed install.
@MainActor
public struct StudioUpdateGate: UpdateCheckGate {
    private let agent: (any LoginItemService)?
    public init(agent: (any LoginItemService)?) { self.agent = agent }
    public var refusal: String {
        "Stop the Studio service in Settings › General and reopen Octopod before updating."
    }
    public func mayCheck() -> Bool { agent?.status != .enabled && agent?.status != .requiresApproval }
}

/// Registration and live health are distinct. Registration hands the next run to
/// launchd. The current embedded runtime keeps its lock until normal, clean quit.
@MainActor @Observable
public final class StudioService {
    public static let plist = "app.missioncontrol.MissionControl.studio.plist"
    private let agent: any LoginItemService
    private let updater: (any Updater)?
    private let login: (any LoginItemService)?
    private(set) var status: SMAppService.Status
    private(set) var problem: String?
    private(set) var healthy = false
    @ObservationIgnored private var currentProbe: UUID?
    let link: StudioLink?
    var registered: Bool { status == .enabled || status == .requiresApproval }

    init(agent: any LoginItemService, login: (any LoginItemService)?, link: StudioLink? = nil, updater: (any Updater)? = nil) {
        self.updater = updater
        self.agent = agent
        self.login = login
        self.status = agent.status
        self.link = link
        // Approval can arrive after the app quits. Both login items may also be intentional.
        if status == .enabled, login?.status == .enabled {
            problem = "Octopod also opens at login. To start only the service, review System Settings › General › Login Items."
        }
    }

    func enable() {
        guard updater?.updateInProgress != true else {
            problem = "Finish the pending update or check before enabling the Studio service."
            return
        }
        defer { status = agent.status }
        do {
            if agent.status == .notRegistered { try agent.register() }
            guard agent.status == .enabled else { return }
            if let login, login.status == .enabled || login.status == .requiresApproval {
                do { try login.unregister() }
                catch {
                    try agent.unregister()
                    throw error
                }
            }
            problem = nil
        } catch {
            problem = "Couldn’t switch login items. Check System Settings › General › Login Items."
        }
    }

    func stop() {
        defer { status = agent.status }
        do {
            if registered { try agent.unregister() }
            currentProbe = nil
            problem = nil
            healthy = false
        } catch {
            problem = "Couldn’t stop the Studio service. Check Login Items."
        }
    }

    func check() async {
        let id = UUID()
        currentProbe = id
        status = agent.status
        let reply = await link?.call(.health)
        guard currentProbe == id else { return }
        status = agent.status
        healthy = status == .enabled && reply == .ok
    }

    /// The installed service never consumes test launch overrides or registers the UI.
    public static func run(
        runtime: HostRuntime, executable: URL,
        until terminated: @MainActor () async -> Void
    ) async -> Int32 {
        do {
            // The first registration can launch us while the existing UI still hosts.
            // launchd throttles subsequent retries after a crash.
            while true {
                do {
                    try await runtime.start()
                    break
                } catch HostRuntimeError.alreadyRunning {
                    try await Task.sleep(for: .seconds(2))
                }
            }
            let link = StudioLink(paths: runtime.paths, executable: executable.resolvingSymlinksInPath().path)
            let server = try link.listen(runtime)
            await terminated()
            server.stop()
            await runtime.drainService()
            return 0
        } catch {
            await runtime.drainService()
            return 1
        }
    }
}
