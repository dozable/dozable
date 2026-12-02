import CryptoKit
import Darwin
import Foundation

// 791n — `doz agent new NAME --from VENDOR:ID`: an agent made (or bound) from a conversation a program already holds, moved
// into a session Dozable holds on this Mac — the same conversation, Remote Control session, name, folder, flags (but the
// resume swap) and environment (but the terminal's own variables). The daemon owns the move (`HostCore+AgentFrom`): it
// waits for the holder to be idle (by its own record, never by time; a countdown that cancels with nothing done), ends it
// with a hang-up (then SIGTERM; NEVER SIGKILL — if it does not end, nothing is started), starts the held copy only once the
// other has gone, and checks it holds the same conversation. Never two holders. The record keeps NAMES, never values.

/// `agent-from-plan` / `agent-from` / `agent-move-show` / `agent-move-cancel`'s arguments (never a token). Additive.
public struct AgentFromRequest: Codable, Equatable, Sendable {
    /// `HostProtocol.agentFromVersion` — an older daemon answers "version" rather than doing half a move.
    public var version: Int?
    public var name: String?
    /// `VENDOR:ID` (the CLI resolves `claude:self`).
    public var from: String?
    /// `--where`: `mac` (nil: mac).
    public var place: String?
    public var noFence: Bool?
    /// Kept running: true (`--keep`, asked — refused when the caller may not keep it), false (`--no-keep`), nil (the
    /// default since 0.60.25: kept when the caller may keep it, else moved unkept and said).
    public var keep: Bool?
    public var role: String?
    /// The held session's name (nil: the agent's).
    public var session: String?
    /// `-- COMMAND`: only when nothing holds the conversation — what it resumes with.
    public var command: [String]?
    /// Only when idle now.
    public var now: Bool?
    /// How long to wait for the holder's turn to end, in seconds (nil: `agent.move_timeout`).
    public var timeout: Double?
    /// The plan's sha the person saw: changed since → refused, nothing done.
    public var ifPlan: String?
    /// show / cancel: a move's id, or the agent's name (its newest move).
    public var move: String?
    public init(name: String? = nil, from: String? = nil) { self.name = name; self.from = from; version = HostProtocol.agentFromVersion }
}

/// The program that holds the conversation now — names only, never an environment value.
public struct AgentMoveSource: Codable, Equatable, Sendable {
    public var pid: Int
    public var tty: String?
    /// `terminal` (an interactive session in a terminal).
    public var kind: String
    public var argv: [String]
    public var cwd: String
    public var environmentNames: [String]
    public var startedAt: Date?
    public var name: String?
    public var nameSource: String?
    public var status: String?
    /// Its Remote Control session (Claude's `bridgeSessionId`).
    public var remote: String?
    public init(pid: Int, kind: String, argv: [String], cwd: String, environmentNames: [String]) {
        self.pid = pid; self.kind = kind; self.argv = argv; self.cwd = cwd; self.environmentNames = environmentNames
    }
}

/// `agent-from-plan`'s answer: exactly what the move would do. Read-only; the sha is what `agent-from` acts on.
public struct AgentFromPlan: Codable, Equatable, Sendable {
    public var agent: String
    /// It exists already: the move binds to it (its token, memory, grants and ceiling kept).
    public var binds: Bool
    public var vendor: String
    public var program: String
    public var conversation: String
    public var place: String
    public var session: String
    /// A program holds the conversation now (it is ended first); false: a plain held start that resumes it.
    public var running: Bool
    public var source: AgentMoveSource?
    /// The held command (the source's argv with the resume swap).
    public var command: [String]
    public var folder: String
    public var displayName: String?
    public var carried: [String]
    public var dropped: [String]
    public var added: [String]
    public var remoteControl: String
    public var remoteSession: String?
    /// What Claude brings back by itself.
    public var restores: [String]
    /// What is lost.
    public var lost: [String]
    /// "Make these services and schedules first": one command per child server.
    public var firstSteps: [String]
    public var fence: String
    /// It will be kept running (restarted when it dies, resumed at login as itself).
    public var keep: Bool
    /// 805 (D-F20): kept by default, but the caller may not keep it — why (rule 2's ceiling, naming who may); it is moved
    /// unkept. nil: kept, or not asked. Additive.
    public var keepRefused: String?
    public var notes: [String]
    /// Whether it is idle now, in words (not part of the sha).
    public var idle: String
    public var idleNow: Bool
    public var timeout: Double
    public var sha: String
    public init(agent: String, vendor: String, program: String, conversation: String, session: String, folder: String, command: [String]) {
        self.agent = agent; binds = false; self.vendor = vendor; self.program = program; self.conversation = conversation; place = "mac"
        self.session = session; running = false; self.command = command; self.folder = folder; carried = []; dropped = []; added = []
        remoteControl = "off"; restores = []; lost = []; firstSteps = []; fence = "No fence · acts as you"; keep = false; notes = []
        idle = "not running"; idleNow = true; timeout = AgentMove.defaultTimeout; sha = ""
    }

