import Darwin
import Foundation
import Security

/// 790b — which macOS login a process belongs to, and whether that login is still alive (788.B2; the 28 Nov outage: the
/// kernel killed WindowServer, the GUI login ended without a reboot, and every process started in it kept running — the doz
/// daemon and its agents among them — with no DNS, no user lookup and no Keychain, because each per-login service they look
/// up through their inherited bootstrap port is gone).
///
/// Two facts, each through a seam:
///   · the **login generation** — the audit session id (`ai_asid`; `SessionGetInfo`'s security session id is the same number,
///     read without the deprecated audit API). The daemon records its own in `HostStatus.loginSession`; every holder it starts
///     records it in `MacSessionRecord.loginSession`; the held marker records the one it was written in. A process keeps its
///     asid for life and the kernel never reuses one still held, so the same asid is the same login — but nothing DECIDES
///     "dead" from the asid alone (it is correct whether or not an asid would survive);
///   · **liveness**, decided by `managername` plus the user lookup (the peer's review, 790.03 #2): `launchctl managername`, run
///     by this process (it inherits this process's bootstrap), prints `Aqua` in a live GUI login — a daemon started from a
///     live login's Terminal counts as good (790.03 s2) — and "Could not get manager name." (exit 6) in a dead one, where
///     `getpwuid` of our own uid also fails. Both failing is a dead login; anything else that is not `Aqua` (an ssh session's
///     `Background`, a launchctl that could not run) is `background`. DNS never decides: a tailnet resolver's hiccup fails DNS
///     in a live login (`AgentHealth`: "network trouble").
///
/// TEST SEAMS (guarded runs only): `DOZ_TEST_LOGIN_SESSION=N` is the asid; with it, `managername` is asked of the
/// `DOZ_TEST_LAUNCHCTL` seam (the fake answers `FAKE_LAUNCHCTL_MANAGERNAME`, `fail` = exit 6) and the user lookup of
/// `DOZ_TEST_HEALTH_USER` (`fail`). A guarded run WITHOUT `DOZ_TEST_LOGIN_SESSION` looks at nothing of the real login:
/// no asid, live.
public enum LoginGeneration {
    public enum State: String, Codable, Sendable {
        /// `managername` says Aqua: a live GUI login (a Terminal in it included).
        case live
        /// `managername` fails and our own user cannot be looked up: the login this process was in has ended.
        case dead
        /// Neither: not a GUI login (ssh's `Background`), or launchd could not be asked while the user lookup works.
        case background
    }

    /// What was looked at.
    public struct Facts: Codable, Equatable, Sendable {
        public var asid: Int32?
        /// `launchctl managername`'s answer (nil: it failed) and its exit.
        public var managername: String?
        public var managernameExit: Int32
        public var userResolves: Bool
        public init(asid: Int32?, managername: String?, managernameExit: Int32, userResolves: Bool) {
            self.asid = asid; self.managername = managername; self.managernameExit = managernameExit; self.userResolves = userResolves
        }
    }

    /// The decider (pure — `AgentHealthTests`).
    public static func decide(_ f: Facts) -> State {
        if f.managernameExit == 0, f.managername == "Aqua" { return .live }
        if f.managername == nil || f.managernameExit != 0, !f.userResolves { return .dead }
        return .background
    }

    /// Whether `other` (a daemon's, a record's, a held marker's asid) is a DIFFERENT login from `mine`. nil when either is
    /// unknown — then the caller decides from the probes alone.
    public static func differs(_ other: Int32?, from mine: Int32?) -> Bool? {
        guard let other, let mine, other > 0, mine > 0 else { return nil }
        return other != mine
    }

    // MARK: looking (effectful)

