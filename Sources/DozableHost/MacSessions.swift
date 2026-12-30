import CryptoKit
import Darwin
import DozableKit
import Foundation

/// What the host opened a session on this Mac with — never an environment VALUE, only the names.
public struct MacSessionRecord: Codable, Equatable, Sendable {
    public var argv: [String]
    public var workdir: String
    public var environmentKeys: [String]?
    public var openedAt: Date
    /// The holder that runs it: its version (this doz's) and its file's sha256.
    public var holderVersion: String?
    public var holderSHA256: String?
    /// The program's pid when it was last seen.
    public var pid: Int?
    /// Its own argv bypasses its permissions (never added by Dozable).
    public var bypassed: Bool?
    /// It runs FENCED, with these grants (nil: unfenced — every record before fenced sessions keeps its mode).
    public var fence: MacFenceRecord?
    /// 685 M1: the conversation its Claude Code holds, as last read from Claude's `sessions/<pid>.json` (a lower-case UUID)
    /// — what a restart resumes when the program no longer runs (`MacPlace.restartArgv`).
    public var claudeSessionID: String?
    /// Every conversation its Claude Code was seen holding, oldest first (at most 64): `/clear` and `/resume` start or
    /// pick another, and the export copies exactly these (`MacTranscriptExport`). nil: none recorded (every record before).
    public var claudeSessionIDs: [String]?
    /// 685 M1: the terminal size it was opened (or last restarted) at.
    public var size: TermSize?
    /// 790a: it is KEPT — the daemon restarts its program when it dies, never when it is quiet (`MacKeep`; nil: not kept).
    public var keep: MacKeep? = nil
    /// 790b: the login its holder was started in — the daemon's audit session id at the open (`LoginGeneration`; a holder
    /// inherits it). nil: not known (a guarded run without its seam; every record before 790b).
    public var loginSession: Int32? = nil
    /// 790c (F6): what else says its permissions are bypassed when its argv does not: `settings` (Claude's own settings)
    /// or `screen` (its footer said "bypass permissions on"). nil: nothing, or its argv says so. Additive.
    public var bypassFrom: String? = nil
    /// 791n: the agent (a lasting identity, `doz agent`) this session is — its chat token is handed over at every (re)open
    /// (`agentMacDelivery`). Additive.
    public var agent: String? = nil
    /// 791n: the environment it was moved with — names and a fingerprint; the values are ONE keychain item of the session
    /// (`CarriedEnvironment`), read back at every reopen, the keeper's included, and deleted when the record is forgotten.
    public var carriedEnvironment: CarriedEnvironmentRef? = nil
    /// 791n: where it came from (`continued`: a conversation a program held, moved in by `doz agent new --from`). Additive.
    public var origin: MacSessionOrigin? = nil
    /// 828: `doz hold` made it (and what decided its command) — the only sessions `doz hold` joins. nil: another command
    /// made it, and every record before. A restart keeps it. Additive.
    public var hold: MacHeld? = nil
    /// 861: the terminal handoff it runs with (who, the names — never a value; the values are its handoff file). A restart
    /// keeps it. Additive.
    public var handoff: MacHandoffRef? = nil
    /// 915: whether the RUNNING program was started (or restarted) with a terminal's handoff applied — set at every open.
    /// `handoff` can outlive it (a restart keeps the record's when its file could not be read back). nil: a record from
    /// before, read as `handoff != nil`. Additive.
    public var handoffApplied: Bool? = nil
    /// 928: the RUNNING program was started with Remote Control asked — its own command, or Dozable's launch setting
    /// (`agent.claude_remote_control`, `agent.agy_remote_control`) — set at every open from the argv LAUNCHED. 790c's
    /// reconnect and the capability row read it. nil: not asked, and every record before. Additive.
    public var remoteControlAtStart: Bool? = nil

    /// 915: `startedWithHandoff` — what the rows say.
    public var startedWithHandoff: Bool { handoffApplied ?? (handoff != nil) }
}

/// 791n: the names of a moved session's carried variables and their values' fingerprint (never a value).
public struct CarriedEnvironmentRef: Codable, Equatable, Sendable {
    public var names: [String]
    public var fingerprint: String
    public init(names: [String], fingerprint: String) { self.names = names; self.fingerprint = fingerprint }
}

/// 791n: a session that continues a conversation another program held.
public struct MacSessionOrigin: Codable, Equatable, Sendable {
    /// `continued`.
    public var kind: String
    public var vendor: String
    public var fromPid: Int?
    public var fromTTY: String?
    public var move: String
    public var by: String
    public var at: Date
    public init(kind: String = "continued", vendor: String, fromPid: Int?, fromTTY: String?, move: String, by: String, at: Date) {
        self.kind = kind; self.vendor = vendor; self.fromPid = fromPid; self.fromTTY = fromTTY; self.move = move; self.by = by; self.at = at
    }
}

extension MacSessionRecord {
    /// The conversation ids with `id` added at the end (once; the oldest dropped past 64). nil `id`: unchanged.
    public static func adding(_ id: String?, to ids: [String]?) -> [String]? {
        guard let id else { return ids }
        var out = (ids ?? []).filter { $0 != id } + [id]
        if out.count > 64 { out.removeFirst(out.count - 64) }
        return out
    }
}

/// `<store>/mac-sessions/sessions.json` (0600 in a 0700 folder) — fields only ever added. It outlives the holders (a
/// restart after a reboot reads it).
public struct MacSessionRecords: Codable, Equatable, Sendable {
    public var version = 1
    public var sessions: [String: MacSessionRecord] = [:]
    public init() {}
    /// The most records kept (the oldest dropped first).
    public static let maximum = 64
}

/// 885: `sessions.json` decoded once per version of the file, for every reader in this process (the daemon's many
/// requests and timers, a read-only CLI). An entry is the file's device, inode, size and mtime (nanoseconds) and what it
/// decoded to; every read `stat`s the path and decodes again when any of them differs — another process's write (an
/// atomic rename: a new inode) is read at once. This process's own writes (`MacSessions.writeRecords`) put what they
/// wrote in, keyed by the written file's own stat, so a writer is never served the version before its write. Thread-safe
/// (a lock); what it hands out is a value.
final class MacSessionRecordsCache: @unchecked Sendable {
    static let shared = MacSessionRecordsCache()

    struct Stamp: Equatable, Sendable {
        var device: Int64, inode: UInt64, size: Int64, mtimeSeconds: Int, mtimeNanoseconds: Int
        init(_ st: stat) {
            device = Int64(st.st_dev); inode = UInt64(st.st_ino); size = Int64(st.st_size)
            mtimeSeconds = st.st_mtimespec.tv_sec; mtimeNanoseconds = st.st_mtimespec.tv_nsec
        }
        static func of(_ path: String) -> Stamp? {
            var st = stat()
            return stat(path, &st) == 0 ? Stamp(st) : nil
        }
    }