    /// The sha of what the move does — everything but whether it is idle now and the sha itself.
    public func computedSHA() -> String {
        var c = self
        c.idle = ""; c.idleNow = false; c.sha = ""; c.timeout = 0; c.source?.status = nil
        let d = (try? HostWire.encoder.encode(c)) ?? Data()
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// 805 (D-F20): whether a move is kept. `asked` true (`--keep`): kept, or the move is REFUSED (`refusal` thrown by the
    /// caller); false (`--no-keep`): not kept; nil (the default): kept when `who` may keep it (rule 2's ceiling:
    /// `ActingFor.keepRefusal` — a moved conversation always runs with No fence), else moved unkept with the refusal said.
    /// Pure.
    public static func keepDecision(asked: Bool?, who: Acting, agent: String, bypass: Bool,
                                    agentsActAsYou: Bool) -> (keep: Bool, refusal: String?) {
        if asked == false { return (false, nil) }
        let why = ActingFor.keepRefusal(who, agent: agent, fenced: false, bypass: bypass, agentsActAsYou: agentsActAsYou)
        return (why == nil, why)
    }
}

/// One move, as the daemon keeps it: `<store>/mac-sessions/moves/<id>.json`, 0600 in a 0700 folder.
public struct AgentMove: Codable, Equatable, Sendable {
    public static let defaultTimeout: Double = 60

    public enum State: String, Codable, Sendable {
        case waitingIdle = "waiting-idle", ending, starting, verifying, done, failed, cancelled
        public var finished: Bool { self == .done || self == .failed || self == .cancelled }
    }

    public struct Step: Codable, Equatable, Sendable {
        public var at: Date
        public var words: String
    }

    public struct Outcome: Codable, Equatable, Sendable {
        public var session: String?
        public var resumedID: String?
        /// `same`, `new`, `off` or `unknown`.
        public var remoteControl: String?
        public var lost: [String]?
        /// The exact command to run it by hand (variables by name only).
        public var handCommand: String?
        public var why: String?
        public init() {}
    }

    public var v = 1
    public var id: String
    public var agent: String
    public var vendor: String
    public var conversation: String
    public var session: String
    public var source: AgentMoveSource?
    public var command: [String]
    public var folder: String
    /// The carried variables' names and their values' fingerprint (the values: a keychain item of the session).
    public var carriedNames: [String]?
    public var carriedFingerprint: String?
    /// 792 (AD-F4): this move MADE its agent (not a bind) — so a move cancelled or failed before the start removes it again.
    public var madeIdentity: Bool?
    public var keep: Bool?
    public var planSHA: String
    public var state: State
    public var timeout: Double
    public var deadline: Date?
    public var steps: [Step]
    /// Who asked (`Acting.words`, or "itself …").
    public var by: String
    public var startedAt: Date
    public var heldPid: Int?
    public var lost: [String]?
    public var outcome: Outcome?

