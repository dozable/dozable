import Foundation
import DozableKit

// 883: the sessions' status, PUSHED — `sessions-watch` (`doz sessions watch @mac --json`).
//
// A client subscribes once on the daemon's socket and is sent ONE snapshot, then one event per change, and nothing while
// nothing changes. The daemon works the rows out ONCE per change and shares them with every subscriber
// (`SessionsWatchHub`): never once per subscriber, never once per poll. It is fed by what the daemon already sees — a
// status report or attention change (`setStatus`, `refreshAttention`), a program's end (`statusWatchEnded`), a write of
// `sessions.json` (an open, an end, a keep, a restart, a forget) — plus a cheap safety-net recompute every
// `SessionsWatchHub.interval` that sends only what differs. Nothing runs while no one subscribes.
//
// The wire is public and versioned (docs/engineering/sessions.md, "Watching the sessions"): each event is one JSON object,
// `{"v":1,"type":"snapshot"|"changed"|"removed"|"daemon", …}`; a row uses `doz sessions ls @mac --json`'s names and types
// (`name`, `pid`, `ended`, `gone`, `status` with `state`, `kind`, `app`, `updatedAt` and `attention`), so one parser reads
// both. The program's own text (`message`, `title`) and `progress` are NOT carried: they change while it works and no
// watcher needs them (`doz sessions status` shows them).

/// One session as a watcher sees it.
public struct SessionWatchRow: Codable, Equatable, Sendable {
    public var name: String
    public var pid: Int?
    /// The program has ended (its holder may still keep its screen).
    public var ended: Bool
    /// Its holder is gone too (the Mac restarted, or it was killed): only its record is left.
    public var gone: Bool?
    /// What the program says it is doing, and what it needs from you (`attention`) — `sessions ls`'s object, without the
    /// program's text. Its `app` is the agent (`claude-code`, `agy`, `pi`…); nil for a program that reports nothing.
    public var status: SessionStatus?
    /// Whether its running program was started (or restarted) with a terminal's handoff applied — `sessions ls`'s field.
    public var startedWithHandoff: Bool?
    /// 942: whether its holder is older than the running doz — `sessions ls`'s field (nil: not judged).
    public var holder: MacHolderRow?

    public init(name: String, pid: Int? = nil, ended: Bool, gone: Bool? = nil, status: SessionStatus? = nil,
                startedWithHandoff: Bool? = nil, holder: MacHolderRow? = nil) {
        self.name = name
        self.holder = holder
        self.startedWithHandoff = startedWithHandoff
        self.pid = pid
        self.ended = ended
        self.gone = gone == true ? true : nil
        self.status = status.map(Self.carried)
    }

    /// A `sessions ls` row as a watcher sees it.
    public init(_ r: SessionRow) {
        self.init(name: r.name, pid: r.ended ? nil : r.pid, ended: r.ended, gone: r.gone, status: r.status,
                  startedWithHandoff: r.startedWithHandoff, holder: r.ended ? nil : r.holder)
    }

    /// What of a status a watcher is sent: the report's kind and time and the daemon's attention, never the program's text.
    public static func carried(_ s: SessionStatus) -> SessionStatus {
        var c = s
        c.message = nil
        c.title = nil
        c.progress = nil
        return c
    }

    /// The same for a watcher: every field equal, the status's times within `slack` (a status read from a holder's listing
    /// is dated from its age in whole seconds, so two reads of one report can differ by under a second — never a change).
    public func same(as o: SessionWatchRow, slack: TimeInterval = 1.5) -> Bool {
        guard name == o.name, pid == o.pid, ended == o.ended, gone == o.gone, startedWithHandoff == o.startedWithHandoff,
              holder == o.holder else { return false }
        switch (status, o.status) {
        case (nil, nil): return true
        case (let a?, let b?):
            guard a.session == b.session, a.state == b.state, a.app == b.app, a.kind == b.kind,
                  abs(a.updatedAt.timeIntervalSince(b.updatedAt)) < slack else { return false }
            switch (a.attention, b.attention) {
            case (nil, nil): return true
            case (let x?, let y?):
                return x.state == y.state && x.reason == y.reason && x.error == y.error && abs(x.since.timeIntervalSince(y.since)) < slack
            default: return false
            }
        default: return false
        }
    }
}

/// One event of the watch: a line of `doz sessions watch --json`. Fields are only ever added; a new `type` is a new
/// version's (a client skips a type it does not know).
public struct SessionWatchEvent: Codable, Equatable, Sendable {
    /// The wire's version: every event carries it.
    public static let version = 1