    private let lock = NSLock()
    private var entries: [String: (stamp: Stamp, records: MacSessionRecords)] = [:]
    private var decodes = 0
    /// How many times a file was decoded, in all (tests).
    var decodeCount: Int { lock.withLock { decodes } }

    func records(at url: URL) -> MacSessionRecords {
        let path = url.path
        if let now = Stamp.of(path), let hit = lock.withLock({ entries[path] }), hit.stamp == now { return hit.records }
        // Read through ONE descriptor and stamp it from that descriptor, so the entry is exactly what was read.
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { forget(url); return MacSessionRecords() }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, let d = try? h.readToEnd(),
              let r = try? HostWire.decoder.decode(MacSessionRecords.self, from: d) else { forget(url); return MacSessionRecords() }
        put(path, Stamp(st), r)
        return r
    }

    /// This process wrote `data` there; `stamp` is the written file's.
    func wrote(_ data: Data, stamp: Stamp, at url: URL) {
        // What a fresh read would give (dates as the wire keeps them), never the writer's own values.
        guard let r = try? HostWire.decoder.decode(MacSessionRecords.self, from: data) else { forget(url); return }
        put(url.path, stamp, r)
    }

    func forget(_ url: URL) { lock.withLock { _ = entries.removeValue(forKey: url.path) } }

    private func put(_ path: String, _ stamp: Stamp, _ r: MacSessionRecords) {
        lock.withLock {
            decodes += 1
            if entries.count >= 32, entries[path] == nil { entries.removeAll() }   // a test process's many scratch stores
            entries[path] = (stamp, r)
        }
    }
}