    /// This process's audit session id. Guarded: the seam, or nil. 934: a process keeps its asid for life, so the real one is
    /// read once (the seam is read each time — a test changes it).
    public static func asid(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Int32? {
        if TestSafety.guarded(env) {
            return env["DOZ_TEST_LOGIN_SESSION"].flatMap { Int32($0.split(separator: ":").first ?? "") }
        }
        return ownAsid
    }

    private static let ownAsid: Int32? = {
        var sid = SecuritySessionId()
        var bits = SessionAttributeBits()
        guard SessionGetInfo(SecuritySessionId(bitPattern: -1), &sid, &bits) == errSessionSuccess else { return nil }
        let v = Int32(bitPattern: UInt32(sid))
        return v > 0 ? v : nil
    }()

    /// 934: how old the daemon's look at its login may be when a ping answers from it (`HostCore.cachedLogin`); a look is
    /// taken every `lookSeconds` in the background (`HostCore.runLoginLooks`).
    public static let lookSeconds: Double = 10
    public static let cacheSeconds: Double = 30

    /// 934: `state`, on a thread of its own — the look runs `launchctl` and waits for it, which must block neither an actor
    /// nor the cooperative pool (the 4 s pings: every look ran on the daemon's actor, one after another).
    public static func stateOffThread(environment env: [String: String]) async -> (State, Facts) {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: state(environment: env)) }
        }
    }

    /// Whether this process can look its own user up (`getpwuid_r`). Guarded: `DOZ_TEST_HEALTH_USER=fail` says no.
    public static func userResolves(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if TestSafety.guarded(env) { return env["DOZ_TEST_HEALTH_USER"] != "fail" }
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buf = [CChar](repeating: 0, count: 4096)
        return getpwuid_r(getuid(), &pwd, &buf, buf.count, &result) == 0 && result != nil
    }

    /// `launchctl managername` in this process's context.
    static func managername(_ lc: Launchctl) -> (String?, Int32) {
        let r = lc.run(["managername"], timeout: 5)
        let t = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.ok && !t.isEmpty && !t.contains(" ") ? t : nil, r.code)
    }

    private static let looksLock = NSLock()
    nonisolated(unsafe) private static var looksCount = 0

    /// 934: how many looks (`launchctl managername` runs) this process has made — a ping's answer must make none.
    public static var looks: Int {
        looksLock.lock()
        defer { looksLock.unlock() }
        return looksCount
    }

    /// The facts of THIS process's login, now. A guarded run with no `DOZ_TEST_LOGIN_SESSION`: live, nothing looked at.
    public static func facts(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Facts {
        if TestSafety.guarded(env), (env["DOZ_TEST_LOGIN_SESSION"] ?? "").isEmpty {
            return Facts(asid: nil, managername: "Aqua", managernameExit: 0, userResolves: true)
        }
        looksLock.lock()
        looksCount += 1
        looksLock.unlock()
        let lc = Launchctl.current(environment: env)
        let (name, code) = managername(lc)
        return Facts(asid: asid(environment: env), managername: name, managernameExit: code, userResolves: userResolves(environment: env))
    }

    /// The state of this process's login, now.
    public static func state(environment env: [String: String] = ProcessInfo.processInfo.environment) -> (State, Facts) {
        let f = facts(environment: env)
        return (decide(f), f)
    }

    /// What to do about a daemon in `state`, said where it shows (status, doctor).
    public static func advice(_ state: State) -> String? {
        switch state {
        case .live: return nil
        case .dead:
            return "the login this daemon was started in has ended (macOS ended it without a restart — WindowServer quit): it and "
                + "its agents have no DNS, user lookup or Keychain. Log in again: the login item replaces it within 15 minutes "
                + "(\(CommandName.current) daemon start --login-item does it now), or \(CommandName.current) daemon restart from a Terminal in your login"
        case .background:
            return "this daemon was not started from your desktop login (ssh?) — kept agents wait for a daemon from your login; "
                + "the login item replaces it, or \(CommandName.current) daemon restart from a Terminal on the Mac"
        }
    }
}

/// 790b: the processes still running from an OLDER login (doctor's "stranded" list — 790.03 #3: on 28 Nov the sessions the new
/// daemon had not started, and Claude Code's own background host, stayed in the dead login). Another process's asid cannot be
/// read without root, so the generation of the GUI is told by WindowServer's own start: a process of yours, re-parented to
/// launchd, started BEFORE the running WindowServer started, outlived the login it was started in. Only Dozable's own
/// programs and Claude Code's background host are named (never anyone else's). Pure `stranded` — `AgentHealthTests`.
public enum StrandedProcesses {
    public struct Proc: Equatable, Sendable {
        public var pid: Int32
        public var ppid: Int32
        public var uid: uid_t
        public var startedAt: Date
        public var name: String
        public var path: String
        public var args: [String]
        public init(pid: Int32, ppid: Int32, uid: uid_t, startedAt: Date, name: String, path: String, args: [String] = []) {
            self.pid = pid; self.ppid = ppid; self.uid = uid; self.startedAt = startedAt; self.name = name; self.path = path; self.args = args
        }
    }

    public struct Found: Codable, Equatable, Sendable {
        public var pid: Int32
        public var what: String
        public var startedAt: Date
        /// `this-store` (this Dozable's own), `other-store` (another Dozable store's), `claude` (Claude Code's own).
        public var whose: String
        /// What to do about it.
        public var todo: String
    }