    public enum Kind: String, Codable, Sendable {
        /// Every session now (`rows`) — first on every subscription, and again after a reconnect: it REPLACES what the
        /// watcher knew (a session not in it is gone).
        case snapshot
        /// One session is new or changed (`row`: the whole row).
        case changed
        /// One session is no longer listed (`name`) — forgotten, or its record removed.
        case removed
        /// The CLI's own (never the daemon's): no daemon answers now (`state` `stopped`), or the one that does cannot
        /// serve the watch (`unsupported`: an older daemon). It goes on trying, and sends a fresh snapshot when it can.
        case daemon
    }

    public var v: Int
    public var type: Kind
    /// The place watched (`@mac`).
    public var place: String?
    public var rows: [SessionWatchRow]?
    public var row: SessionWatchRow?
    public var name: String?
    public var state: String?

    public init(_ type: Kind, place: String? = MacPlace.name, rows: [SessionWatchRow]? = nil, row: SessionWatchRow? = nil,
                name: String? = nil, state: String? = nil) {
        v = Self.version
        self.type = type
        self.place = place
        self.rows = rows
        self.row = row
        self.name = name
        self.state = state
    }

    public static func snapshot(_ rows: [SessionWatchRow]) -> SessionWatchEvent { .init(.snapshot, rows: rows.sorted { $0.name < $1.name }) }
    public static func changed(_ row: SessionWatchRow) -> SessionWatchEvent { .init(.changed, row: row) }
    public static func removed(_ name: String) -> SessionWatchEvent { .init(.removed, name: name) }
    public static func daemon(_ state: String) -> SessionWatchEvent { .init(.daemon, place: nil, state: state) }

    /// One line, compact — what `doz sessions watch --json` prints.
    public var jsonLine: Data {
        var d = (try? HostWire.encoder.encode(self)) ?? Data("{}".utf8)
        d.append(10)
        return d
    }

    /// The daemon's line on the socket: a `HostMessage` whose `result` is this event (made once per event, for every
    /// subscriber).
    public var wireLine: Data {
        let m = HostMessage(result: (try? JSONValue(encoding: self)) ?? .null)
        var d = (try? HostWire.encoder.encode(m)) ?? Data("{}".utf8)
        d.append(10)
        return d
    }
}

/// The ONE diff (pure): what a watcher that knows `old` is sent to know `new` — a `changed` per new or changed row, a
/// `removed` per row gone, in name order; nothing when nothing changed.
public enum SessionWatchDiff {
    public static func events(from old: [String: SessionWatchRow], to new: [String: SessionWatchRow]) -> [SessionWatchEvent] {
        var out: [SessionWatchEvent] = []
        for name in Set(old.keys).union(new.keys).sorted() {
            switch (old[name], new[name]) {
            case (nil, let n?): out.append(.changed(n))
            case (let o?, let n?) where !o.same(as: n): out.append(.changed(n))
            case (_?, nil): out.append(.removed(name))
            default: break
            }
        }
        return out
    }

