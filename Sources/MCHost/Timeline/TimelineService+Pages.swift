import Foundation
import MCProtocol

extension TimelineClient {
    /// Keep delta pacing, scalar offsets, room and disconnect handling on the existing path.
    func paged(_ watch: UUID, cursor: TimelineCursor?, earlier: Bool) -> TimelineClient {
        var client = TimelineClient(id: id, room: room, backlog: backlog, pacing: pacing, appends: appends) { message in
            switch message {
            case .timeline(let id, let items, _):
                return deliver(.timelinePage(sessionId: id, watch: watch, page: .delta(items)))
            case .timelineAppend(let id, let item, let offset, let text):
                return deliver(.timelinePage(sessionId: id, watch: watch, page: .append(itemId: item, offset: offset, text: text)))
            default:
                return deliver(message)
            }
        }
        client.pageRequest = (watch, cursor, earlier)
        return client
    }
}

extension TimelineService {
    func watchPage(_ timeline: SessionTimeline, client: TimelineClient, watch: UUID, cursor: TimelineCursor?, earlier: Bool) {
        let store = timeline.store
        var watcher = Watcher(client: client, at: now())
        if earlier {
            guard let active = timeline.watchers[client.id], active.client.pageRequest?.watch == watch,
                  !active.needsReset, let cursor, cursor.revision == timeline.revision else { return }
            watcher = active
            guard sendPage(timeline, watcher: &watcher, watch: watch, before: cursor.first) else { return }
        } else if let cursor, cursor.revision == timeline.revision,
                  let first = store.entry(cursor.first), let last = store.entry(cursor.last), first.seq <= last.seq {
            watcher.firstSequence = first.seq
            let plan = store.latestPlan
            let changes = store.ordered.filter { entry in
                if case .plan = entry.item.kind { return entry.seq == plan?.seq }
                return entry.rev > last.seq && entry.seq >= first.seq
            }
            guard sendFirst(changes, reset: false, to: &watcher, session: timeline.id) else { return }
        } else {
            guard sendPage(timeline, watcher: &watcher, watch: watch, before: nil) else { return }
        }
        timeline.watchers[client.id] = watcher
        startLoop(timeline)
    }

    /// One response, respecting the same item and byte limits as a normal first chunk.
    /// Older rows are read on demand from this revision, never queued in front of live work.
    func sendPage(_ timeline: SessionTimeline, watcher: inout Watcher, watch: UUID, before: String?) -> Bool {
        // Plans have no row and cannot serve as cursors. A large plan must never
        // crowd the newest readable message out of the first page.
        // A cold open needs the suffix and one older visible row to establish
        // hasEarlier. Stop there even for a very long session.
        var foundAnchor = before == nil
        var newestFirst = [TimelineStore.Entry]()
        var bytes = 0
        var hasEarlier = false
        for entry in timeline.store.ordered.reversed() {
            if case .plan = entry.item.kind { continue }
            if !foundAnchor {
                foundAnchor = entry.item.id == before
                continue
            }
            guard fits(entry, count: newestFirst.count, bytes: bytes) else {
                hasEarlier = true
                break
            }
            newestFirst.append(entry)
            bytes += entry.bytes
        }
        let items = newestFirst.reversed().map(\.item)
        let page: TimelinePage
        if let before {
            page = .earlier(before: before, items: items, hasEarlier: hasEarlier)
        } else {
            page = .tail(revision: timeline.revision, items: items, hasEarlier: hasEarlier)
        }
        guard send(.timelinePage(sessionId: timeline.id, watch: watch, page: page), to: watcher.client) else { return false }
        // A retry can only extend the visible history. Moving the floor forward
        // would hide later corrections to a page the client already shows.
        if let first = newestFirst.last {
            watcher.firstSequence = before == nil ? first.seq : min(watcher.firstSequence, first.seq)
        }
        if before == nil {
            for entry in newestFirst.reversed() { watcher.noteWhole(entry) }
            if let plan = timeline.store.latestPlan {
                watcher.enqueue(plan.item.id, limit: settings.maxItems)
            }
        }
        return true
    }
}