    /// The `--store PATH` a doz process was started with (nil: none given).
    static func storeArg(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--store"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// What kind of program it is, whose, and what to do — in words (nil: not one doctor names). `store`: this Dozable's
    /// store; `command`: the name this Dozable is run by.
    static func describe(_ p: Proc, store: String?, command: String) -> (what: String, whose: String, todo: String)? {
        let base = (p.path as NSString).lastPathComponent
        if base == "doz" || base == "deckhold-mac" {
            let st = storeArg(p.args)
            let same = st != nil && store != nil && URL(fileURLWithPath: st!).standardizedFileURL.path == URL(fileURLWithPath: store!).standardizedFileURL.path
            let prog = base == "doz" ? "doz " + p.args.dropFirst().prefix(2).joined(separator: " ") : "an agent's holder (deckhold-mac)"
            if same {
                let todo = p.args.dropFirst().prefix(1) == ["ui"] ? "\(command) ui stop, then \(command) ui (it starts again in this login)"
                    : "kill \(p.pid), then \(command) daemon start"
                return ("this Dozable's own " + prog, "this-store", todo)
            }
            return ("another Dozable store's " + prog + (st.map { " (store " + DisplayPath.tilde($0) + ")" } ?? ""), "other-store",
                    "stop it with that Dozable's own command, or kill \(p.pid)")
        }
        if base == "claude" || p.name == "claude" {
            let a = p.args.dropFirst().prefix(2).joined(separator: " ")
            if a.hasPrefix("daemon run") { return ("Claude Code's own background host (claude daemon run)", "claude", "quit Claude Code's sessions, then kill \(p.pid)") }
            if a.hasPrefix("bg-pty-host") { return ("Claude Code's own background session (claude bg-pty-host)", "claude", "quit it, then start it again") }
        }
        return nil
    }

    static func what(_ p: Proc) -> String? { describe(p, store: nil, command: "doz")?.what }

    /// The stranded ones in `procs`: yours, parent launchd, named, started before `windowServerStart`.
    public static func stranded(_ procs: [Proc], uid: uid_t, windowServerStart: Date?, store: String? = nil, command: String = "doz") -> [Found] {
        guard let ws = windowServerStart else { return [] }
        return procs.compactMap { p in
            guard p.uid == uid, p.ppid == 1, p.startedAt < ws.addingTimeInterval(-1), let d = describe(p, store: store, command: command) else { return nil }
            return Found(pid: p.pid, what: d.what, startedAt: p.startedAt, whose: d.whose, todo: d.todo)
        }.sorted { ($0.whose == "this-store" ? 0 : 1, $0.startedAt) < ($1.whose == "this-store" ? 0 : 1, $1.startedAt) }
    }

    /// The process table now (this user's, plus WindowServer's start). Guarded: nothing is looked at (`nil`).
    public static func look(environment env: [String: String] = ProcessInfo.processInfo.environment) -> (procs: [Proc], windowServer: Date?)? {
        if TestSafety.guarded(env) { return nil }
        return scan()
    }

    /// The scan itself (read only). Every process through `sysctl(KERN_PROC_ALL)` — `proc_pidinfo` refuses another user's
    /// process (WindowServer runs as `_windowserver`: EPERM, which left the WindowServer start unknown and the list empty).
    static func scan() -> (procs: [Proc], windowServer: Date?) {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return ([], nil) }
        size += 64 * MemoryLayout<kinfo_proc>.stride
        var kps = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard kps.withUnsafeMutableBytes({ sysctl(&mib, 4, $0.baseAddress, &size, nil, 0) }) == 0 else { return ([], nil) }
        let n = size / MemoryLayout<kinfo_proc>.stride
        var out: [Proc] = []
        var ws: Date?
        let me = getuid()
        for kp in kps.prefix(n) {
            let pid = kp.kp_proc.p_pid
            guard pid > 1 else { continue }
            let t = kp.kp_proc.p_starttime
            let start = Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
            let name = withUnsafeBytes(of: kp.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if name == "WindowServer" { ws = max(ws ?? .distantPast, start); continue }
            let uid = kp.kp_eproc.e_ucred.cr_uid
            let ppid = kp.kp_eproc.e_ppid
            guard uid == me, ppid == 1 else { continue }
            var buf = [CChar](repeating: 0, count: 4096)
            let len = proc_pidpath(pid, &buf, UInt32(buf.count))
            let path = len > 0 ? String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
            let p = Proc(pid: pid, ppid: ppid, uid: uid, startedAt: start, name: name, path: path, args: arguments(pid))
            if describe(p, store: nil, command: "doz") != nil { out.append(p) }
        }
        return (out, ws)
    }

    /// A process's argv (`KERN_PROCARGS2`; empty when not readable).
    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }          // the executable path
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        while i < size, args.count < min(argc, 16) {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}

/// 797 (D-F10) — which login a session's program on this Mac runs in, as against THIS daemon's, at a daemon's start and at
/// every look. Every holder records the asid of the daemon that started it (`MacSessionRecord.loginSession`); a daemon
/// adopting it later used to call every difference "left in the old login (not kept) — they run without DNS or Keychain".
/// That conflated two things:
///   · the holder's LOGIN ended (28 Nov: WindowServer quit; what was started in that login lost DNS, the user lookup and
///     the Keychain) — and
///   · the DAEMON changed login: an upgrade (or `daemon restart`) whose new daemon came up in another login than the old
///     one. On the 0.60.14 upgrade the first `doz` came over ssh and the new daemon started THERE (D-F8), while every
///     worker still ran, healthy, in the desktop login the 0.60.13 daemon had started them in — and all were listed as
///     left behind. The reverse also happens: a daemon started over ssh starts its agents in that background login, and
///     the desktop's daemon that replaces it adopts them still there.
/// An asid alone cannot tell these apart, and another process's asid cannot be read without root. What tells them apart is
/// the GUI login's own generation: a GUI login that ends takes its WindowServer with it, and the next login starts a new one
/// (`StrandedProcesses` reads the same fact). So, for a holder whose recorded asid differs from this daemon's:
///   · its program started BEFORE the running WindowServer did → its login ENDED (`ended`): left, and listed — never
///     restarted silently (790b's rule, unchanged);
///   · it started after it, and this daemon is in the live desktop login → its login is alive and is NOT the desktop's: a
///     background login (ssh, or a launchd background job) — `background`; its program has none of the desktop's Keychain
///     (an unfenced Claude Code reads its login there), so the daemon brings an unfenced Claude Code agent into its own login
///     (`HostCore.bringIntoThisLogin`, said in one line per session); a fenced one reaches its model and keys through this
///     daemon, and is only adopted;
///   · it started after it, and this daemon is NOT in the desktop login (the D-F8 case: the daemon itself is the one in
///     the wrong place, said by its own health) → `elsewhere`: adopted, nothing said — the holder may well be in the desktop;
///   · either start unknown → `unknown`: listed as before (nothing is claimed that was not looked at).
/// An upgrade within one login keeps the asid: `same`, adopted, pids kept.
public enum HolderLogin {
    public enum Where: String, Equatable, Sendable {
        case same, ended, background, elsewhere, unknown
        /// Listed as "left in the old login".
        public var leftBehind: Bool { self == .ended || self == .unknown }
    }