    public init(id: String, agent: String, vendor: String, conversation: String, session: String, command: [String], folder: String,
                planSHA: String, state: State, timeout: Double, by: String, at: Date) {
        self.id = id; self.agent = agent; self.vendor = vendor; self.conversation = conversation; self.session = session
        self.command = command; self.folder = folder; self.planSHA = planSHA; self.state = state; self.timeout = timeout; self.by = by
        startedAt = at; steps = []
    }

    /// 792 (AD-F4): whether the agent this move made goes again — made new (never one that was bound), and the move
    /// cancelled or failed before anything was started in Dozable. Pure.
    public var removesMadeIdentity: Bool {
        madeIdentity == true && heldPid == nil && (state == .cancelled || state == .failed)
    }

    mutating func step(_ words: String, at: Date) {
        steps.append(Step(at: at, words: words))
        if steps.count > 64 { steps.removeFirst(steps.count - 64) }
    }

    /// The live state in words ("waiting for gm to finish its turn — 41 s left").
    public func words(now: Date = Date()) -> String {
        switch state {
        case .waitingIdle:
            let left = deadline.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) }
            return "waiting for \(agent) to finish its turn" + (left.map { " — \($0) s left" } ?? "")
        case .ending: return "ending its terminal copy"
        case .starting: return "starting \(agent) in Dozable"
        case .verifying: return "checking \(agent) holds the same conversation"
        case .done: return "\(agent) runs in Dozable now, as @mac/\(session)"
        case .failed: return "the move failed: " + (outcome?.why ?? "no reason")
        case .cancelled: return "cancelled: " + (outcome?.why ?? "nothing was done")
        }
    }
}

/// `agent-from`'s answer: the move was taken by the daemon (it runs on its own; the caller may end).
public struct AgentMoveAccepted: Codable, Equatable, Sendable {
    public var move: AgentMove
    public var idleNow: Bool
    /// Said at once when it is not idle ("gm isn't idle — waiting up to 60 s for its turn to end").
    public var warning: String?
    public var notes: [String]?
    public init(move: AgentMove, idleNow: Bool) { self.move = move; self.idleNow = idleNow }
}

public enum AgentMoveWords {
    /// "60 s", "5m", "2h", "90" (seconds) → seconds (nil: not a duration, or outside 1 s – 24 h).
    public static func seconds(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        var unit: Double = 1
        var num = t
        for (suffix, u) in [("ms", 0.001), ("s", 1), ("m", 60), ("h", 3600)] where t.hasSuffix(suffix) {
            if suffix == "s", t.hasSuffix("ms") { continue }
            unit = u; num = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces); break
        }
        guard let n = Double(num), n.isFinite else { return nil }
        let v = n * unit
        return (1...86_400).contains(v) ? v : nil
    }

    /// The immediate warning when the holder is not idle.
    public static func notIdle(_ agent: String, verdict: String, timeout: Double) -> String {
        "\(agent) isn't idle (\(verdict)) — waiting up to \(Int(timeout)) s for its turn to end"
    }

    /// The command to run it by hand (variables by NAME only, never a value).
    public static func handCommand(folder: String, argv: [String], carried: [String]) -> String {
        "cd \(shellWord(DisplayPath.tilde(folder))) && " + argv.map(shellWord).joined(separator: " ")
            + (carried.isEmpty ? "" : "   (with its variables \(carried.prefix(12).joined(separator: ", "))\(carried.count > 12 ? ", …" : ""))")
    }

    static func shellWord(_ s: String) -> String {
        if s.hasPrefix("~/") { return "~/" + shellWord(String(s.dropFirst(2))) }
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_./=:@%+,".unicodeScalars.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// One line per child program that listens on a port: the service to make before the move.
    public static func firstSteps(_ kids: [(name: String, ports: [Int], argv: [String]?, cwd: String?)], folder: String) -> [String] {
        var out: [String] = []
        var used = Set<String>()
        for k in kids where !k.ports.isEmpty {
            var base = k.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
            if base.isEmpty { base = "service" }
            var n = base, i = 2
            while used.contains(n) { n = "\(base)-\(i)"; i += 1 }
            used.insert(n)
            let cmd = (k.argv ?? [k.name]).map(shellWord).joined(separator: " ")
            out.append("\(CommandName.current) service add \(n) --mac --folder \(shellWord(DisplayPath.tilde(k.cwd ?? folder))) --port \(k.ports[0]) --no-fence -- \(cmd)")
        }
        return out
    }
}

