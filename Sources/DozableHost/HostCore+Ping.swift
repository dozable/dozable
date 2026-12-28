import Darwin
import DozableKit
import Foundation

// 934: the parts of a ping's answer, each cheap: one listing of the socket folder serves the fenced sessions, their
// programs' priorities and the old-login look (no socket dialled and no `launchctl` run per session or record); chat's
// state is its snapshot; the executable is looked at once (HostCore.status). `PingStatus` runs them at the same time.
extension HostCore {
    /// The fenced sessions this daemon serves that run now — `running` is the ping's one listing, so no socket is dialled.
    /// Those that ended are cleaned up after the answer, once however many pings see them (`fencedMacSessions()`: the watch
    /// dropped, the conversations carried back, the row ended — as the idle loop does).
    func fencedMacSessions(running: Set<String>) -> [String] {
        let served = Set(macFenceWatches.keys).union(macProxies.keys)
        if !served.isSubset(of: running) { cleanUpFencedSoon() }
        return served.intersection(running).sorted()
    }

    private func cleanUpFencedSoon() {
        guard !fenceCleanupSoon else { return }
        fenceCleanupSoon = true
        Task { [weak self] in
            guard let self else { return }
            _ = await self.fencedMacSessions()
            await self.fenceCleanedUp()
        }
    }

    private func fenceCleanedUp() { fenceCleanupSoon = false }

    /// 788: each running session's program priority (`ps -o pri`), from the ping's one listing — no row built.
    nonisolated static func sessionPriorities(_ l: DeckholdSocket.Listing) -> [String: Int32] {
        var out: [String: Int32] = [:]
        for s in l.sessions where !s.isEnded {
            if let pid = s.pid, pid > 1, let p = ProcessPriority.pri(of: pid_t(pid)) { out[s.name] = p }
        }
        return out
    }
}