/// The sessions held on THIS Mac (`@mac`) — an actor owned by `HostCore`; never a `Managed`, never a `Sandbox`.
///
/// Each session is a `deckhold-mac serve` holder, a process of its own (its parent is launchd once `serve` returns), in
/// the store's socket folder (`MacPlace.socketDirectory`). Holders outlive the host by design: a host that starts
/// ADOPTS what it finds (`adopt`): a live socket is a session, a socket nothing answers is removed, a record with no
/// socket is ended (its `.exit`) or gone (the Mac restarted, or its holder was killed). Looking reads the folder
/// directly — in-process too: it never starts a host.
public actor MacSessions {
    public nonisolated let store: DozableStore
    nonisolated let readOnly: Bool
    /// The socket folder.
    public nonisolated let directory: String
    /// The login shell's PATH, read once (`MacSessionsEnvironment.loginPath`).
    private var loginPath: (path: String, source: String)?
    /// The host's own environment (tests set one).
    nonisolated let hostEnvironment: [String: String]
    /// 749: the sessions `end` was asked to end, and when (`takeRequestedEnd`).
    private var requestedEnds: [String: Date] = [:]
    /// 942: what a restart would start a holder from now (this doz's version, the located holder's sha256) — each live row's
    /// `holder` is judged against it, and `open` records its version. nil: nothing judged, no version recorded.
    nonisolated let holderBuild: (@Sendable () -> MacHolderBuild)?
    /// 942: the doz version a holder's own path names (a Homebrew keg's), by holder pid — read once per holder (words only).
    private var holderPathVersions: [Int: String?] = [:]

    /// `directory`: TESTS only (a short scratch folder) — otherwise the store's own (`MacPlace.socketDirectory`).
    public init(store: DozableStore, readOnly: Bool, environment: [String: String] = ProcessInfo.processInfo.environment,
                directory: String? = nil, holderBuild: (@Sendable () -> MacHolderBuild)? = nil) {
        self.store = store
        self.readOnly = readOnly
        self.hostEnvironment = environment
        self.directory = directory ?? MacPlace.socketDirectory(store: store)
        self.holderBuild = holderBuild
    }

    /// `<store>/mac-sessions`.
    public nonisolated var folder: URL { store.root.appendingPathComponent("mac-sessions") }
    nonisolated var recordsURL: URL { folder.appendingPathComponent("sessions.json") }
    public nonisolated func socket(_ s: String) -> String { MacPlace.socketPath(directory, s) }

    // MARK: records

    /// `sessions.json`, decoded once per version of the file (885: `MacSessionRecordsCache` — it was decoded 3 times per
    /// `.sessions` and 4–5 times per ping).
    public nonisolated func records() -> MacSessionRecords {
        MacSessionRecordsCache.shared.records(at: recordsURL)
    }

    /// `<store>/mac-sessions`, 0700.
    func ensureStoreFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// 883: told after every write of `sessions.json` (an open, an end, a keep, a restart, a forget) — the watch's poke.
    public nonisolated let recordsWritten = ChangeSignal()

    func writeRecords(_ r: MacSessionRecords) {
        guard !readOnly else { return }
        defer { recordsWritten.fire() }
        ensureStoreFolder()
        guard let data = try? HostWire.encoder.encode(r) else { return }
        let url = recordsURL
        do {
            // 885: the cache takes what was written, keyed by the written file's own stat — a reader never sees the
            // version before this one.
            try SavedScreens.writePrivate(data, to: url) { st in MacSessionRecordsCache.shared.wrote(data, stamp: .init(st), at: url) }
        } catch {
            MacSessionRecordsCache.shared.forget(url)
        }
    }

    func record(_ s: String, _ rec: MacSessionRecord?) {
        var r = records()
        r.sessions[s] = rec
        while r.sessions.count > MacSessionRecords.maximum,
              let oldest = r.sessions.min(by: { $0.value.openedAt < $1.value.openedAt })?.key { r.sessions[oldest] = nil }
        writeRecords(r)
    }

    // MARK: looking

    /// What the socket folder holds now (nothing when it is not there, or not ours to read).
    /// `only`: one session's alone (885).
    public func listing(only: String? = nil) async -> DeckholdSocket.Listing {
        guard MacPlace.folderProblem(directory) == nil else { return DeckholdSocket.Listing(sessions: [], stale: []) }
        return await DeckholdSocket.list(directory: directory, only: only)
    }

    /// Every session: live and ended ones from the folder, and the recorded ones whose holder is gone. `only`: that one
    /// session's row alone, or none (885 — the frame's folder asks for its own row every few seconds: one socket dialled,
    /// not every session's).
    /// `detail` false (883, the watch's computation): no live folder and no capabilities — what a watcher is never sent.
    public func rows(only: String? = nil, detail: Bool = true) async -> [SessionRow] {
        let l = await listing(only: only)
        var recs = records().sessions
        if let only { recs = recs.filter { $0.key == only } }
        var out: [SessionRow] = []
        var seen = Set<String>()
        for s in l.sessions {
            seen.insert(s.name)
            // 874: an ended session this store has no record of is not this store's — the folder is named by the
            // store's PATH and lives outside it, so a store deleted and made again there finds the old one's ends.
            if s.isEnded, recs[s.name] == nil { continue }
            var row = SessionRow(s)
            if !s.isEnded { row.status = s.status.map { SessionStatus(session: s.name, $0) } }
            if let rec = recs[s.name] { Self.fill(&row, rec) }
            // 855: a running program's folder now, when it is not the one it started in (read from the process only).
            if detail, !s.isEnded, let pid = s.pid { row.cwd = Self.liveFolder(pid: pid, started: row.folder) }
            out.append(row)
        }
        for (name, rec) in recs where !seen.contains(name) {
            var row = SessionRow(SessionInfo(name: name, command: rec.argv.joined(separator: " ")))
            row.ended = true
            row.gone = true
            Self.fill(&row, rec)
            row.pid = nil
            out.append(row)
        }
        // 942: whether each live session's holder is older than the running doz (one build read for the whole listing).
        if let build = holderBuild?() {
            for i in out.indices where !out[i].ended && out[i].gone != true {
                guard let rec = recs[out[i].name] else { continue }
                out[i].holder = holderRow(rec, build: build, programPid: out[i].pid)
            }
        }
        // 683: what each can do — every session on this Mac, fenced or not, from one source.
        let home = fenceHome()
        for i in out.indices where detail {
            if let rec = recs[out[i].name] {
                out[i].capabilities = MacFence.capabilities(MacCapabilityShape(session: out[i].name, record: rec, home: home))
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    /// 942: a live session's holder judged against `build`; behind with no recorded version, the version its holder's own
    /// path names (a Homebrew keg's), read from the holder process (the program's parent) once per holder.
    func holderRow(_ rec: MacSessionRecord, build: MacHolderBuild, programPid: Int?) -> MacHolderRow? {
        guard var h = MacHolderAge.judge(recordVersion: rec.holderVersion, recordSHA: rec.holderSHA256, build: build) else { return nil }
        if h.behind, h.version == nil, let pid = programPid, let holder = ProcessLook.kinfo(pid).map({ Int($0.kp_eproc.e_ppid) }), holder > 1 {
            if let known = holderPathVersions[holder] { h.version = known } else {
                let v = ProcessLook.executable(holder).flatMap(MacHolderAge.versionFromHolderPath)
                if holderPathVersions.count > 256 { holderPathVersions.removeAll() }
                holderPathVersions[holder] = v
                h.version = v
            }
        }
        return h
    }

    /// 855: the folder process `pid` is in now — `proc_pidinfo(PROC_PIDVNODEPATHINFO)`, which only reads the process's
    /// information (nothing runs, nothing in the folder is opened). nil when it cannot be read.
    public static func processFolder(_ pid: Int) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 0, proc_pidinfo(pid_t(pid), PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.hasPrefix("/") ? path : nil
    }

    /// 855: the live folder of a running session's program when it differs from the folder it `started` in (both resolved,
    /// so `/tmp` and `/private/tmp` are one); nil when it is the same or cannot be read. `reader`: the seam
    /// (`MacSessionsTests`).
    public static func liveFolder(pid: Int, started: String?, reader: (Int) -> String? = processFolder) -> String? {
        guard let now = reader(pid) else { return nil }
        guard let started else { return now }
        func resolved(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        return resolved(now) == resolved(started) ? nil : now
    }

    static func fill(_ row: inout SessionRow, _ rec: MacSessionRecord) {
        row.folder = rec.workdir
        row.argv = rec.argv
        row.openedAt = rec.openedAt
        row.bypassed = rec.bypassed == true ? true : nil
        if !rec.argv.isEmpty { row.command = rec.argv.joined(separator: " ") }
        if let f = rec.fence {
            row.fenced = true
            row.fence = MacFenceRow(f)
        }
        row.keep = rec.keep.map(MacKeepRow.init)
        row.hold = rec.hold
        row.handoff = rec.handoff
        row.startedWithHandoff = rec.startedWithHandoff
        // F3: a running program is never "restarting".
        if !row.ended, row.keep?.state == "restarting" { row.keep?.state = "kept"; row.keep?.nextAt = nil }
        // 790b: consent needed (kept, No fence, bypassing its permissions) and given; the login it runs in.
        // 791m: keeping is consenting — never "needed" now.
    }

    /// Change one session's record (nothing when it has none).
    func updateRecord(_ s: String, _ change: (inout MacSessionRecord) -> Void) {
        var r = records()
        guard var rec = r.sessions[s] else { return }
        change(&rec)
        r.sessions[s] = rec
        writeRecords(r)
    }

    /// Whether session `s`'s holder answers now.
    public func isRunning(_ s: String) async -> Bool {
        if case .info = await DeckholdSocket.query(path: socket(s)) { return true }
        return false
    }

    // MARK: the fence

    /// The places a fenced session's rules are made of, resolved. The home is the person's (`TestSafety.realHome`);
    /// TEST SEAM (guarded runs only): `DOZ_TEST_FENCE_HOME`, a scratch home — and a guarded run without it is refused,
    /// so a test never makes a session folder in the real home.
    /// The fence's home alone (resolved; nil in a guarded run without its seam) — for what a listing says. Makes nothing.
    public nonisolated func fenceHome() -> String? { Self.fenceHome(hostEnvironment) }

    /// The same, for a process that is not the host (the CLI's `--dry-run`, the dashboard's wizard): the session it WOULD
    /// open names the home a live one would — never `$HOME`/`NSHomeDirectory()`, which a caller may have pointed
    /// elsewhere, so `DisplayPath` shows it with `~` as it does a live session's.
    public static func fenceHome(_ env: [String: String]) -> String? {
        if TestSafety.guarded(env) {
            return env["DOZ_TEST_FENCE_HOME"].flatMap { $0.hasPrefix("/") ? MacFencePaths.resolve($0) : nil }
        }
        return MacFencePaths.resolve(TestSafety.realHome.path)
    }

    /// The home a planned session's agent folder is named under: `fenceHome`, else (a guarded run without the seam) the
    /// real home's spelling — for words only, never a path anything opens.
    public static func plannedHome(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        fenceHome(env) ?? TestSafety.realHome.path
    }

    public nonisolated func fencePlaces() throws -> MacFencePlaces {
        let env = hostEnvironment
        var home = TestSafety.realHome.path
        if TestSafety.guarded(env) {
            guard let h = env["DOZ_TEST_FENCE_HOME"], h.hasPrefix("/") else {
                throw HostError(.unavailable, "a test opening a fenced session must give it a scratch home (DOZ_TEST_FENCE_HOME)")
            }
            home = h
        }
        guard let rh = MacFencePaths.resolve(home) else { throw HostError(.failed, "the home \(home) is not there") }
        let storeRoot = MacFencePaths.resolve(store.root.path) ?? store.root.standardizedFileURL.path
        // 874: working out the places makes nothing — the folder is made where a session or a fence is (`open`,
        // `prepareFence`); a test that only asks left an empty folder per scratch store. Not there yet: its parent resolved.
        let sockets = MacFencePaths.resolve(directory)
            ?? ((MacFencePaths.resolve((directory as NSString).deletingLastPathComponent) ?? (directory as NSString).deletingLastPathComponent)
                + "/" + (directory as NSString).lastPathComponent)
        var temp = MacFencePaths.resolve(MacPlace.userTempDirectory()) ?? MacPlace.userTempDirectory()
        if !temp.hasSuffix("/") { temp += "/" }
        let xdg = env["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? (home + "/.config")
        let xdgReal = MacFencePaths.resolve(xdg) ?? xdg
        return MacFencePlaces(home: rh, store: storeRoot, socketDirectory: sockets, userTemp: temp, dozConfig: xdgReal + "/doz")
    }

    /// The person's git keys, read again only when their global config or ignore file changed (or after a minute) — a git
    /// run is most of a fenced start's cost.
    private var personGitCache: (key: String, at: Date, value: MacFenceSessionFolder.PersonGit)?
    func personGit(home: String) -> MacFenceSessionFolder.PersonGit {
        func stamp(_ p: String) -> String {
            var st = stat()
            return stat(p, &st) == 0 ? "\(st.st_ino):\(st.st_size):\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)" : "-"
        }
        let key = [home, stamp(home + "/.gitconfig"), stamp(home + "/.config/git/config"), stamp(home + "/.config/git/ignore")].joined(separator: "|")
        if let c = personGitCache, c.key == key, Date().timeIntervalSince(c.at) < 60 { return c.value }
        let v = MacFenceSessionFolder.personGit(home: home)
        personGitCache = (key, Date(), v)
        return v
    }

    /// `<store>/mac-sessions/fence/<session>` (0700): the session's profile, its git baseline and git's private copies —
    /// in the store, which no fence can read.
    public nonisolated func fenceState(_ s: String) -> String {
        (MacFencePaths.resolve(folder.path) ?? folder.path) + "/fence/" + s
    }

    /// `<store>/mac-sessions/quarantine/<session>`: what the git guard took out.
    public nonisolated func quarantine(_ s: String) -> String {
        (MacFencePaths.resolve(folder.path) ?? folder.path) + "/quarantine/" + s
    }

    /// Build a fenced session's fence and re-seed its folder (`previous`: its record at its last open, for the grants).
    /// 683: `argv` (its program decides its agent: `AgentRecipes.macAgent`), the bridges, the Claude login's placeholders
    /// (variable → placeholder) and the account behind them.
    public func prepareFence(session: String, workdir: String, request: MacFenceRequest, fenceRead: [String],
                             previous: MacFenceRecord?, trust: Bool = true, argv: [String]? = nil, bridges: MacFenceBridges = MacFenceBridges(),
                             placeholders: [String: String] = [:], account: String? = nil, acceptBypass: Bool = false,
                             settings: DozableSettings = .load()) throws -> (fence: MacFence, seeded: MacFenceSessionFolder.Seeded, notes: [String]) {
        guard !readOnly else { throw HostError(.unavailable, "opening a session on this Mac needs the daemon") }
        let places = try fencePlaces()
        if loginPath == nil { loginPath = MacSessionsEnvironment.loginPath(host: hostEnvironment) }
        let person = personGit(home: places.home)
        ensureStoreFolder()
        try MacPlace.ensureFolder(directory)     // 874: its doors live there (fencePlaces no longer makes it)
        try MacFenceHostFS.ensureDirectory(fenceState(session))
        var fence = try MacFence.make(session: session, workdir: workdir, request: request, places: places, path: loginPath!.path,
                                      fenceRead: fenceRead, hooksPathGlobal: person.hooksPath, scratch: fenceState(session))
        fence.trust = trust
        fence.bridges = bridges
        fence.placeholders = placeholders
        fence.account = account
        // 683 M4: doz itself for `doz fence-connect`; the host's doors in the socket folder (each within a socket's budget).
        // 798 (D-F15): its STABLE path (a Homebrew keg's through the formula's opt link), which an upgrade keeps.
        fence.dozExecutable = MacFencePaths.resolve(HostLauncher.executablePath).map(StableExecutable.stable)
        // dozchat, the chat-room member: always, when this build carries it (no setting).
        fence.dozchatExecutable = MacDozchat.forFence()
        // The chat skills' files, read by path from START.
        fence.chatSkillFiles = AgentSkillFiles.forFence()
        // 798: and what those stable paths resolve to, in any version of this formula's keg.
        let installed = MacFence.installedReads([fence.dozExecutable, fence.dozchatExecutable].compactMap { $0 } + fence.chatSkillFiles)
        fence.installedReadFiles = installed.files
        fence.installedReadPatterns = installed.patterns
        if fence.sshAgent { fence.agentSocket = try Self.door(places.socketDirectory, session, "agent") }
        if fence.github != nil {
            fence.ghSocket = try Self.door(places.socketDirectory, session, "gh")
        }
        // The agent's config folder (decided before the folder is seeded: `shared` widens the grants).
        if let a = try MacAgentConfig.plan(argv: argv ?? [], workdir: fence.workdir, sessionFolder: fence.sessionFolder, home: places.home,
                                           mode: request.agentConfig, history: request.history, settings: settings) {
            if !a.isPrivate {
                if let k = MacFencePaths.lstatKind(a.personHome), k != S_IFDIR {
                    throw HostError(.invalid, "--agent-config shared: \(DisplayPath.tilde(a.personHome)) is a link or not a folder — refused (private works)")
                }
                if let p = MacFencePaths.pathProblem(a.personHome) { throw HostError(.invalid, "--agent-config shared: \(p)") }
            }
            fence.agent = a
        } else if request.agentConfig != nil || request.history != nil {
            throw HostError(.invalid, "--agent-config and --history are for an agent that declares its settings folder (Claude Code: doz run @mac --fenced -- claude)")
        }
        var seeded = try MacFenceSessionFolder.prepare(fence, previous: previous?.grants, person: person)
        // 928: a fenced agy's own home, re-seeded from the person's agy folder (read only) at every open.
        if MacAgyHome.applies(argv: argv ?? []) {
            let h = MacAgyHome.home(sessionFolder: fence.sessionFolder)
            seeded.notes += try MacAgyHome.prepare(home: h, personHome: places.home, keychain: fence.keychain)
            fence.agyHome = h
        }
        if let a = fence.agent {
            fence.agent = try MacAgentConfig.prepare(a, fence: fence, placeholderTail: placeholders["ANTHROPIC_API_KEY"].map { String($0.suffix(20)) },
                                                     memory: SpaceMemory.seedFolder(store: places.store, session: session),
                                                     acceptBypass: acceptBypass)
        }
        return (fence, seeded, fence.homeReads.notes + seeded.notes + (fence.agent?.notes ?? []))
    }

    /// 683 M4: the path of one of a fenced session's doors in the socket folder (`NAME.agent`, `NAME.gh`) — refused when it
    /// would not fit a unix socket's address.
    static func door(_ dir: String, _ s: String, _ kind: String) throws -> String {
        let p = dir + "/" + s + "." + kind
        guard p.utf8.count < MacPlace.socketPathLimit else {
            throw HostError(.invalid, "the socket path for \(s)'s \(kind == "agent" ? "SSH agent" : "GitHub") would be \(p.utf8.count) bytes (at most \(MacPlace.socketPathLimit - 1)) — a shorter session name")
        }
        return p
    }

    /// QUERY of one session.
    public func state(_ s: String) async -> DeckholdSocket.Answer {
        guard MacPlace.folderProblem(directory) == nil else { return .noSession }
        return await DeckholdSocket.query(path: socket(s))
    }

    /// The live session's screen (nil: not running).
    public func liveScreen(_ s: String) async -> LiveScreen? {
        guard MacPlace.folderProblem(directory) == nil else { return nil }
        return await DeckholdSocket.liveScreen(path: socket(s))
    }

    // MARK: adoption

    /// At host start (and when asked): live sockets are this host's sessions; a socket nothing answers is removed (only a
    /// socket this user owns, in our own folder); a record's pid follows what the holder says. Returns the live names.
    @discardableResult
    public func adopt() async -> [String] {
        guard !readOnly, MacPlace.folderProblem(directory) == nil else { return [] }
        let l = await DeckholdSocket.list(directory: directory)
        for s in l.stale {
            let p = socket(s)
            if MacPlace.isOwnSocket(p), case .stale = await DeckholdSocket.query(path: p, timeout: .milliseconds(500)) { unlink(p) }
        }
        var r = records()
        // 874: an ended session with no record here is another store's that had this path (`rows` hides it): its
        // holder's files go — only regular files of ours in our own folder.
        for s in l.sessions where s.isEnded && r.sessions[s.name] == nil {
            let sock = socket(s.name)
            for p in [DeckholdSocket.exitFile(forSocket: sock), DeckholdSocket.finalFile(forSocket: sock),
                      DeckholdSocket.finalVTFile(forSocket: sock), directory + "/" + s.name + ".log"] {
                var st = stat()
                if lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() { unlink(p) }
            }
        }
        var changed = false
        for s in l.sessions where !s.isEnded {
            if let pid = s.pid, r.sessions[s.name] != nil, r.sessions[s.name]?.pid != pid { r.sessions[s.name]?.pid = pid; changed = true }
        }
        if changed { writeRecords(r) }
        return l.sessions.filter { !$0.isEnded }.map(\.name)
    }

    // MARK: opening

    /// 790a: what an open does with the record's `keep`: a restart preserves it; a new open (`doz run`) sets what it asked.
    public enum KeepOnOpen: Sendable {
        case preserve
        case set(MacKeep?)
    }

    /// 861: what a record's handoff is after an open: a restart KEEPS the session's (its file applied again, or the one a
    /// terminal gave it — `set`); any other open has exactly its own (nil: none — and the session's file goes).
    public enum HandoffOnOpen: Sendable, Equatable {
        case preserve
        case set(MacHandoffRef?)
    }

    public struct Opened: Sendable {
        public var session: String
        public var created: Bool
        public var bypassed: Bool
        public var pid: Int?
        public var pathSource: String?
    }

    /// Start session `session` (default: the program's name) running `argv` (default: the login shell) in `workdir`
    /// (default: home), with the clean environment plus `extra` — `deckhold-mac serve`, by posix_spawn, never a shell.
    /// A fenced session's proxy as `open` hands it on: the socket the holder will hold (its descriptor here), the
    /// password (to the program's environment only), its SHA-256 and the policy (to the record), whether its CA copies are
    /// in the session's `etc/`.
    public struct FenceProxyOpen: Sendable {
        public var fd: Int32
        public var password: String
        public var secretSHA256: String
        public var policy: NetworkPolicy
        public var ca: Bool
    }

    public func open(session: String?, argv given: [String]?, workdir: String?, extra: [String: String]?,
                     size: TermSize, holder: URL, recordedArgv: [String]? = nil,
                     fence: MacFence? = nil, gitBaseline: MacFenceGitBaseline? = nil, proxy: FenceProxyOpen? = nil,
                     claudeSessionID: String? = nil, keep: KeepOnOpen = .preserve, carried: [String: String]? = nil,
                     handoff: TerminalHandoff? = nil, handoffInjected: Bool = false,
                     handoffRecord: HandoffOnOpen = .set(nil)) async throws -> Opened {
        guard !readOnly else { throw HostError(.unavailable, "opening a session on this Mac needs the daemon") }
        let home = hostEnvironment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
        let argv = given.flatMap { $0.isEmpty ? nil : $0 }
            ?? [hostEnvironment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh", "-l"]
        let name = try session ?? Self.defaultName(argv)
        try MacPlace.validateSessionName(name)
        try MacPlace.checkPathBudget(directory, name)
        let dir = workdir ?? home
        var isDir: ObjCBool = false
        guard dir.hasPrefix("/"), FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            throw HostError(.invalid, "--folder \(dir): not a folder on this Mac (an absolute path to an existing folder)")
        }
        try MacPlace.ensureFolder(directory)
        // A session of that name runs already: it is not opened twice.
        if case .info(let line) = await DeckholdSocket.query(path: socket(name)) {
            let info = SessionInfo.parseList(line).first
            return Opened(session: name, created: false, bypassed: records().sessions[name]?.bypassed == true, pid: info?.pid)
        }
        if loginPath == nil { loginPath = MacSessionsEnvironment.loginPath(host: hostEnvironment) }
        var env = try MacSessionsEnvironment.build(host: hostEnvironment, path: loginPath!.path, extra: extra ?? [:], carried: carried ?? [:],
                                                   program: VendorAgents.adapter(argv: argv)?.environment ?? [:],
                                                   // 861: never inside a fence (the caller passes none for a fenced one).
                                                   handoff: fence == nil ? handoff?.environment(file: TerminalHandoffFile.path(folder, session: name),
                                                                                                injected: handoffInjected) ?? [:] : [:])
        if fence == nil, let h = handoff { env["PATH"] = h.prependPath(env["PATH"] ?? "") }
        guard Self.findProgram(argv[0], path: env["PATH"] ?? "") != nil else {
            throw HostError(.notFound, "no program \(argv[0]) on this Mac's PATH (\(DisplayPath.tilde(env["PATH"] ?? "")))")
        }
        ensureStoreFolder()
        var prefix: [String] = []
        var fenceRecord: MacFenceRecord?
        if let f = fence {
            // The fence: its profile in the store (no fence can read it), its environment over the allowlist, and
            // sandbox-exec between the holder (unfenced: its socket is in the closed socket folder) and the program.
            env["HOME"] = f.places.home
            MacFenceEnvironment.add(&env, fence: f, proxyPassword: proxy?.password, ca: proxy?.ca ?? false)
            // 794: a fenced Claude Code's own background traffic (reports, flags, plugin fetches) is switched off at its
            // source, unless it asks for Remote Control (`AgentHousekeeping`).
            env = AgentHousekeeping.quiet(env, argv: argv)
            let profile = MacFenceProfile.render(f)
            let state = fenceState(name)
            try MacFenceHostFS.ensureDirectory(state)
            try MacFenceHostFS.writeAtomically(Data(profile.utf8), dir: state, name: "profile.sb", mode: 0o600)
            fenceRecord = f.record(profileSHA256: MacFence.sha256(profile), gitBaseline: gitBaseline?.digests)
            fenceRecord?.proxySecretSHA256 = proxy?.secretSHA256
            fenceRecord?.policy = proxy?.policy
            // The holder puts its pty's path in place of @DOZ_PTY@ — only in sandbox-exec's own arguments.
            prefix = ["/usr/bin/sandbox-exec", "-f", state + "/profile.sb", "-D", "TTY=@DOZ_PTY@", "--"]
        }
        env["DECKHOLD_DIR"] = directory
        let log = folder.appendingPathComponent("\(name).log").path
        let cols = size.cols > 0 ? size.cols : 80, rows = size.rows > 0 ? size.rows : 24
        // A fenced session's proxy socket: the holder's fd 3 for its whole life (never the program's).
        let hold = fence != nil ? proxy?.fd : nil
        // 685 M1: `--final` — the holder keeps the program's last screen (`NAME.final`, `.final.vt`) when it exits.
        let args = [holder.path, "serve", "--final"] + (hold != nil ? ["--hold-fd", "3"] : []) + ["-s", name, "-x", String(cols), "-y", String(rows), "--"] + prefix + argv
        let code = try await Self.spawnAndWait(args, environment: env, workdir: fence?.workdir ?? dir, log: log, holdFD: hold)
        guard code == 0 else {
            let tail = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").suffix(3).joined(separator: " | ")
            throw HostError(.failed, "the holder for \(name) did not start (exit \(code))" + (tail.isEmpty ? "" : ": \(tail)"))
        }
        var pid: Int?
        if case .info(let line) = await DeckholdSocket.query(path: socket(name)) { pid = SessionInfo.parseList(line).first?.pid }
        let bypassed = MacPlace.bypassesPermissions(argv)
        // 791n: a restart keeps what a moved session is (its agent, its carried variables' names, where it came from).
        let previous = recordedArgv != nil ? records().sessions[name] : nil
        // A restart records the argv it was OPENED with (what it appended to resume is not kept) — and keeps the
        // conversation id it learned (the program it resumed holds the same one until it says otherwise).
        record(name, MacSessionRecord(argv: recordedArgv ?? argv, workdir: fence?.workdir ?? dir, environmentKeys: (extra ?? [:]).keys.sorted().nilIfEmpty,
                                      openedAt: Date(), holderVersion: holderBuild?().version, holderSHA256: Self.sha256(holder), pid: pid,
                                      bypassed: bypassed ? true : nil, fence: fenceRecord, claudeSessionID: claudeSessionID,
                                      // A restart keeps every conversation the session held before; a new one starts its own list.
                                      claudeSessionIDs: MacSessionRecord.adding(claudeSessionID, to: recordedArgv != nil ? records().sessions[name]?.claudeSessionIDs : nil),
                                      size: TermSize(cols: cols, rows: rows),
                                      // 790a: a restart keeps its kept state (the keeper's, a person's); a new open has what it asked.
                                      keep: { if case .set(let k) = keep { return k }; return records().sessions[name]?.keep }(),
                                      // 790b: the login it runs in (its holder's, inherited from this daemon).
                                      loginSession: LoginGeneration.asid(environment: hostEnvironment),
                                      agent: previous?.agent, carriedEnvironment: previous?.carriedEnvironment, origin: previous?.origin,
                                      hold: previous?.hold, handoff: Self.handoffRecord(handoffRecord, fenced: fence != nil, previous: previous?.handoff),
                                      // 915: what THIS program started with — a fenced one never takes a handoff.
                                      handoffApplied: fence == nil && handoff != nil,
                                      // 928: what THIS program started with (the record keeps the person's argv).
                                      remoteControlAtStart: AgentHousekeeping.asksRemoteControl(argv) || AntigravityAgent.turnsOnRemoteControl(argv) ? true : nil))
        // 861: a session with no handoff has no handoff file (one left from an earlier open of the name is never applied).
        if records().sessions[name]?.handoff == nil { TerminalHandoffFile.remove(sessionsFolder: folder, session: name) }
        return Opened(session: name, created: true, bypassed: bypassed, pid: pid, pathSource: loginPath?.source)
    }

    /// 861: the record's handoff after an open (`HandoffOnOpen`); a fenced session never has one.
    static func handoffRecord(_ h: HandoffOnOpen, fenced: Bool, previous: MacHandoffRef?) -> MacHandoffRef? {
        guard !fenced else { return nil }
        switch h {
        case .preserve: return previous
        case .set(let r): return r
        }
    }

    /// Whether `program` is on the PATH a session on this Mac gets (the login shell's, read once; the seam in a test).
    public func programOnPath(_ program: String) -> Bool {
        if loginPath == nil { loginPath = MacSessionsEnvironment.loginPath(host: hostEnvironment) }
        return Self.findProgram(program, path: loginPath?.path ?? "") != nil
    }

    /// The session's name: as given, else the program's (checked).
    public nonisolated func sessionName(_ session: String?, argv given: [String]?) throws -> String {
        let argv = given.flatMap { $0.isEmpty ? nil : $0 }
            ?? [hostEnvironment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh", "-l"]
        let name = try session ?? Self.defaultName(argv)
        try MacPlace.validateSessionName(name)
        return name
    }

    /// The session's default name: the program's own, made a name.
    static func defaultName(_ argv: [String]) throws -> String {
        // 713: the program's own name, also after a leading `env NAME=VALUE …`.
        let base = ((MacPlace.program(argv) ?? argv[0]) as NSString).lastPathComponent
        let cleaned = String(base.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) })
            .drop { $0 == "." || $0 == "-" }
        guard !cleaned.isEmpty, cleaned.count <= MacPlace.maximumSessionName else {
            throw HostError(.invalid, "name the session (--session NAME) — \(base) does not make one")
        }
        return String(cleaned)
    }

    /// Where `program` is found: a path as given (executable), else the first PATH folder that has it.
    static func findProgram(_ program: String, path: String) -> String? {
        if program.contains("/") { return access(program, X_OK) == 0 ? program : nil }
        for d in path.split(separator: ":") {
            let p = "\(d)/\(program)"
            var st = stat()
            if stat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(p, X_OK) == 0 { return p }
        }
        return nil
    }

    public static func sha256(_ url: URL) -> String? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// posix_spawn `args` in a session of its own (SETSID), every other descriptor closed, stdin /dev/null, stdout +
    /// stderr appended to `log`, in `workdir`, with exactly `environment`; wait for it (`serve` returns once its socket
    /// listens). Off the actor.
    static func spawnAndWait(_ args: [String], environment: [String: String], workdir: String, log: String, holdFD: Int32? = nil) async throws -> Int32 {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
            Thread.detachNewThread {
                var attr: posix_spawnattr_t?
                posix_spawnattr_init(&attr)
                defer { posix_spawnattr_destroy(&attr) }
                posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
                var def = sigset_t()
                sigfillset(&def)
                posix_spawnattr_setsigdefault(&attr, &def)
                var none = sigset_t()
                sigemptyset(&none)
                posix_spawnattr_setsigmask(&attr, &none)
                // 788: the holder (and the agent under it) runs a person's work — builds, tests, a browser. Ask for a
                // normal QoS rather than inheriting the daemon's: a launchd-started daemon ran at utility (pri 20), so
                // every held session ran mostly on the efficiency cores. A utility clamp on the daemon itself still
                // wins over this; the daemon's launchd items run as Interactive for that (DaemonLoginItem).
                posix_spawnattr_set_qos_class_np(&attr, QOS_CLASS_USER_INITIATED)
                var fa: posix_spawn_file_actions_t?
                posix_spawn_file_actions_init(&fa)
                defer { posix_spawn_file_actions_destroy(&fa) }
                posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
                posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0o600)
                posix_spawn_file_actions_adddup2(&fa, 1, 2)
                if let h = holdFD {
                    // dup2 onto 3 clears close-on-exec; a descriptor that IS 3 is inherited explicitly.
                    if h == 3 { posix_spawn_file_actions_addinherit_np(&fa, 3) } else { posix_spawn_file_actions_adddup2(&fa, h, 3) }
                }
                posix_spawn_file_actions_addchdir_np(&fa, workdir)
                let cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
                let cenv: [UnsafeMutablePointer<CChar>?] = environment.keys.sorted().map { strdup("\($0)=\(environment[$0]!)") } + [nil]
                defer { for p in cargs { free(p) }; for p in cenv { free(p) } }
                var pid: pid_t = 0
                let rc = cargs.withUnsafeBufferPointer { a in
                    cenv.withUnsafeBufferPointer { e in
                        posix_spawn(&pid, args[0], &fa, &attr, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!))
                    }
                }
                guard rc == 0 else {
                    c.resume(throwing: HostError(.failed, "could not start \(args[0]): \(String(cString: strerror(rc)))"))
                    return
                }
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                let exited = (status & 0x7F) == 0
                c.resume(returning: exited ? (status >> 8) & 0xFF : 128 + (status & 0x7F))
            }
        }
    }

    // MARK: ending

    /// End session `s`'s program the way a terminal hangup does, then harder — HUP, TERM, KILL to its process group (the
    /// pid its own holder says; the program leads its own group under the holder's pty). `Sandbox.SessionEnd`'s words.
    public func end(_ s: String, hupSeconds: Double = 3, termSeconds: Double = 3, killSeconds: Double = 3) async throws -> Sandbox.SessionEnd {
        guard !readOnly else { throw HostError(.unavailable, "ending a session needs the daemon") }
        guard case .info(let line) = await state(s), let pid = SessionInfo.parseList(line).first?.pid, pid > 1, pid != Int(getpid()) else {
            return .notRunning
        }
        let target = pid_t(pid)
        // 749: an end someone asked for — its program's exit is never a crash (`takeRequestedEnd`).
        requestedEnds[s] = Date()
        for (sig, how, wait) in [(SIGHUP, Sandbox.SessionEnd.hangup, hupSeconds), (SIGTERM, .terminate, termSeconds), (SIGKILL, .kill, killSeconds)] {
            // Only the group the holder named — and only while it is still that group.
            if getpgid(target) == target { killpg(target, sig) } else { kill(target, sig) }
            let deadline = Date().addingTimeInterval(wait)
            while Date() < deadline {
                if case .info = await DeckholdSocket.query(path: socket(s), timeout: .milliseconds(500)) {
                    try? await Task.sleep(for: .milliseconds(100))
                    continue
                }
                return how
            }
        }
        return .stuck
    }

    /// 749: whether session `s`'s program was ended by `end` in the last minute — taken (asked once per end). A program that
    /// exits non-zero with no end asked is a workspace agent's crash (`HostCore.macProgramEnded`).
    public func takeRequestedEnd(_ s: String, now: Date = Date()) -> Bool {
        guard let at = requestedEnds.removeValue(forKey: s) else { return false }
        return now.timeIntervalSince(at) < 60
    }

    /// Forget a session that does not run (its record, its `.exit`, its log, its saved screen).
    public func forget(_ s: String) {
        guard !readOnly else { return }
        // A fenced one: its own folder (by the host's file rules — the program could write there) and its state.
        if let f = records().sessions[s]?.fence {
            try? MacFenceHostFS.remove(f.sessionFolder)
            if let places = try? fencePlaces() { try? MacFenceHostFS.remove(MacFence.runtimeFolder(userTemp: places.userTemp, sessionFolder: f.sessionFolder)) }
            try? MacFenceHostFS.remove(fenceState(s))
        }
        record(s, nil)
        TerminalHandoffFile.remove(sessionsFolder: folder, session: s)     // 861
        unlink(DeckholdSocket.exitFile(forSocket: socket(s)))
        unlink(DeckholdSocket.finalFile(forSocket: socket(s)))
        unlink(DeckholdSocket.finalVTFile(forSocket: socket(s)))
        unlink(folder.appendingPathComponent("\(s).log").path)
        removeSavedScreen(s)
    }

    // MARK: saved screens

    /// `<store>/mac-sessions/screens` (0700): the sessions' saved screens — what `screen` shows when a holder is gone.
    public nonisolated var screens: URL { folder.appendingPathComponent("screens") }

    public nonisolated func savedScreen(_ s: String) -> SavedScreen? { SavedScreens.read(directory: screens, session: s) }

    /// The reason a saved screen of an ENDED program carries (685 M1): its holder's last screen, kept.
    public static let exitScreenReason = "exit"

    /// 685 M1: the last screen session `s`'s holder left when its program exited (`NAME.final`, `NAME.final.vt` in the
    /// socket folder — a holder started with `--final`). Read only — nothing is written. nil: none (still running, an
    /// older holder, or already kept as its saved screen).
    public nonisolated func finalScreen(_ s: String) -> SavedScreen? {
        guard MacPlace.folderProblem(directory) == nil else { return nil }
        func read(_ p: String, _ maximum: Int) -> (Data, Date)? {
            var st = stat()
            guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_size <= off_t(maximum),
                  let d = FileManager.default.contents(atPath: p) else { return nil }
            return (d, Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
        }
        let sock = socket(s)
        guard let (dump, at) = read(DeckholdSocket.finalFile(forSocket: sock), 1 << 20) else { return nil }
        let vt = read(DeckholdSocket.finalVTFile(forSocket: sock), 4 * SavedScreens.maximumVTBytes)?.0 ?? Data()
        let d = SavedScreens.parseDump(String(decoding: dump, as: UTF8.self))
        let (capped, truncated) = SavedScreens.cappedVT(vt)
        let info = SavedScreenInfo(session: s, savedAt: at, reason: Self.exitScreenReason, cols: d.cols, rows: d.rows, screen: d.screen,
                                   command: records().sessions[s]?.argv.joined(separator: " ") ?? "", vtBytes: capped.count, truncated: truncated)
        return SavedScreen(info: info, vt: capped, text: d.text)
    }

    /// An ended session's last screen: its holder's `.final` while it is there, else the one kept from it (reason
    /// `exit`) — never an older screen saved while it ran (that would show a run that is over as its end).
    public nonisolated func endedScreen(_ s: String) -> SavedScreen? {
        if let f = finalScreen(s) { return f }
        if let saved = savedScreen(s), saved.info.reason == Self.exitScreenReason { return saved }
        return nil
    }

    /// The holder's `.final` becomes the session's saved screen (reason `exit`, replacing any older one) and is removed.
    /// Returns it (nil: there was none).
    @discardableResult
    public func keepFinalScreen(_ s: String) -> SavedScreen? {
        guard !readOnly, let f = finalScreen(s) else { return nil }
        ensureStoreFolder()
        guard (try? SavedScreens.write(directory: screens, info: f.info, vt: f.vt, text: f.text)) != nil else { return f }
        unlink(DeckholdSocket.finalFile(forSocket: socket(s)))
        unlink(DeckholdSocket.finalVTFile(forSocket: socket(s)))
        return f
    }

    /// Remove session `s`'s saved screen (a restart that came up: the screen of the run before is not its screen).
    public func removeSavedScreen(_ s: String) {
        guard !readOnly else { return }
        let keep = Set(SavedScreens.list(directory: screens).map(\.session)).subtracting([s])
        SavedScreens.remove(directory: screens, keeping: keep)
    }

    /// Save each live session's screen (with `changedOnly`, only those that wrote since their last one) — a momentary
    /// attach (HELLO 0×0, DUMP) that disturbs nothing. A session that ended keeps its LAST screen (685 M1: its holder's
    /// `.final`, kept as reason `exit`); an older screen of it is removed; a gone one keeps its last.
    @discardableResult
    public func captureScreens(changedOnly: Bool, reason: String) async -> ScreenCaptureReport {
        var report = ScreenCaptureReport()
        guard !readOnly, MacPlace.folderProblem(directory) == nil else { return report }
        let t0 = ContinuousClock.now
        let l = await DeckholdSocket.list(directory: directory)
        report.listed = l.sessions
        let ended = Set(l.sessions.filter(\.isEnded).map(\.name))
        for s in ended { keepFinalScreen(s) }
        let saved = Dictionary(SavedScreens.list(directory: screens).map { ($0.session, $0) }, uniquingKeysWith: { a, _ in a })
        let endedStale = ended.filter { saved[$0]?.reason != Self.exitScreenReason }
        report.removed = SavedScreens.remove(directory: screens, keeping: Set(saved.keys).subtracting(endedStale))
        ensureStoreFolder()
        for s in l.sessions.filter({ !$0.isEnded }).prefix(SavedScreens.maximumSessions) {
            if changedOnly, let i = saved[s.name], i.bytesOut == s.bytesOut { report.unchanged.append(s.name); continue }
            guard let shot = await DeckholdSocket.capture(path: socket(s.name), grid: s.grid,
                                                          timeout: .seconds(SavedScreens.perSessionTimeoutSeconds)) else {
                report.failed.append(s.name)
                continue
            }
            let d = SavedScreens.parseDump(shot.dump)
            let info = SavedScreenInfo(session: s.name, savedAt: Date(), reason: reason, cols: d.cols ?? s.size?.cols, rows: d.rows ?? s.size?.rows,
                                       screen: d.screen ?? s.screen, command: s.command, pid: s.pid, bytesOut: s.bytesOut)
            do {
                try SavedScreens.write(directory: screens, info: info, vt: shot.snapshot, text: d.text, grid: shot.grid)
                report.captured.append(s.name)
            } catch { report.failed.append(s.name) }
        }
        let d = ContinuousClock.now - t0
        report.milliseconds = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        return report
    }

    // MARK: connections

    public nonisolated func attach(_ s: String, size: TermSize) -> SessionConnection { DeckholdSocket.attach(path: socket(s), size: size) }
    public nonisolated func watchStatus(_ s: String) -> SessionConnection { DeckholdSocket.watchStatus(path: socket(s)) }
}

extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}
