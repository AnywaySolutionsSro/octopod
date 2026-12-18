import Foundation
import IOKit.pwr_mgt
import MCProtocol

/// Power assertions, so tests can record them instead of keeping the Mac awake.
public protocol PowerAssertions: Sendable {
    /// A new assertion's id, or nil when macOS refused it.
    func create(reason: String) -> UInt32?
    func release(_ id: UInt32)
}

/// IOKit's assertions: by default `PreventUserIdleSystemSleep`, which keeps the Mac from
/// idle sleep (the display may still sleep), as `caffeinate -i` does. Released explicitly,
/// and by macOS when the process exits.
public struct IOKitPowerAssertions: PowerAssertions {
    /// `kIOPMAssertPreventUserIdleSystemSleep`.
    public static let preventIdleSystemSleep = "PreventUserIdleSystemSleep"

    let type: String

    public init() {
        self.init(type: Self.preventIdleSystemSleep)
    }

    init(type: String) {
        self.type = type
    }

    public func create(reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return Self.accepted(result, id: id)
    }

    /// The id when IOKit accepted the assertion.
    static func accepted(_ result: IOReturn, id: IOPMAssertionID) -> UInt32? {
        guard result == kIOReturnSuccess else { return nil }
        return id
    }

    public func release(_ id: UInt32) {
        _ = IOPMAssertionRelease(id)
    }
}

public enum AwayMode: Codable, Equatable, Sendable {
    case off, on, until(Date)
}

/// Shares one idle sleep assertion between Away mode and normal session activity.
public actor KeepAwake {
    public static let reason = "Octopod: agent sessions are running"

    private let assertions: any PowerAssertions
    private let log: @Sendable (String) -> Void
    private var enabled: Bool
    private var busy = false
    private var held: UInt32?
    private var expiry: Task<Void, Never>?
    public private(set) var away: AwayMode = .off

    @discardableResult
    public func setAway(_ mode: AwayMode) -> Bool {
        if case .until(let date) = mode, date <= Date() { return false }
        expiry?.cancel()
        expiry = nil
        away = mode
        apply()
        guard mode != .off else { return true }
        guard isHolding else {
            away = .off
            return false
        }
        if case .until(let date) = mode {
            expiry = Task { [weak self] in
                while date > Date() {
                    do { try await Task.sleep(for: .seconds(min(30, max(0, date.timeIntervalSinceNow)))) }
                    catch { return }
                }
                await self?.expireAway(date)
            }
        }
        return true
    }

    /// A replacement timer or an indefinite selection may have won the race
    /// while the sleeping task was waiting to re-enter this actor.
    func expireAway(_ date: Date) {
        guard away == .until(date), !Task.isCancelled else { return }
        setAway(.off)
    }

    public init(assertions: any PowerAssertions, enabled: Bool, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.assertions = assertions
        self.enabled = enabled
        self.log = log
    }

    public var isHolding: Bool { held != nil }

    public func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        apply()
    }

    public func setBusy(_ busy: Bool) {
        self.busy = busy
        apply()
    }

    private func apply() {
        let needed = away != .off || (enabled && busy)
        if needed, held == nil {
            held = assertions.create(reason: Self.reason)
            if held == nil { log("host: macOS refused the keep-awake assertion") }
        } else if !needed, let id = held {
            assertions.release(id)
            held = nil
        }
    }

    /// Follows the engine's events until the stream ends, then lets go.
    public func follow(_ stream: AsyncStream<ServerMessage>) async {
        var activity = SessionActivity()
        for await message in stream {
            activity.apply(message)
            setBusy(activity.isBusy)
        }
        setBusy(false)
    }
}

/// Each session's latest status, from a host event stream.
struct SessionActivity {
    private(set) var statuses: [String: SessionStatus] = [:]

    var isBusy: Bool {
        statuses.values.contains { $0 == .working || $0 == .waitingOnMe }
    }

    mutating func apply(_ message: ServerMessage) {
        guard case .event(_, let event) = message else { return }
        switch event {
        case .snapshot(let sessions, _, _, _):
            statuses = Dictionary(sessions.map { ($0.id, $0.status) }, uniquingKeysWith: { _, last in last })
        case .sessionUpdated(let session):
            statuses[session.id] = session.status
        case .sessionRemoved(let id):
            statuses[id] = nil
        default:
            break
        }
    }
}
