import Foundation

/// 934 — a ping's answer, gathered once for every ping that asks while it is being gathered, its parts at the same time,
/// each given `budget` (250 ms). A ping took ~4 s and pings queued behind each other: every part ran in turn on the
/// daemon's actor, one look at the login per session record among them. Now:
///   · one flight: a ping that arrives while an answer is being gathered waits for that one — 15 at once make ONE;
///   · the parts run concurrently, each timed (`HostStatus.pingTimings`);
///   · a part that misses the budget keeps its last value, is named in `HostStatus.late`, and finishes in the background —
///     the next gather waits on that same run, never starts another beside it.
/// The per-request fields (connections, idle, the fresh login look) are filled in by the caller afterwards.
actor PingStatus {
    typealias Apply = @Sendable (inout HostStatus) -> Void

    /// One part: its name (what `late` says), and its work — which answers how to fill it in.
    struct Part: Sendable {
        let name: String
        let work: @Sendable (PingTimer) async -> Apply
        init(_ name: String, _ work: @escaping @Sendable (PingTimer) async -> Apply) { self.name = name; self.work = work }
    }

    struct Answer: Sendable {
        /// What to fill in, in the parts' order (a late part's last value; nothing for a late part that never finished).
        var apply: [Apply]
        var late: [String]
        var timings: [String: Double]
    }

    let budget: Double
    private var flight: Task<Answer, Never>?
    private var running: [String: Task<Apply, Never>] = [:]
    private var last: [String: Apply] = [:]
    /// How many gathers ran (tests: 15 pings at once make one).
    private(set) var gathers = 0

    init(budget: Double = 0.25) { self.budget = budget }

    /// The answer: the one being gathered now, or a new one of `parts()`.
    func gather(_ parts: @escaping @Sendable () -> [Part]) async -> Answer {
        if let f = flight { return await f.value }
        let f = Task { await self.run(parts()) }
        flight = f
        let a = await f.value
        if flight == f { flight = nil }
        return a
    }

    private func run(_ parts: [Part]) async -> Answer {
        gathers += 1
        let timer = PingTimer()
        let gate = PingGate(parts.map(\.name))
        var tasks: [String: Task<Apply, Never>] = [:]
        for p in parts {
            let t: Task<Apply, Never>
            if let r = running[p.name] {
                t = r                                         // still running from an earlier gather: waited on again
            } else {
                t = Task.detached {
                    let t0 = DispatchTime.now()
                    let a = await p.work(timer)
                    timer.record(p.name, PingTimer.ms(since: t0))
                    return a
                }
                running[p.name] = t
                Task { let a = await t.value; self.finished(p.name, t, a) }
            }
            tasks[p.name] = t
            Task.detached { _ = await t.value; gate.done(p.name) }
        }
        let done = await gate.wait(seconds: budget)
        var apply: [Apply] = []
        var late: [String] = []
        for p in parts {
            if done.contains(p.name), let t = tasks[p.name] {
                apply.append(await t.value)                   // finished: no wait
            } else {
                late.append(p.name)
                if let l = last[p.name] { apply.append(l) }
            }
        }
        return Answer(apply: apply, late: late, timings: timer.timings)
    }

    private func finished(_ name: String, _ t: Task<Apply, Never>, _ a: @escaping Apply) {
        last[name] = a
        if running[name] == t { running[name] = nil }
    }
}

/// Waits until every named part is done or the time is up, and says which were done by then.
final class PingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Set<String>
    private var doneNames: Set<String> = []
    private var waiter: CheckedContinuation<Set<String>, Never>?
    private var over = false

    init(_ names: [String]) { pending = Set(names) }

    func done(_ name: String) {
        lock.lock()
        pending.remove(name)
        doneNames.insert(name)
        let c = pending.isEmpty ? take() : nil
        lock.unlock()
        c?.0.resume(returning: c!.1)
    }

    func wait(seconds: Double) async -> Set<String> {
        await withCheckedContinuation { c in
            lock.lock()
            if pending.isEmpty || over { over = true; let d = doneNames; lock.unlock(); c.resume(returning: d); return }
            waiter = c
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [self] in
                lock.lock()
                let t = take()
                lock.unlock()
                t?.0.resume(returning: t!.1)
            }
        }
    }

    /// Under the lock: the waiter, once.
    private func take() -> (CheckedContinuation<Set<String>, Never>, Set<String>)? {
        over = true
        guard let w = waiter else { return nil }
        waiter = nil
        return (w, doneNames)
    }
}