/// Where moves are kept: `<store>/mac-sessions/moves/<id>.json` (temp-and-rename, 0600 in a 0700 folder).
public struct AgentMoveStore: Sendable {
    public let folder: URL
    /// The store's path resolved (`/tmp` is `/private/tmp`): the files are written with no link anywhere in their path.
    public init(store: URL) { folder = URL(fileURLWithPath: WorkspaceStore.resolved(store.path)).appendingPathComponent("mac-sessions/moves") }

    public func write(_ m: AgentMove) throws {
        do {
            try MacFenceHostFS.ensureDirectory(folder.deletingLastPathComponent().path, mode: 0o700)
            try MacFenceHostFS.ensureDirectory(folder.path, mode: 0o700)
            let d = try HostWire.prettyEncoder.encode(m)
            try MacFenceHostFS.writeAtomically(d, dir: folder.path, name: m.id + ".json", mode: 0o600)
        } catch {
            throw HostError(.failed, "the move's record could not be written in \(DisplayPath.tilde(folder.path)): \(error)")
        }
    }

    public func read(_ id: String) -> AgentMove? {
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), !id.isEmpty,
              let d = try? MacFenceHostFS.readRegular(folder.appendingPathComponent(id + ".json").path, maximum: 1 << 20) else { return nil }
        return try? HostWire.decoder.decode(AgentMove.self, from: d)
    }

    /// Every move, newest first.
    public func all() -> [AgentMove] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { read(String($0.dropLast(5))) }.sorted { $0.startedAt > $1.startedAt }
    }

    /// The newest move of an agent, or the move with that id.
    public func find(_ key: String) -> AgentMove? { read(key) ?? all().first { $0.agent == key } }
}

/// What the move does to the world — injected, so `AgentMoveStateTests` drives it with fakes (no process is ever signalled
/// in a test, no session started); `HostCore+AgentFrom` gives the real one.
public struct AgentMoveSystem: Sendable {
    /// The live holders of a conversation.
    public var holders: @Sendable (String) -> [ConversationHolder]
    public var alive: @Sendable (Int) -> Bool
    /// A signal to ONE process (never a group, never SIGKILL — the runner never asks for it).
    public var signal: @Sendable (Int, Int32) -> Void
    /// The held session started: its program's pid.
    public var start: @Sendable (AgentMove) async throws -> Int?
    /// The held session's pid when it runs already.
    public var heldRunning: @Sendable (String) async -> Int?
    /// The held program's own record (what it holds, its Remote Control session).
    public var heldRecord: @Sendable (Int) -> ConversationHolder?
    public var endHeld: @Sendable (String) async -> Void
    /// The move as kept now (a cancel is seen through it) and keeping it.
    public var load: @Sendable (String) -> AgentMove?
    public var save: @Sendable (AgentMove) -> Void
    /// One line written to the old terminal's output (never read, never typed into).
    public var writeTTY: @Sendable (String, String) -> Void
    public var sleep: @Sendable (Double) async -> Void
    public var now: @Sendable () -> Date

    public init(holders: @escaping @Sendable (String) -> [ConversationHolder], alive: @escaping @Sendable (Int) -> Bool,
                signal: @escaping @Sendable (Int, Int32) -> Void, start: @escaping @Sendable (AgentMove) async throws -> Int?,
                heldRunning: @escaping @Sendable (String) async -> Int?, heldRecord: @escaping @Sendable (Int) -> ConversationHolder?,
                endHeld: @escaping @Sendable (String) async -> Void, load: @escaping @Sendable (String) -> AgentMove?,
                save: @escaping @Sendable (AgentMove) -> Void, writeTTY: @escaping @Sendable (String, String) -> Void,
                sleep: @escaping @Sendable (Double) async -> Void, now: @escaping @Sendable () -> Date) {
        self.holders = holders; self.alive = alive; self.signal = signal; self.start = start; self.heldRunning = heldRunning
        self.heldRecord = heldRecord; self.endHeld = endHeld; self.load = load; self.save = save; self.writeTTY = writeTTY
        self.sleep = sleep; self.now = now
    }
}

