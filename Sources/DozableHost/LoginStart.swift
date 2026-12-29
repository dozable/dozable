import Darwin
import Foundation
import DozableKit

/// 694 — `doz daemon start --login-item`: what the login item's job runs, at login and every 15 minutes. It decides
/// (`decide`, pure — `LoginStartTests`), does at most one thing, writes ONE line to `<store>/login-item.log`, and exits 0
/// within seconds (≤ 300 ms when there is nothing to do). It never becomes the daemon: a daemon it starts is started the
/// usual way (`HostLauncher.spawn` — parent launchd, its own session), from the STABLE path.
///
///   (a) `<store>/daemon.held` is newer than this boot AND was written in this login (790b: it records the login's asid; a
///       hold from a login that has ended is no hold — the 28 Nov outage's "kickstart started nothing while held"):
///       `doz daemon stop` was the person's last word — nothing;
///   (e) 790b: a daemon answers from a login that is not live (`HostStatus.login` dead or background) while THIS job runs in
///       a live one, and it is not this login (`loginSession` differs, or either is unknown): a SURVIVOR — asked to hand over
///       (`daemon-handover`, `dead-login`: it hibernates its sandboxes, ends its kept agents' holders as resumable, exits),
///       then (d); the new daemon resumes the kept agents and lists the rest as left in the old login. Only this store's
///       daemon is ever asked (its own socket): a daemon on another store is never a survivor;
///   (b) a daemon answers: nothing — unless it cannot read the login keychain (started over ssh) and runs nothing (no
///       sandbox, no preparation, no fenced or kept session) while THIS session can: then it is asked to stop, and (d);
///   (c) `daemon.always_on` is off and nothing is kept: nothing;
///   (d) start one, and wait (≤ 90 s) for its socket.
public enum LoginStart {
    public enum Action: Equatable, Sendable {
        case held
        case running(Int32)
        case replaceLocked(Int32)
        /// 790b: a daemon in a login that has ended (or that is not a desktop login): hand over, then start.
        case replaceSurvivor(Int32)
        case notNeeded
        case start
    }

    /// What a running daemon reports, as far as the decision needs it.
    public struct Daemon: Equatable, Sendable {
        public var pid: Int32
        public var keychainLocked: String?
        public var live: [String]
        public var preparations: [String]
        public var fenced: [String]
        public var keepers: Int
        /// 790b: its login (nil: an older daemon — never a survivor) and that login's asid.
        public var login: LoginGeneration.State?
        public var loginSession: Int32?
        public init(pid: Int32, keychainLocked: String?, live: [String] = [], preparations: [String] = [], fenced: [String] = [], keepers: Int = 0,
                    login: LoginGeneration.State? = .live, loginSession: Int32? = nil) {
            self.pid = pid; self.keychainLocked = keychainLocked; self.live = live; self.preparations = preparations
            self.fenced = fenced; self.keepers = keepers; self.login = login; self.loginSession = loginSession
        }
        public init(_ st: HostStatus) {
            self.init(pid: st.pid, keychainLocked: st.keychainLocked, live: st.liveSandboxes, preparations: st.preparations ?? [],
                      fenced: st.fencedSessions ?? [], keepers: st.keepers ?? 0,
                      login: st.login.flatMap(LoginGeneration.State.init(rawValue:)), loginSession: st.loginSession)
        }
        /// Nothing a new daemon would cost: no sandbox with a VM, no preparation, no session on this Mac it serves or keeps.
        public var idle: Bool { live.isEmpty && preparations.isEmpty && fenced.isEmpty && keepers == 0 }
    }

    /// THIS job's login: its asid (nil: unknown) and its state.
    public struct Me: Equatable, Sendable {
        public var asid: Int32?
        public var state: LoginGeneration.State
        public init(asid: Int32? = nil, state: LoginGeneration.State = .live) { self.asid = asid; self.state = state }
    }