    public static func keyed(_ rows: [SessionWatchRow]) -> [String: SessionWatchRow] {
        Dictionary(rows.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

/// The daemon's ONE source of the watch: a fan-out over every subscriber. It runs only while one subscribes: the first
/// subscriber starts its loop (one computation, then that snapshot), the last one's leaving stops it and forgets the rows.
///
/// - `compute` works out every row (the daemon's `HostCore.sessionWatchRows`); it returns, with the rows, the sequence
///   number of the last status change it already includes (`statusSeq`), so a change it saw is not applied twice.
/// - `poke()` asks for a computation soon (a record write, a program's end); `status(_:_:)` applies one session's new
///   status at once, with no computation (the common change: a report, an attention timer, a look).
/// - The loop also computes every `interval` — the safety net — and sends only the differences.
public final class SessionsWatchHub: @unchecked Sendable {
    public typealias Compute = @Sendable () async -> (rows: [SessionWatchRow], statusSeq: UInt64)

    /// The safety net's period.
    public let interval: Duration
    /// How long a poke waits for the next ones (a burst of writes is one computation).
    public let coalesce: Duration

    private let lock = NSLock()
    private var compute: Compute?
    private var subscribers: [UUID: Subscriber] = [:]
    private struct Subscriber {
        let continuation: AsyncStream<Data>.Continuation
        let onDrop: (@Sendable () -> Void)?
    }
    /// 890: how many events one subscriber may have waiting (made, not yet taken by its connection's writer). A watcher
    /// that falls further behind is dropped. An event is a few hundred bytes; a healthy reader has none waiting, so this
    /// is minutes of an exceptionally busy daemon — never a reader that is merely slow for a moment.
    public static let defaultMaxPending = 256
    public let maxPending: Int
    private var dropped = 0
    private var current: [String: SessionWatchRow]?
    /// The running loop and its identity (a loop that is no longer the current one ends at its next step).
    private var loop: Task<Void, Never>?
    private var loopID: UUID?
    private var wanted = false                      // a computation is asked for
    private var patches: [(seq: UInt64, name: String, status: SessionStatus?)] = []
    private var seq: UInt64 = 0
    private var wake: CheckedContinuation<Void, Never>?
    private var wakeGeneration = 0
    private var computations = 0
    private var sent = 0

    public init(interval: Duration = .seconds(5), coalesce: Duration = .milliseconds(30), maxPending: Int = SessionsWatchHub.defaultMaxPending) {
        self.maxPending = max(1, maxPending)
        self.interval = interval
        self.coalesce = coalesce
    }

    /// Set once by the daemon (`HostCore`).
    public func setCompute(_ c: @escaping Compute) { lock.withLock { compute = c } }

    /// How many times the rows were worked out (tests: N subscribers share each one).
    public var computationCount: Int { lock.withLock { computations } }
    /// How many events were made (each one encoded once, whatever the number of subscribers).
    public var eventCount: Int { lock.withLock { sent } }
    /// How many subscribers were dropped for falling behind (890).
    public var droppedCount: Int { lock.withLock { dropped } }
    public var subscriberCount: Int { lock.withLock { subscribers.count } }
    public var isRunning: Bool { lock.withLock { loop != nil } }

    /// The status-change sequence number now (the daemon reads it in the same actor turn as the statuses it computes from).
    public var statusSequence: UInt64 { lock.withLock { seq } }

    /// A new subscriber: its events, as whole socket lines (each `SessionWatchEvent.wireLine`, made once for all). Its first is the
    /// snapshot — at once when the loop runs, else after the first computation.
    ///
    /// 890: at most `maxPending` events wait for the reader. A subscriber that falls behind past it is DROPPED: its stream
    /// finishes (after what is already queued) and `onDrop` runs — the server closes the connection with it, which also
    /// frees a writer blocked on a client that stopped reading. The CLI reconnects and is sent a fresh snapshot, so
    /// nothing is lost. The hub only ever does a non-blocking `yield` under its lock; `finish` and `onDrop` run on a
    /// separate task, never under the lock, so a stuck subscriber cannot delay the others.
    public func subscribe(onDrop: (@Sendable () -> Void)? = nil) -> AsyncStream<Data> {
        let (stream, c) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(maxPending))
        let id = UUID()
        c.onTermination = { [weak self] _ in self?.unsubscribe(id) }
        lock.withLock {
            subscribers[id] = Subscriber(continuation: c, onDrop: onDrop)
            if let current {
                c.yield(SessionWatchEvent.snapshot(Array(current.values)).wireLine)
                sent += 1
            }
            if loop == nil {
                let lid = UUID()
                loopID = lid
                loop = Task.detached { [weak self] in await self?.run(lid) }
            }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        var stop: Task<Void, Never>?
        lock.withLock {
            subscribers[id] = nil
            if subscribers.isEmpty {
                stop = loop
                loop = nil
                loopID = nil
                current = nil
                patches = []
                wanted = false
                wakeLocked()
            }
        }
        stop?.cancel()
    }

    /// Something changed that needs the rows worked out again (a record written, a program ended). Nothing while no one
    /// subscribes.
    public func poke() {
        lock.withLock {
            guard loop != nil else { return }
            wanted = true
            wakeLocked()
        }
    }

    /// `session`'s status is now `status` (stamped with its attention). Applied without a computation when the session is
    /// listed; else a computation is asked for. Counted (`statusSequence`) whether or not anyone subscribes.
    public func status(_ session: String, _ status: SessionStatus?) {
        lock.withLock {
            seq &+= 1
            guard loop != nil else { return }
            patches.append((seq, session, status))
            wakeLocked()
        }
    }

    private func wakeLocked() {
        wakeGeneration &+= 1
        if let w = wake { wake = nil; w.resume() }
    }

    private func timerFired(_ gen: Int) {
        lock.withLock {
            guard wakeGeneration == gen else { return }
            wanted = true
            wakeLocked()
        }
    }

    /// Wait until poked or `interval` passes (at once when something is pending or this loop is no longer the current one).
    private func sleep(_ id: UUID) async {
        let gen: Int? = lock.withLock { (wanted || !patches.isEmpty || loopID != id) ? nil : wakeGeneration }
        guard let gen else { return }
        let timer = Task.detached { [weak self, interval] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            self?.timerFired(gen)
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                if wakeGeneration != gen || loopID != id { return true }
                wake = c
                return false
            }
            if resumeNow { c.resume() }
        }
        timer.cancel()
    }

    private func isCurrent(_ id: UUID) -> Bool { lock.withLock { loopID == id } }

    private func run(_ id: UUID) async {
        var first = true
        while !Task.isCancelled, isCurrent(id) {
            let (needCompute, c) = lock.withLock { () -> (Bool, Compute?) in (first || wanted || current == nil, compute) }
            if needCompute {
                guard let c else { try? await Task.sleep(for: .milliseconds(50)); continue }   // never in the daemon
                if !first { try? await Task.sleep(for: coalesce) }
                lock.withLock { wanted = false }
                let (rows, upTo) = await c()
                guard !Task.isCancelled, isCurrent(id) else { return }
                publish(rows, statusSeq: upTo, loop: id)
                first = false
            } else {
                lock.withLock { if loopID == id { applyPatchesLocked() } }
            }
            await sleep(id)
        }
    }

    /// A computation's rows: the snapshot (the first), or the differences; then the status changes it did not include.
    private func publish(_ rows: [SessionWatchRow], statusSeq: UInt64, loop id: UUID) {
        lock.withLock {
            guard loopID == id else { return }
            computations += 1
            let new = SessionWatchDiff.keyed(rows)
            if let old = current {
                send(SessionWatchDiff.events(from: old, to: new))
            } else {
                send([.snapshot(rows)])
            }
            current = new
            patches.removeAll { $0.seq <= statusSeq }
            applyPatchesLocked()
        }
    }

    private func applyPatchesLocked() {
        guard var rows = current else { return }
        let old = rows
        for p in patches {
            guard var r = rows[p.name] else { wanted = true; continue }
            r.status = p.status.map(SessionWatchRow.carried)
            rows[p.name] = r
        }
        patches = []
        current = rows
        send(SessionWatchDiff.events(from: old, to: rows))
    }

    private func send(_ events: [SessionWatchEvent]) {
        for e in events {
            let line = e.wireLine
            sent += 1
            for (id, sub) in subscribers {
                guard case .dropped = sub.continuation.yield(line) else { continue }
                subscribers[id] = nil
                dropped += 1
                Task.detached { sub.continuation.finish(); sub.onDrop?() }
            }
        }
    }
}

/// 883: `doz sessions watch`'s connection, as a pure state machine (`SessionsWatchCommand` runs it): when to say the
/// daemon stopped (once per outage), when to try again, and how fast. It never starts a daemon (looking never does).
public struct SessionWatchReconnect: Equatable, Sendable {
    public enum Input: Equatable, Sendable {
        /// A subscription is open (its snapshot follows).
        case connected
        /// No daemon answered.
        case connectFailed
        /// The daemon answered but cannot serve the watch (an older daemon).
        case unsupported
        /// The open subscription ended (the daemon stopped, restarted or was upgraded).
        case streamEnded
    }

    public enum Action: Equatable, Sendable {
        /// Read the stream.
        case stream
        /// Print the `daemon` event with this state (`stopped`, `unsupported`).
        case say(String)
        /// Try to connect again after this many seconds.
        case retry(after: Double)
    }

    /// The pause between tries while no daemon answers.
    public static let retrySeconds: Double = 2
    /// After a subscription ended: quick tries first (a restart or an upgrade is over in a moment), then the slow ones.
    public static let quickRetrySeconds: Double = 0.5
    public static let quickTries = 4

    public private(set) var connected = false
    /// What was said for this outage (nil: nothing yet).
    public private(set) var said: String?
    /// Quick tries left after a subscription ended.
    public private(set) var quickLeft = 0

    public init() {}

    public mutating func next(_ input: Input) -> [Action] {
        switch input {
        case .connected:
            connected = true
            said = nil
            quickLeft = 0
            return [.stream]
        case .streamEnded:
            connected = false
            quickLeft = Self.quickTries
            return [.retry(after: Self.quickRetrySeconds)]
        case .connectFailed, .unsupported:
            connected = false
            let state = input == .unsupported ? "unsupported" : "stopped"
            if quickLeft > 0 && input == .connectFailed {
                quickLeft -= 1
                return [.retry(after: Self.quickRetrySeconds)]
            }
            quickLeft = 0
            var out: [Action] = []
            if said != state { said = state; out.append(.say(state)) }
            out.append(.retry(after: Self.retrySeconds))
            return out
        }
    }
}

/// 883: a "something changed" hook one owner sets (`MacSessions.recordsWritten` → the watch's poke). Firing with none set
/// does nothing.
public final class ChangeSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?
    public init() {}
    public func set(_ h: @escaping @Sendable () -> Void) { lock.withLock { handler = h } }
    public func fire() { lock.withLock { handler }?() }
}
