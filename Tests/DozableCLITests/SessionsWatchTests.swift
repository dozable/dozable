import XCTest
import DozableKit
@testable import DozableHost
@testable import DozableCLI

/// 883: the sessions' watch — the wire's shape, the ONE diff, the hub (one computation for N subscribers, the status
/// changes applied without one, nothing sent while nothing changes, stopped with its last subscriber), and the CLI's
/// reconnecting as a pure state machine. No daemon, no store.
final class SessionsWatchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(_ s: String, _ state: ProgramStatus.State, at: Date? = nil, attention: SessionAttention.State? = nil) -> SessionStatus {
        var st = SessionStatus(session: s, state: state, app: "claude-code", kind: state == .blocked ? .permission : nil, progress: 40,
                               message: "SECRET-MESSAGE", title: "SECRET-TITLE", updatedAt: at ?? t0)
        st.attention = attention.map { SessionAttention(state: $0, reason: $0 == .waiting ? .permission : nil, since: at ?? t0) }
        return st
    }
    private func row(_ n: String, _ state: ProgramStatus.State? = .working, ended: Bool = false, at: Date? = nil) -> SessionWatchRow {
        SessionWatchRow(name: n, pid: ended ? nil : 100, ended: ended, status: state.map { status(n, $0, at: at, attention: .working) })
    }

    // MARK: the wire

    func testTheEventShape_isVersionedAndUsesTheListsNames() throws {
        let line = SessionWatchEvent.snapshot([row("b"), row("a", .blocked)]).jsonLine
        XCTAssertEqual(line.last, 10)
        XCTAssertEqual(line.filter { $0 == 10 }.count, 1, "one line")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        XCTAssertEqual(o["v"] as? Int, 1)
        XCTAssertEqual(o["type"] as? String, "snapshot")
        XCTAssertEqual(o["place"] as? String, "@mac")
        let rows = try XCTUnwrap(o["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["name"] as? String }, ["a", "b"], "sorted by name")
        // `sessions ls @mac --json`'s names and types: name, pid, ended, status.{session,state,kind,app,updatedAt,attention}.
        let a = rows[0]
        XCTAssertEqual(a["pid"] as? Int, 100)
        XCTAssertEqual(a["ended"] as? Bool, false)
        let st = try XCTUnwrap(a["status"] as? [String: Any])
        XCTAssertEqual(st["session"] as? String, "a")
        XCTAssertEqual(st["state"] as? String, "blocked")
        XCTAssertEqual(st["kind"] as? String, "permission")
        XCTAssertEqual(st["app"] as? String, "claude-code")
        XCTAssertNotNil(st["updatedAt"] as? String)
        XCTAssertEqual((st["attention"] as? [String: Any])?["state"] as? String, "working")
        // The program's own text and its progress are never carried.
        XCTAssertNil(st["message"]); XCTAssertNil(st["title"]); XCTAssertNil(st["progress"])
        XCTAssertFalse(String(decoding: line, as: UTF8.self).contains("SECRET"))
        // The same row as `sessions ls` gives it, read back with the list's own type.
        let listed = try HostWire.decoder.decode(SessionStatus.self, from: JSONSerialization.data(withJSONObject: st))
        XCTAssertEqual(listed.state, .blocked)

        for (e, type) in [(SessionWatchEvent.changed(row("a")), "changed"), (.removed("a"), "removed"), (.daemon("stopped"), "daemon")] {
            let o = try XCTUnwrap(JSONSerialization.jsonObject(with: e.jsonLine) as? [String: Any])
            XCTAssertEqual(o["v"] as? Int, 1)
            XCTAssertEqual(o["type"] as? String, type)
        }
        let d = try XCTUnwrap(JSONSerialization.jsonObject(with: SessionWatchEvent.daemon("stopped").jsonLine) as? [String: Any])
        XCTAssertEqual(d["state"] as? String, "stopped")
        XCTAssertNil(d["place"])
        // On the socket: a HostMessage whose result is the event.
        let m = try HostWire.decoder.decode(HostMessage.self, from: SessionWatchEvent.removed("x").wireLine.dropLast())
        XCTAssertNil(m.ok)
        XCTAssertEqual(try m.result?.decode(SessionWatchEvent.self), SessionWatchEvent.removed("x"))
    }

    // MARK: the diff

    func testTheDiff_changedRemovedAndNothingOnNoChange() {
        let a = row("a"), b = row("b")
        let old = SessionWatchDiff.keyed([a, b])
        XCTAssertTrue(SessionWatchDiff.events(from: old, to: old).isEmpty, "nothing when nothing changed")
        // A listing's copy of the same report dated a moment apart is no change.
        XCTAssertTrue(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([row("a", at: t0.addingTimeInterval(0.6)), b])).isEmpty)
        // The program's text changing alone is no change either (it is not carried).
        var sameButText = a; sameButText.status?.message = "other"
        XCTAssertTrue(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([SessionWatchRow(name: "a", pid: 100, ended: false, status: sameButText.status), b])).isEmpty)
        let c = row("c", .idle), a2 = row("a", .done)
        XCTAssertEqual(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([a2, c])), [.changed(a2), .removed("b"), .changed(c)])
        // Ended, a new report time, an attention change: each a change.
        XCTAssertEqual(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([row("a", ended: true), b])).count, 1)
        XCTAssertEqual(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([row("a", at: t0.addingTimeInterval(5)), b])).count, 1)
        var waiting = a; waiting.status?.attention = SessionAttention(state: .waiting, reason: .permission, since: t0)
        XCTAssertEqual(SessionWatchDiff.events(from: old, to: SessionWatchDiff.keyed([waiting, b])), [.changed(waiting)])
    }

    // MARK: the hub

    /// What one subscriber is sent, decoded.
    final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [SessionWatchEvent] = []
        var events: [SessionWatchEvent] { lock.withLock { _events } }
        let task: Task<Void, Never>
        init(_ stream: AsyncStream<Data>) {
            let box = Box()
            task = Task.detached {
                for await line in stream {
                    guard let m = try? HostWire.decoder.decode(HostMessage.self, from: line.dropLast()),
                          let e = try? m.result?.decode(SessionWatchEvent.self) else { continue }
                    box.add(e)
                }
            }
            box.inbox = self
        }
        fileprivate func add(_ e: SessionWatchEvent) { lock.withLock { _events.append(e) } }
        final class Box: @unchecked Sendable { weak var inbox: Inbox?; func add(_ e: SessionWatchEvent) { inbox?.add(e) } }
    }

    /// The daemon's side, faked: rows it would compute now, and how many times it was asked.
    final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var _rows: [SessionWatchRow]
        private var _seq: UInt64 = 0
        private var _calls = 0
        init(_ rows: [SessionWatchRow]) { _rows = rows }
        var rows: [SessionWatchRow] { get { lock.withLock { _rows } } set { lock.withLock { _rows = newValue } } }
        var calls: Int { lock.withLock { _calls } }
        func setSeq(_ s: UInt64) { lock.withLock { _seq = s } }
        func compute() -> ([SessionWatchRow], UInt64) { lock.withLock { _calls += 1; return (_rows, _seq) } }
    }

    private func hub(_ src: Source, interval: Duration = .seconds(60)) -> SessionsWatchHub {
        let h = SessionsWatchHub(interval: interval, coalesce: .milliseconds(1))
        h.setCompute { src.compute() }
        return h
    }

    private func until(_ timeout: TimeInterval = 3, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testOneComputationForEverySubscriber_andASnapshotFirst() async throws {
        let src = Source([row("a"), row("b", .idle)])
        let h = hub(src)
        let subs = (0..<5).map { _ in Inbox(h.subscribe()) }
        await until { subs.allSatisfy { $0.events.count == 1 } }
        for s in subs { XCTAssertEqual(s.events, [SessionWatchEvent.snapshot([row("a"), row("b", .idle)])]) }
        XCTAssertEqual(src.calls, 1, "five subscribers, ONE computation")
        XCTAssertEqual(h.computationCount, 1)
        // A subscriber that arrives after the first computation is handed the current snapshot (no computation), and that
        // hand-over is counted as an event — so the count depends on timing; what never does is the ONE computation above.
        XCTAssertLessThanOrEqual(h.eventCount, 5, "one snapshot per subscriber at most")
        // A late subscriber gets the snapshot of what is known — no computation.
        let late = Inbox(h.subscribe())
        await until { late.events.count == 1 }
        XCTAssertEqual(late.events.first?.type, SessionWatchEvent.Kind.snapshot)
        XCTAssertEqual(src.calls, 1)
        // A change: ONE computation, one event, to everyone.
        src.rows = [row("a", .done), row("b", .idle)]
        h.poke()
        await until { (subs + [late]).allSatisfy { $0.events.count == 2 } }
        XCTAssertEqual(src.calls, 2)
        for s in subs + [late] { XCTAssertEqual(s.events.last, SessionWatchEvent.changed(row("a", .done))) }
        // Poked with nothing changed: computed, nothing sent.
        h.poke()
        await until { src.calls == 3 }
        try await Task.sleep(for: .milliseconds(100))
        for s in subs + [late] { XCTAssertEqual(s.events.count, 2) }
        for s in subs + [late] { s.task.cancel() }
    }

    func testAStatusChange_isSentWithoutAComputation() async throws {
        let src = Source([row("a")])
        let h = hub(src)
        let s = Inbox(h.subscribe())
        await until { s.events.count == 1 }
        let blocked = status("a", .blocked, at: t0.addingTimeInterval(10), attention: .waiting)
        h.status("a", blocked)
        await until { s.events.count == 2 }
        XCTAssertEqual(s.events.last, SessionWatchEvent.changed(SessionWatchRow(name: "a", pid: 100, ended: false, status: blocked)))
        XCTAssertNil(s.events.last?.row?.status?.message)
        XCTAssertEqual(src.calls, 1, "a status change needs no computation")
        // The same status again: nothing.
        h.status("a", blocked)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(s.events.count, 2)
        // A session it does not list yet: the rows are worked out again.
        src.rows = [row("a"), row("new", .idle)]
        h.status("new", status("new", .idle))
        await until { src.calls == 2 }
        await until { s.events.count >= 3 }
        XCTAssertTrue(s.events.contains(SessionWatchEvent.changed(row("new", .idle))))
        s.task.cancel()
    }

    func testAComputationSkipsTheStatusChangesItAlreadyHas() async throws {
        let src = Source([row("a")])
        let h = hub(src)
        let s = Inbox(h.subscribe())
        await until { s.events.count == 1 }
        // A change the next computation already includes (its sequence number) is not applied again over it.
        h.status("a", status("a", .working, at: t0.addingTimeInterval(3), attention: .working))     // stale by then
        src.rows = [row("a", .done, at: t0.addingTimeInterval(9))]
        src.setSeq(h.statusSequence)
        h.poke()
        await until { s.events.last == SessionWatchEvent.changed(row("a", .done, at: t0.addingTimeInterval(9))) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(s.events.last, SessionWatchEvent.changed(row("a", .done, at: t0.addingTimeInterval(9))))
        s.task.cancel()
    }

    func testTheSafetyNet_sendsOnlyTheDifferences() async throws {
        let src = Source([row("a")])
        let h = hub(src, interval: .milliseconds(50))
        let s = Inbox(h.subscribe())
        await until { src.calls >= 4 }
        XCTAssertEqual(s.events.count, 1, "computed again and again, nothing changed, nothing sent")
        src.rows = []
        await until { s.events.count == 2 }
        XCTAssertEqual(s.events.last, SessionWatchEvent.removed("a"))
        s.task.cancel()
    }

    func testItRunsOnlyWhileSomeoneSubscribes() async throws {
        let src = Source([row("a")])
        let h = hub(src, interval: .milliseconds(30))
        XCTAssertFalse(h.isRunning)
        h.poke(); h.status("a", nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(src.calls, 0, "nobody subscribes: nothing is computed")
        let a = Inbox(h.subscribe()), b = Inbox(h.subscribe())
        await until { a.events.count == 1 && b.events.count == 1 }
        XCTAssertTrue(h.isRunning)
        a.task.cancel()
        await until { h.subscriberCount == 1 }
        XCTAssertTrue(h.isRunning)
        b.task.cancel()
        await until { !h.isRunning }
        XCTAssertFalse(h.isRunning)
        let calls = src.calls
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(src.calls, calls, "stopped with its last subscriber")
        // A new subscriber starts it again, with a fresh snapshot.
        src.rows = [row("a", .done)]
        let c = Inbox(h.subscribe())
        await until { c.events.count == 1 }
        XCTAssertEqual(c.events, [SessionWatchEvent.snapshot([row("a", .done)])])
        c.task.cancel()
    }

    /// 890: a subscriber that never reads is dropped once it is `maxPending` events behind (its stream ends, `onDrop` runs),
    /// while a reader keeps receiving every event.
    func testASubscriberThatNeverReads_isDropped_whileOthersKeepReceiving() async throws {
        let src = Source([row("a")])
        let h = SessionsWatchHub(interval: .seconds(60), coalesce: .milliseconds(1), maxPending: 4)
        h.setCompute { src.compute() }
        let good = Inbox(h.subscribe())
        let dropped = DropFlag()
        let stuck = h.subscribe(onDrop: { dropped.set() })     // never iterated: nothing is taken from its buffer
        await until { good.events.count == 1 }
        XCTAssertEqual(h.subscriberCount, 2)
        XCTAssertEqual(h.droppedCount, 0)
        // Each change is one event to everyone: the stuck one is 4 deep after four, dropped on the fifth.
        for i in 0..<8 {
            src.rows = [row("a", .working, at: t0.addingTimeInterval(Double(10 * (i + 1))))]
            h.poke()
            await until { good.events.count == i + 2 }
        }
        XCTAssertEqual(good.events.count, 9, "the reader got the snapshot and every change")
        XCTAssertEqual(h.droppedCount, 1)
        XCTAssertEqual(h.subscriberCount, 1)
        await until { dropped.value }
        XCTAssertTrue(dropped.value, "its connection is told to close")
        // Its stream ends (what was queued first, then nothing): a reader of it would see the end.
        var n = 0
        for await _ in stuck { n += 1 }
        XCTAssertLessThanOrEqual(n, 4)
        // The hub goes on for the others.
        src.rows = [row("a", .done)]
        h.poke()
        await until { good.events.count == 10 }
        XCTAssertEqual(good.events.count, 10)
        good.task.cancel()
    }

    final class DropFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var v = false
        var value: Bool { lock.withLock { v } }
        func set() { lock.withLock { v = true } }
    }

    // MARK: the CLI's reconnecting

    func testReconnect_saysStoppedOncePerOutage_andRetries() {
        var m = SessionWatchReconnect()
        // No daemon at the start: said once, then quiet tries every few seconds.
        XCTAssertEqual(m.next(.connectFailed), [.say("stopped"), .retry(after: SessionWatchReconnect.retrySeconds)])
        XCTAssertEqual(m.next(.connectFailed), [.retry(after: SessionWatchReconnect.retrySeconds)])
        XCTAssertEqual(m.next(.connectFailed), [.retry(after: SessionWatchReconnect.retrySeconds)])
        // One appears: stream (its snapshot follows).
        XCTAssertEqual(m.next(.connected), [.stream])
        XCTAssertTrue(m.connected)
        // It restarts: quick tries first, nothing said if it is back in time.
        XCTAssertEqual(m.next(.streamEnded), [.retry(after: SessionWatchReconnect.quickRetrySeconds)])
        XCTAssertEqual(m.next(.connectFailed), [.retry(after: SessionWatchReconnect.quickRetrySeconds)])
        XCTAssertEqual(m.next(.connected), [.stream])
        // It stops for good: the quick tries, then said once, then the slow ones.
        _ = m.next(.streamEnded)
        for _ in 0..<SessionWatchReconnect.quickTries { XCTAssertEqual(m.next(.connectFailed), [.retry(after: SessionWatchReconnect.quickRetrySeconds)]) }
        XCTAssertEqual(m.next(.connectFailed), [.say("stopped"), .retry(after: SessionWatchReconnect.retrySeconds)])
        XCTAssertEqual(m.next(.connectFailed), [.retry(after: SessionWatchReconnect.retrySeconds)])
        // An older daemon answers: said (another state), and tried again.
        XCTAssertEqual(m.next(.unsupported), [.say("unsupported"), .retry(after: SessionWatchReconnect.retrySeconds)])
        XCTAssertEqual(m.next(.unsupported), [.retry(after: SessionWatchReconnect.retrySeconds)])
        // A new outage after a connection is said again.
        XCTAssertEqual(m.next(.connected), [.stream])
        XCTAssertNil(m.said)
    }

    func testAnOrphanedWatcherEnds() {
        XCTAssertTrue(WatchExit.orphaned(started: 500, now: 1))
        XCTAssertTrue(WatchExit.orphaned(started: 500, now: 777))
        XCTAssertFalse(WatchExit.orphaned(started: 500, now: 500))
        XCTAssertFalse(WatchExit.orphaned(started: 1, now: 1), "started by launchd: nothing to outlive")
    }

    func testThePlainLines() {
        XCTAssertEqual(SessionsWatch.rowLine(row("a", .blocked)), "a: running claude-code blocked: needs permission · working\n")
        XCTAssertEqual(SessionsWatch.rowLine(SessionWatchRow(name: "s", ended: true)), "s: ended\n")
        XCTAssertEqual(SessionsWatch.text(.removed("s")), "s: removed\n")
        XCTAssertTrue(SessionsWatch.text(.daemon("stopped")).hasPrefix("no daemon is running"))
        XCTAssertTrue(SessionsWatch.text(.snapshot([row("a")])).hasPrefix("this Mac: 1 session\n"))
    }
}