    /// The decider (pure — `HolderLoginTests`).
    public static func decide(record: Int32?, daemon: Int32?, daemonState: LoginGeneration.State, programStart: Date?,
                              windowServerStart: Date?) -> Where {
        guard LoginGeneration.differs(record, from: daemon) == true else { return .same }
        guard let p = programStart, let ws = windowServerStart else { return .unknown }
        if p < ws.addingTimeInterval(-1) { return .ended }
        return daemonState == .live ? .background : .elsewhere
    }

    // MARK: looking (effectful, read only)

    /// When process `pid` started (`KERN_PROC_PID`). Guarded: `DOZ_TEST_PROGRAM_START` (seconds since 1970), else nil.
    public static func programStart(_ pid: Int?, environment env: [String: String] = ProcessInfo.processInfo.environment) -> Date? {
        if TestSafety.guarded(env) { return env["DOZ_TEST_PROGRAM_START"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
        guard let pid, pid > 1 else { return nil }
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0, kp.kp_proc.p_pid == Int32(pid) else { return nil }
        let t = kp.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }

    private static let cache = NSLock()
    nonisolated(unsafe) private static var cached: (at: Date, value: Date?)?

    /// When the running WindowServer started (nil: none runs, or it could not be read); looked at most every 30 s.
    /// Guarded: `DOZ_TEST_WINDOWSERVER_START` (seconds since 1970), else nil.
    public static func windowServerStart(environment env: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date()) -> Date? {
        if TestSafety.guarded(env) { return env["DOZ_TEST_WINDOWSERVER_START"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) } }
        cache.lock()
        defer { cache.unlock() }
        if let c = cached, now.timeIntervalSince(c.at) < 30 { return c.value }
        let v = StrandedProcesses.windowServerStart()
        cached = (now, v)
        return v
    }
}

extension StrandedProcesses {
    /// 797: the running WindowServer's start alone (read only; `scan` without the per-process reads).
    static func windowServerStart() -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += 64 * MemoryLayout<kinfo_proc>.stride
        var kps = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard kps.withUnsafeMutableBytes({ sysctl(&mib, 4, $0.baseAddress, &size, nil, 0) }) == 0 else { return nil }
        var ws: Date?
        for kp in kps.prefix(size / MemoryLayout<kinfo_proc>.stride) where kp.kp_proc.p_pid > 1 {
            let name = withUnsafeBytes(of: kp.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name == "WindowServer" else { continue }
            let t = kp.kp_proc.p_starttime
            ws = max(ws ?? .distantPast, Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6))
        }
        return ws
    }
}