    /// `heldAt`: the held marker's time (nil: none), `heldLogin` the login it was written in (nil: an older marker, or
    /// unknown). `selfLocked`: THIS process cannot read the login keychain either (a person ran it from ssh) — then a locked
    /// daemon is not worth replacing. `me`: this job's login.
    public static func decide(heldAt: Date?, heldLogin: Int32? = nil, bootTime: Date, daemon: Daemon?, alwaysOn: Bool, keepers: Int,
                              selfLocked: Bool = false, me: Me = Me()) -> Action {
        if let h = heldAt, h > bootTime, LoginGeneration.differs(heldLogin, from: me.asid) != true { return .held }
        if let d = daemon {
            // 790b (e): a survivor of a login that is not live, seen from a live one that is not its own.
            if me.state == .live, let l = d.login, l != .live, LoginGeneration.differs(d.loginSession, from: me.asid) != false {
                return .replaceSurvivor(d.pid)
            }
            if d.keychainLocked != nil, d.idle, !selfLocked { return .replaceLocked(d.pid) }
            return .running(d.pid)
        }
        if !alwaysOn && keepers == 0 { return .notNeeded }
        return .start
    }

    // MARK: the held marker

    /// When `doz daemon stop` held the daemon (nil: not held).
    public static func heldAt(_ store: DozableStore) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: store.heldFile.path))?[.modificationDate] as? Date
    }

    /// `doz daemon stop` while always on: the 15-minute look starts nothing until the next boot, any command's start, or
    /// (790b) a login other than `asid`'s — the login it was written in, recorded in it.
    public static func hold(_ store: DozableStore, asid: Int32? = LoginGeneration.asid()) {
        try? store.ensureDirectory()
        let login = asid.map { "login \($0)\n" } ?? ""
        try? Data(("held by \(CommandName.current) daemon stop — removed by the next command that starts the daemon\n" + login).utf8).write(to: store.heldFile, options: .atomic)
    }

    /// 790b: the login the held marker was written in (nil: none recorded — a marker from before 790b).
    public static func heldLogin(_ store: DozableStore) -> Int32? {
        guard let t = try? String(contentsOf: store.heldFile, encoding: .utf8) else { return nil }
        for line in t.split(separator: "\n") where line.hasPrefix("login ") { return Int32(line.dropFirst("login ".count)) }
        return nil
    }

    /// Any start of a daemon lets go of the hold.
    public static func release(_ store: DozableStore) { unlink(store.heldFile.path) }

    /// 840 (#741): whether `doz daemon stop` holds the store now — the marker is newer than this boot and was written in
    /// this login (the job's rule (a)). A client that LOST its daemon (a reconnect) starts none while it holds
    /// (`HostClient.connect(respectStop:)`); a person's command starts one and lets go of it.
    public static func isHeld(_ store: DozableStore, environment env: [String: String] = ProcessInfo.processInfo.environment,
                              asid: Int32? = LoginGeneration.asid()) -> Bool {
        guard let h = heldAt(store) else { return false }
        return h > bootTime(environment: env) && LoginGeneration.differs(heldLogin(store), from: asid) != true
    }

    // MARK: the boot time

    /// This boot's time (`kern.boottime`); in a test run, `DOZ_TEST_BOOT_TIME` (seconds since 1970) stands in for it.
    public static func bootTime(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Date {
        if TestSafety.testRun(env), let s = env["DOZ_TEST_BOOT_TIME"], let t = Double(s) { return Date(timeIntervalSince1970: t) }
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    // MARK: the log

    /// One line in `<store>/login-item.log` (the menu bar app's job has no StandardOutPath: doz writes its own line). Cut back
    /// to empty above 256 KiB.
    public static func log(_ store: DozableStore, _ line: String, now: Date = Date()) {
        let url = store.loginItemLog
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > DaemonLoginItem.logLimit {
            _ = truncate(url.path, 0)
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let d = Data("\(ISODates.string(now)) \(CommandName.current) daemon start --login-item (pid \(getpid())): \(line)\n".utf8)
        _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: the job

    /// Run the job for `store`. Always returns 0 (launchd needs no exit code; what happened is in the log).
    public static func run(store: DozableStore, environment env: [String: String] = ProcessInfo.processInfo.environment) -> Int32 {
        TestSafety.checkStore(store.root)
        try? store.ensureDirectory()
        let settings = DozableSettings.load(environment: env)
        let alwaysOn = settings.bool(SettingKey.alwaysOn)
        // Kept sessions come later (then the store's kept records count here); chat on counts as one: it needs the daemon.
        let keepers = settings.bool(SettingKey.chatEnabled) ? 1 : 0
        var daemon: Daemon?
        // 934: the survivor's login looked at NOW (a ping answers from a look up to 30 s old otherwise).
        var ping = HostRequest(.ping)
        ping.freshLogin = true
        if HostClient.connectAny(store).map({ close($0); return true }) == true,
           let m = try? HostClient.request(ping, store: store, autostart: false), m.ok == true,
           let st = try? m.result?.decode(HostStatus.self) {
            daemon = Daemon(st)
        }
        let selfLocked = HostSessionKind.lockedReason(environment: env) != nil
        let (myState, myFacts) = LoginGeneration.state(environment: env)
        let me = Me(asid: myFacts.asid, state: myState)
        let action = decide(heldAt: heldAt(store), heldLogin: heldLogin(store), bootTime: bootTime(environment: env), daemon: daemon,
                            alwaysOn: alwaysOn, keepers: keepers, selfLocked: selfLocked, me: me)
        switch action {
        case .held:
            log(store, "held — \(CommandName.current) daemon stop was the last word in this login; nothing started (until a doz command, or the next login)")
            return 0
        case .replaceSurvivor(let pid):
            let d = daemon
            log(store, "the running daemon (pid \(pid)) is in a login that is \(d?.login?.rawValue ?? "not live")"
                + (d?.loginSession.map { " (login \($0)" + (me.asid.map { "; this is login \($0))" } ?? ")") } ?? "")
                + " — asking it to hand over (its sandboxes hibernate; its kept agents resume here)")
            var req = HostRequest(.daemonHandover)
            req.handoverReason = "dead-login"
            let answer = try? HostClient.request(req, store: store, autostart: false)
            if answer?.ok != true {
                log(store, "the daemon (pid \(pid)) did not hand over: \(answer?.error?.message ?? "no answer") — left as it is")
                if answer?.error != nil { return 0 }
            }
            let deadline = Date().addingTimeInterval(120)
            while (store.hostIsRunning() || kill(pid, 0) == 0) && Date() < deadline { usleep(100_000) }
            if store.hostIsRunning() || kill(pid, 0) == 0 {
                log(store, "the daemon (pid \(pid)) did not exit within 120 s of its hand-over — left as it is")
                return 0
            }
            log(store, "replace-survivor: the daemon (pid \(pid)) handed over and exited — starting one in this login")
        case .running(let pid):
            if daemon?.keychainLocked != nil {
                log(store, "a daemon runs (pid \(pid)); it cannot read the login keychain, but it serves something — left running")
            } else {
                log(store, "a daemon runs (pid \(pid)) — nothing to do")
            }
            return 0
        case .notNeeded:
            log(store, "daemon.always_on is off and nothing is kept — nothing to start")
            return 0
        case .replaceLocked(let pid):
            log(store, "the running daemon (pid \(pid)) cannot read the login keychain and runs nothing — replacing it with one started here")
            _ = try? HostClient.request(HostRequest(.hostStop), store: store, autostart: false)
            let deadline = Date().addingTimeInterval(30)
            while store.hostIsRunning() && Date() < deadline { usleep(50_000) }
            if store.hostIsRunning() {
                log(store, "the locked daemon (pid \(pid)) did not stop within 30 s — left as it is")
                return 0
            }
        case .start:
            break
        }
        let program = StableExecutable.path()
        do {
            let pid = try HostLauncher.spawn(store: store, executable: FileManager.default.isExecutableFile(atPath: program) ? program : HostLauncher.executablePath)
            if HostClient.waitForHost(store: store, seconds: 90) {
                log(store, "started the daemon (pid \(pid), \(program))")
            } else {
                log(store, "started the daemon (pid \(pid)) but it did not answer within 90 s — see \(store.logFile.path)")
            }
        } catch {
            log(store, "could not start the daemon: \(error)")
        }
        return 0
    }
}

/// 694 — how a CLIENT starts a daemon (`HostClient.connect(autostart:)`, `doz daemon start`, `doz daemon restart`): the
/// held marker goes (any start lets go of it); from a session where the login keychain is locked (ssh), while a login item
/// is LOADED (this store's, or the menu bar app's), launchd is asked to run it now in the desktop session (`kickstart`), so
/// the daemon can read the login keychain — waited for 15 s, said, and on failure today's start with today's warning.
public enum DaemonStarter {
    public enum How: Equatable, Sendable {
        case spawned(Int32)
        case kickstarted(String)
    }

    /// The loaded login item a locked client can kickstart (its label; nil: none loaded, or a guarded run without seams).
    public static func loadedItem(_ store: DozableStore, launchctl: Launchctl? = Launchctl.forLooking(),
                                  folder: URL? = LaunchAgentsFolder.forLooking()) -> String? {
        guard let launchctl, let folder else { return nil }
        let mine = DaemonLoginItem.label(store)
        if FileManager.default.fileExists(atPath: DaemonLoginItem.plistURL(store, folder: folder).path), launchctl.printJob(label: mine) != nil {
            return mine
        }
        if DaemonLoginItem.appJob(launchctl).loaded { return DaemonLoginItem.appLabel }
        return nil
    }

    /// 795 (D-F8): this store's login item, written (its plist in LaunchAgents — the person's consent) but not loaded, loaded
    /// into the person's desktop login (`bootstrap gui/<uid>`) — so a caller in a background login (ssh) can still start the
    /// daemon there. The item an upgrade rewrote from ssh is one: launchd refuses a bootstrap from there while nobody is at the
    /// desktop, and the file then waited for the next login. Never when the person switched it off (System Settings › Login
    /// Items), never the menu bar app's job (SMAppService owns it). nil: none loaded (no plist, no desktop login, refused).
    public static func bootstrappedItem(_ store: DozableStore, launchctl: Launchctl?, folder: URL?) -> String? {
        guard let launchctl, let folder else { return nil }
        let label = DaemonLoginItem.label(store)
        let plist = DaemonLoginItem.plistURL(store, folder: folder).path
        guard FileManager.default.fileExists(atPath: plist), launchctl.printJob(label: label) == nil,
              launchctl.disabled(label: label) != true, launchctl.bootstrap(plist: plist).ok else { return nil }
        return label
    }

    /// Start a daemon for `store`. With `.kickstarted`, the daemon already answers its socket; with `.spawned`, the caller
    /// waits for it as before.
    public static func start(store: DozableStore, extra: [String] = [],
                             environment env: [String: String] = ProcessInfo.processInfo.environment) throws -> How {
        try start(store: store, locked: HostSessionKind.lockedReason(environment: env), launchctl: Launchctl.forLooking(environment: env),
                  folder: LaunchAgentsFolder.forLooking(environment: env),
                  wait: { HostClient.waitForHost(store: store, seconds: $0) },
                  spawn: { try HostLauncher.spawn(store: store, extra: extra) },
                  say: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
    }

    /// `start`, its seams given (`DaemonStarterTests`): `locked` — why this caller cannot read the login keychain (a
    /// background login: ssh); then a loaded login item (this store's, or the menu bar app's) is kickstarted in the
    /// desktop login, and (795) this store's item, written but not loaded, is loaded there first (`bootstrappedItem`) —
    /// said in one line. Otherwise, or when that start does not answer within 15 s, `spawn` (here, as before, said).
    static func start(store: DozableStore, locked: String?, launchctl: Launchctl?, folder: URL?, wait: (Double) -> Bool,
                      spawn: () throws -> Int32, say: (String) -> Void) throws -> How {
        LoginStart.release(store)
        if let why = locked, let lc = launchctl {
            var label = loadedItem(store, launchctl: lc, folder: folder)
            var loadedNow = false
            if label == nil, let l = bootstrappedItem(store, launchctl: lc, folder: folder) { label = l; loadedNow = true }
            if let label {
                let caller = why == "ssh" ? "this is a background login (ssh)" : "this is not your desktop login (\(why))"
                if lc.kickstart(label: label).ok, wait(15) {
                    say("doz: \(caller): the daemon was started in your desktop login instead (its login item\(loadedNow ? ", loaded there now" : ""))")
                    return .kickstarted(label)
                }
                say("doz: \(caller), and the login item did not start the daemon in your desktop login within 15 s — starting one here")
            }
        }
        return .spawned(try spawn())
    }
}
