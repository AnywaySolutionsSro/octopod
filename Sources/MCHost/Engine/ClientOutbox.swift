import Foundation
import Synchronization
import MCProtocol

/// One connected client's private channel: everything the host sends to that client alone,
/// later than the reply to its request. Timeline pushes and supervisor updates both go
/// through it. The control server writes what is yielded here to the client's connection,
/// in order, from one task, so a slow client never holds up the service that sends.
///
/// The buffer is bounded. A client that falls more than `buffer` messages behind is cut
/// off (`send` ends the stream and returns false, and the control server then closes the
/// connection), so it reconnects and starts again from a snapshot instead of silently
/// missing a message.
public final class ClientOutbox: Sendable {
    public static let defaultBuffer = 256

    public let id: UUID
    let studioApp: Bool
    public let messages: AsyncStream<ServerMessage>
    private let continuation: AsyncStream<ServerMessage>.Continuation
    private struct Identity: Sendable {
        var claim: ConnectionPresence = .local
        var enrollment: (@Sendable () -> Bool)?
    }
    private let connection = Mutex(Identity())
    /// Lines waiting in the writer's push lane, as the writer last reported.
    private let pushBacklog = Atomic<Int>(0)
    /// Messages sent here that the writer has not taken yet (`noteTaken`).
    private let waiting = Atomic<Int>(0)

    /// Who is on the other end: local until `mc-relay` announced a laptop (`ControlServer`).
    public var presence: ConnectionPresence {
        let current = connection.withLock { $0 }
        return current.enrollment?() == false ? .remote(key: nil) : current.claim
    }

    /// Use the claim only to route a request. Proofs must use the live check above.
    var claimedPresence: ConnectionPresence { connection.withLock { $0.claim } }

    /// Once the peer announces a relay, only its current laptop enrollment counts.
    var canManage: Bool {
        switch presence {
        case .local: studioApp
        case .remote(let key): key != nil
        }
    }

    func setPresence(_ presence: ConnectionPresence, enrollment: (@Sendable () -> Bool)? = nil) {
        connection.withLock { $0 = Identity(claim: presence, enrollment: enrollment) }
    }

    private let announced = Mutex<Set<ClientFeature>>([])
    private let ended = Mutex(false)

    /// The connection is over: finished, cut off, or its reader stopped. Nothing sent
    /// reaches the client any more.
    public var isClosed: Bool { ended.withLock { $0 } }

    /// The features the client's `hello` announced: none before its `hello`, and none from
    /// a client that predates them. What a feature stands for is never assumed of a client
    /// that did not announce it (`HostEngine.notesRefusal`).
    public var features: Set<ClientFeature> { announced.withLock { $0 } }

    func setFeatures(_ features: Set<ClientFeature>) {
        announced.withLock { $0 = features }
    }

    public init(id: UUID = UUID(), buffer: Int = ClientOutbox.defaultBuffer, studioApp: Bool = false) {
        self.studioApp = studioApp
        self.id = id
        (messages, continuation) = AsyncStream.makeStream(
            of: ServerMessage.self, bufferingPolicy: .bufferingOldest(buffer))
        continuation.onTermination = { [weak self] _ in self?.ended.withLock { $0 = true } }
    }

    /// False once the client is gone or too far behind: the sender then forgets it.
    @discardableResult
    public func send(_ message: ServerMessage) -> Bool {
        waiting.add(1, ordering: .relaxed)
        if case .enqueued = continuation.yield(message) { return true }
        waiting.subtract(1, ordering: .relaxed)
        continuation.finish()
        return false
    }

    public func finish() {
        continuation.finish()
    }

    /// The writer took a message sent here (`ControlServer.forward`).
    func noteTaken() {
        waiting.subtract(1, ordering: .relaxed)
    }

    /// Messages sent here and not yet in the writer's push lane: with `backlog`, everything of
    /// this client's still on its way (`HostEngine+Terminals` paces a terminal's output by it).
    public var unsent: Int { max(waiting.load(ordering: .relaxed), 0) }

    /// The writer says how many lines wait in its push lane (`ClientWriter`).
    func notePushBacklog(_ lines: Int) {
        pushBacklog.store(lines, ordering: .relaxed)
    }

    /// How many more messages this client takes now without risk of being cut off: half
    /// the push lane, less what waits in it. A producer that can pace itself (the timeline)
    /// asks before it sends, so a slow link gets history at the rate it can carry.
    public var room: Int {
        max(OutboundScheduler.Lane.push.capacity / 2 - pushBacklog.load(ordering: .relaxed), 0)
    }

    /// Lines waiting in the writer's push lane now.
    public var backlog: Int { pushBacklog.load(ordering: .relaxed) }

    /// This client as the timeline service sees it. A client that announced
    /// `ClientFeature.timelineAppend` gets appends, paced by its backlog (`DeltaPacer`); an
    /// older one gets whole items, at most every `DeltaPacer.slowest` (spec §8a.7).
    public var timelineClient: TimelineClient {
        let appends = features.contains(.timelineAppend)
        return TimelineClient(
            id: id, room: { [self] in room }, backlog: { [self] in backlog },
            pacing: appends ? .adaptive : .slow, appends: appends
        ) { [self] in send($0) }
    }
}