/// The move's state machine (`AgentMoveStateTests`). Each state is resumable from the record alone (a daemon restart).
public struct AgentMoveRunner: Sendable {
    public struct Timing: Sendable {
        public var poll: Double = 1
        /// How long a signal is given before the next (15 s each).
        public var endWait: Double = 15
        public var verifyWait: Double = 30
        /// Idle on this many looks in a row (a poll apart) before it is ended…
        public var idleLooks = 3
        /// …spanning at least this long (792: right after a prompt is typed the record can still say `idle` for about a
        /// second while the turn has begun; a turn always shows `busy` once the record catches up).
        public var idleSpan: Double = 2
        public init() {}
    }

    public let system: AgentMoveSystem
    public let timing: Timing
    public init(system: AgentMoveSystem, timing: Timing = Timing()) { self.system = system; self.timing = timing }

    /// Run `m` to its end from whatever state it is in. Returns the finished move (kept at each step).
    public func run(_ start: AgentMove) async -> AgentMove {
        var m = start
        var idleLooks = 0
        var idleSince: Date?
        func go(_ s: AgentMove.State, _ words: String) {
            m.state = s
            m.step(words, at: system.now())
            system.save(m)
        }
        func finish(_ s: AgentMove.State, why: String, hand: Bool = false) {
            var o = m.outcome ?? AgentMove.Outcome()
            o.why = why
            if hand { o.handCommand = AgentMoveWords.handCommand(folder: m.folder, argv: m.command, carried: m.carriedNames ?? []) }
            m.outcome = o
            go(s, why)
        }
        while !m.state.finished {
            switch m.state {
            case .waitingIdle:
                if let now = system.load(m.id), now.state == .cancelled { return now }
                let hs = system.holders(m.conversation)
                guard let src = m.source else { go(.starting, "nothing holds it: starting it"); continue }
                if hs.isEmpty { go(.starting, "its terminal copy ended (pid \(src.pid))"); continue }
                if hs.count > 1 || hs[0].pid != src.pid {
                    finish(.failed, why: "another program holds conversation \(m.conversation) now (pid \(hs.map { String($0.pid) }.joined(separator: ", "))) — nothing was done; your conversation is intact")
                    continue
                }
                if ClaudeResume.idle(hs[0]).isIdle {
                    if idleLooks == 0 { idleSince = system.now() }
                    idleLooks += 1
                    if idleLooks >= timing.idleLooks, let since = idleSince, system.now().timeIntervalSince(since) >= timing.idleSpan {
                        go(.ending, "\(m.agent) is idle: ending its terminal copy (pid \(src.pid))"); continue
                    }
                } else {
                    idleLooks = 0
                    idleSince = nil
                }
                if let d = m.deadline, system.now() >= d {
                    finish(.cancelled, why: "\(m.agent) did not finish its turn within \(Int(m.timeout)) s — nothing was done (a turn is never cut); "
                           + "run it again with a longer --timeout, like --timeout \(Int(max(m.timeout * 5, 300))) s")
                    continue
                }
                await system.sleep(timing.poll)
            case .ending:
                guard let src = m.source else { go(.starting, "nothing to end"); continue }
                func gone() -> Bool { !system.alive(src.pid) && !system.holders(m.conversation).contains { $0.pid == src.pid } }
                func waitGone() async -> Bool {
                    var waited = 0.0
                    while waited < timing.endWait {
                        if gone() { return true }
                        await system.sleep(timing.poll); waited += timing.poll
                    }
                    return gone()
                }
                var ended = gone()
                // 792: one last read right before the hang-up — a turn begun since the last look sends it back to waiting;
                // nothing is ever signalled on an idle that is not idle NOW.
                if !ended, let h = system.holders(m.conversation).first(where: { $0.pid == src.pid }), !ClaudeResume.idle(h).isIdle {
                    idleLooks = 0; idleSince = nil
                    go(.waitingIdle, "\(m.agent) began a turn just before the hang-up — waiting for it to end; nothing was done")
                    continue
                }
                if !ended {
                    system.signal(src.pid, SIGHUP)
                    m.step("sent a hang-up to pid \(src.pid) (what closing its terminal does)", at: system.now()); system.save(m)
                    ended = await waitGone()
                }
                if !ended {
                    system.signal(src.pid, SIGTERM)
                    m.step("pid \(src.pid) is still running after the hang-up: sent SIGTERM", at: system.now()); system.save(m)
                    ended = await waitGone()
                }
                // Never SIGKILL: a copy that does not end keeps its conversation, and nothing is started beside it.
                guard ended else {
                    finish(.failed, why: "pid \(src.pid) didn't end; nothing was started; your conversation is intact (it still runs"
                           + (src.tty.map { " in \(($0 as NSString).lastPathComponent))" } ?? ")"))
                    continue
                }
                if let t = src.tty {
                    system.writeTTY(t, "\r\nThis conversation moved into Dozable as \(m.agent) — \(CommandName.current) attach @mac \(m.session)\r\n")
                }
                go(.starting, "its terminal copy ended")
            case .starting:
                if let pid = await system.heldRunning(m.session) {
                    m.heldPid = pid
                    go(.verifying, "@mac/\(m.session) runs (pid \(pid))")
                    continue
                }
                let others = system.holders(m.conversation)
                guard others.isEmpty else {
                    finish(.failed, why: "conversation \(m.conversation) is open in another program (pid \(others.map { String($0.pid) }.joined(separator: ", "))) — not started beside it; your conversation is intact")
                    continue
                }
                do {
                    m.heldPid = try await system.start(m)
                    go(.verifying, "started @mac/\(m.session)" + (m.heldPid.map { " (pid \($0))" } ?? ""))
                } catch {
                    finish(.failed, why: "it did not start: \(HostError.from(error).message) — your conversation is intact: nothing deletes it", hand: true)
                }
            case .verifying:
                var waited = 0.0
                var rec: ConversationHolder?
                let wantRemote = m.source?.remote != nil
                while waited < timing.verifyWait {
                    if m.heldPid == nil { m.heldPid = await system.heldRunning(m.session) }
                    if let p = m.heldPid, let r = system.heldRecord(p) {
                        rec = r
                        if r.conversation != m.conversation || !wantRemote || r.remote != nil { break }
                    }
                    await system.sleep(timing.poll); waited += timing.poll
                }
                var o = m.outcome ?? AgentMove.Outcome()
                o.session = m.session
                o.lost = m.lost
                if let r = rec, r.conversation != m.conversation {
                    await system.endHeld(m.session)
                    m.outcome = o
                    finish(.failed, why: "it opened another conversation (\(r.conversation)) — the held copy was ended; your conversation is intact", hand: true)
                    continue
                }
                o.resumedID = rec?.conversation
                o.remoteControl = Self.remote(before: m.source?.remote, after: rec?.remote, seen: rec != nil)
                m.outcome = o
                var words = "\(m.agent) runs in Dozable as @mac/\(m.session)"
                if rec == nil { words += " (its conversation is not confirmed yet: its Claude Code wrote no record in \(Int(timing.verifyWait)) s)" }
                else { words += ": the same conversation" }
                switch o.remoteControl {
                case "same": words += ", the same Remote Control link"
                case "new": words += "; Remote Control came back with a new link (the old session was gone) — open it again on the phone"
                case "unknown": words += "; Remote Control is not back yet"
                default: break
                }
                go(.done, words)
            case .done, .failed, .cancelled:
                break
            }
        }
        return m
    }

    /// Remote Control after the move, compared with before (pure).
    public static func remote(before: String?, after: String?, seen: Bool) -> String {
        guard let b = before else { return after == nil ? "off" : "new" }
        guard seen, let a = after else { return "unknown" }
        return a == b ? "same" : "new"
    }
}
