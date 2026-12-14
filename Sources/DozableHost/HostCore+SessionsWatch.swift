import Foundation
import DozableKit

/// 883: what `sessions-watch` subscribers are pushed (`SessionsWatchHub`): `@mac`'s rows, worked out ONCE per change for
/// every subscriber.
extension HostCore {
    /// Ready the hub (idempotent; the daemon calls it at each subscription): its computation, and the record writes' poke.
    nonisolated func readySessionsWatch() {
        let watch = sessionsWatch
        watch.setCompute { [weak self] in
            guard let self else { return ([], watch.statusSequence) }
            return await self.sessionWatchRows()
        }
        mac.recordsWritten.set { watch.poke() }
    }

    /// Every session on this Mac as a watcher sees it, and the last status change already in it. Cheaper than `sessions`'
    /// rows: one listing of the holders, `sessions.json` through its cache, the statuses from memory — no capabilities, no
    /// live folders, no workspaces, nothing encoded but the differences.
    func sessionWatchRows() async -> (rows: [SessionWatchRow], statusSeq: UInt64) {
        var rows = await mac.rows(detail: false)
        // Read in ONE turn of this actor with the statuses below: the hub then skips the changes this already includes.
        let upTo = sessionsWatch.statusSequence
        let place = MacPlace.name
        for i in rows.indices {
            let name = rows[i].name
            if rows[i].ended || statusWatches[Self.key(place, name)] != nil {
                // An ended one's is what outlived it; a watched one's is what its watcher said last (the listing's copy of
                // the same report would only be dated again).
                rows[i].status = statuses[place]?[name]
            } else if let kept = statuses[place]?[name], let now = rows[i].status, kept.sameReport(as: now) {
                rows[i].status = kept
            } else {
                rows[i].status = stampedStatus(place, session: name, rows[i].status)
            }
        }
        let out = rows.map(SessionWatchRow.init)
        // As `sessions` does: every live session gets its status watcher (a no-op once it has one), so its changes are pushed.
        if !readOnly { for r in rows where !r.ended { await watchStatus(place, session: r.name) } }
        return (out, upTo)
    }
}
