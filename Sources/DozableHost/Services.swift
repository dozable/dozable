import Darwin
import DozableKit
import Foundation

// 791e: services — a program on this Mac that the DAEMON holds for a workspace or for the Mac: started from a folder of its
// owner, Fenced by default, kept running (`restart: always`, the kept agents' backoff and cap), its health probed, its port
// recorded and refused when taken, an optional mapping on Dozable's tailnet node. docs/engineering/services.md.
//
// A service is a session on this Mac like any other (`svc-<name>`: a `deckhold-mac` holder, which outlives the daemon — a
// replacement, an upgrade, the 790b hand-over — and outlives whoever asked for it), plus its record here:
//
//     <store>/services/services.json      0600 in a 0700 folder; fields only ever added (`ServiceFile`)
//
// What is never stored, logged or answered: a secret's VALUE. A service's secret is a file — `--secret-file PATH` (the
// program reads it itself; only its fence is opened to it) or `--env-file VAR=PATH` (Dozable reads it at each start and
// hands the value to the program's environment; the session record keeps the variable's NAME only). A program already
// supervised elsewhere (its own launchd job) is recorded as `managed elsewhere`: shown, never started, stopped or replaced.

/// One service's record.
public struct ServiceRecord: Codable, Equatable, Sendable {
    public var name: String
    /// `mac` (this Mac's own) or a workspace's name.
    public var owner: String
    /// What runs, as argv (no shell; a space file's command string is `/bin/sh -c COMMAND`). Empty: managed elsewhere.
    public var command: [String]
    /// The folder it runs from (absolute; a folder of its owner).
    public var folder: String
    public var port: Int?
    /// `http:/PATH`, `tcp`, or `command:CMD` (nil: the process alone — a portless service's health).
    public var health: String?
    /// The HTTPS port on Dozable's tailnet node that maps to it (`tailscale serve --https=N`); nil: none.
    public var tailnet: Int?
    /// `fenced` (the default) or `unfenced` (named, and confirmed when it was added).
    public var isolation: String
    /// Files its fence may read (the program reads them; Dozable never does): a token file, for one.
    public var secretFiles: [String]?
    /// Environment variables read from files at each start (`VAR` → the file): the value is never stored.
    public var envFiles: [EnvFile]?
    /// Managed elsewhere: the launchd job that runs it (its label). Never started or stopped by Dozable.
    public var launchd: String?
    public var createdAt: Date
    /// A person stopped it (`doz service stop`): not restarted until started again.
    public var stoppedByYou: Date?
    /// A deploy window (`doz service pause NAME --for 10m`): until then a death is no crash and nothing restarts it; after
    /// it, a service that is not running is started.
    public var pausedUntil: Date?
    /// The health probe's consecutive failures, and the last probe.
    public var healthFailures: Int?
    public var healthAt: Date?
    public var healthOK: Bool?
    /// The tailnet mapping is set (by its start).
    public var tailnetSet: Bool?
    /// 791h: who added it (a helper's workspace adding its own service records itself as its owner already; this is the
    /// person or the agent that asked). nil: you.
    public var addedBy: String?
    /// Who owns it, as a space file says (`lives: run`: removed at the run's finish); nil: the workspace (or the Mac) —
    /// removed only by `doz service rm` or the workspace's delete.
    public var lives: String?
    /// 792 (SV-F3): the folder it starts in, inside `folder` (absolute); nil: `folder`. Its fence is still the service
    /// folder's: `folder` is readable, and the start folder is its working folder.
    public var cwd: String?

    public struct EnvFile: Codable, Equatable, Sendable {
        public var variable: String
        public var path: String
        public init(variable: String, path: String) { self.variable = variable; self.path = path }
    }

    public init(name: String, owner: String, command: [String], folder: String, isolation: String = "fenced", createdAt: Date = Date()) {
        self.name = name; self.owner = owner; self.command = command; self.folder = folder; self.isolation = isolation; self.createdAt = createdAt
    }

    /// Its session on this Mac.
    public var session: String { ServicePolicy.sessionName(name) }
    public var managedElsewhere: Bool { launchd != nil }
}

/// `<store>/services/services.json`.
public struct ServiceFile: Codable, Equatable, Sendable {
    public var version = 1
    public var services: [String: ServiceRecord] = [:]
    public init() {}
}

public enum ServiceStore {
    public static func folder(_ store: DozableStore) -> URL { store.root.appendingPathComponent("services") }
    public static func url(_ store: DozableStore) -> URL { folder(store).appendingPathComponent("services.json") }

    public static func read(_ store: DozableStore) -> ServiceFile {
        guard let d = try? Data(contentsOf: url(store)), let f = try? HostWire.decoder.decode(ServiceFile.self, from: d) else { return ServiceFile() }
        return f
    }

    public static func write(_ store: DozableStore, _ f: ServiceFile) throws {
        try FileManager.default.createDirectory(at: folder(store), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SavedScreens.writePrivate(try HostWire.encoder.encode(f), to: url(store))
    }

    /// The service whose session `s` is (nil: none).
    public static func forSession(_ store: DozableStore, _ s: String) -> ServiceRecord? {
        guard s.hasPrefix(ServicePolicy.sessionPrefix) else { return nil }
        return read(store).services.values.first { $0.session == s }
    }
}

/// What a service request carries (`service-add`; the others name it only).
public struct ServiceSpec: Codable, Equatable, Sendable {
    public var name: String
    /// A workspace (`--in W`); nil: this Mac's (`--mac`).
    public var workspace: String?
    /// 792: a workspace group (`--group G`): the service is the group's, stored with the owner `group:G`. Additive.
    public var group: String?
    public var command: [String]?
    public var folder: String?
    public var port: Int?
    public var health: String?
    public var tailnet: Int?
    /// `unfenced` only when named (`--no-fence`), and `confirmed` (the CLI asked, or `--yes`).
    public var isolation: String?
    public var confirmed: Bool?
    public var secretFiles: [String]?
    public var envFiles: [ServiceRecord.EnvFile]?
    public var launchd: String?
    /// Start it once added (default true).
    public var start: Bool?
    /// `service-pause`: for how many seconds.
    public var forSeconds: Int?
    /// A space file's `lives:` for it.
    public var lives: String?
    /// 792 (SV-F3): `--cwd SUB` — start in this folder inside `--folder`.
    public var cwd: String?
    public init(name: String) { self.name = name }
}

/// One service as `doz service ls` shows it.
public struct ServiceRow: Codable, Equatable, Sendable {
    public var name: String
    public var owner: String
    /// `running`, `stopped`, `paused`, `restarting`, `stopped-restarting`, `exited`, `managed-elsewhere`, `not-running`.
    public var state: String
    public var pid: Int?
    public var port: Int?
    public var health: String?
    /// `ok`, `failing (N)`, or nil (none probed yet, or not running).
    public var healthState: String?
    public var folder: String
    public var isolation: String
    /// What it runs — argv as stored (a secret is a file's path, never its value) with each `--env-file` variable named.
    public var command: [String]
    public var environment: [String]?
    public var tailnet: String?
    public var launchd: String?
    public var pausedUntil: Date?
    /// The keeper's words (`kept · restarted 2× …`).
    public var keep: String?
    public var session: String
    /// 792 (SV-F3): the folder it starts in, when not `folder`.
    public var cwd: String? = nil
}

public struct ServiceList: Codable, Equatable, Sendable {
    public var services: [ServiceRow]
    public init(services: [ServiceRow]) { self.services = services }
}

public struct ServiceDone: Codable, Equatable, Sendable {
    public var service: ServiceRow?
    public var notice: String?
    public init(service: ServiceRow?, notice: String? = nil) { self.service = service; self.notice = notice }
}

/// The rules, pure (ServicePolicyTests).
public enum ServicePolicy {
    public static let sessionPrefix = "svc-"
    public static func sessionName(_ n: String) -> String { sessionPrefix + n }
    /// Three failed probes in a row restart it (through the keeper: the same backoff and cap).
    public static let healthFailuresToRestart = 3
    public static let healthEvery: TimeInterval = 15
    /// The tick: 15 s, or `DOZ_TEST_SERVICE_TICK` (seconds) in a guarded run.
    public static func tick(_ env: [String: String]) -> TimeInterval {
        guard TestSafety.guarded(env), let s = env["DOZ_TEST_SERVICE_TICK"], let v = Double(s), v > 0 else { return healthEvery }
        return v
    }
    /// The longest deploy window.
    public static let longestPause: TimeInterval = 24 * 3600

    /// Why `n` can't be a service's name (nil: it can).
    public static func nameRefusal(_ n: String) -> String? {
        SpaceFormat.isName(n) && n.count <= 40 ? nil : "\"\(n)\" can't be a service's name: a lower-case letter, then lower-case letters, digits and - (at most 40)"
    }

    /// `http:/PATH`, `tcp`, `command:CMD` (nil: valid).
    public static func healthRefusal(_ h: String, port: Int?) -> String? {
        if h == "tcp" { return port == nil ? "--health tcp needs --port" : nil }
        if h.hasPrefix("http:") {
            guard port != nil else { return "--health http:PATH needs --port" }
            let p = String(h.dropFirst(5))
            return p.hasPrefix("/") && !p.contains(where: { $0 == " " || $0.isNewline }) ? nil : "--health http:PATH: a path from / (http:/healthz)"
        }
        if h.hasPrefix("command:"), h.count > 8 { return nil }
        return "--health \(h): http:/PATH, tcp or command:CMD"
    }

    /// Why `port` can't be this service's: another service of this store holds it (named), or another program on this Mac
    /// listens on it (`holder`: what holds it, nil: free). nil: it is free.
    public static func portRefusal(_ port: Int, name: String, services: [ServiceRecord], holder: String?) -> String? {
        guard (1...65535).contains(port) else { return "--port \(port): 1–65535" }
        if let other = services.first(where: { $0.port == port && $0.name != name }) {
            return "port \(port) is the service \(other.name)'s (\(OwnerWords.of(other.owner))) — one port, one service"
        }
        if let h = holder {
            return "port \(port) is taken on this Mac by \(h) — pick another, or, if it runs under its own launchd job, add it as managed elsewhere (--launchd LABEL)"
        }
        return nil
    }

    /// The state in a word, from the record, whether its program runs, and its kept state.
    public static func state(_ s: ServiceRecord, running: Bool, keep: MacKeep?, launchdRunning: Bool? = nil, now: Date = Date()) -> String {
        if s.managedElsewhere { return "managed-elsewhere" }
        if let p = s.pausedUntil, p > now { return "paused" }
        if s.stoppedByYou != nil && !running { return "stopped" }
        if running { return "running" }
        switch keep?.state {
        case "restarting": return "restarting"
        case "stopped-restarting": return "stopped-restarting"
        case "exited": return "exited"
        default: return "not-running"
        }
    }

    /// The health probe said `ok`: the record after, and whether to restart it now (three failures in a row).
    public static func probed(_ s: ServiceRecord, ok: Bool, now: Date) -> (ServiceRecord, restart: Bool) {
        var s = s
        s.healthAt = now
        s.healthOK = ok
        s.healthFailures = ok ? 0 : (s.healthFailures ?? 0) + 1
        let restart = !ok && (s.healthFailures ?? 0) >= healthFailuresToRestart
        if restart { s.healthFailures = 0 }
        return (s, restart)
    }

    /// `10m`, `90s`, `2h` → seconds (nil: not that, or longer than a day).
    public static func pauseSeconds(_ s: String) -> Int? {
        guard let secs = SpaceDozable.everySeconds(s), TimeInterval(secs) <= longestPause else { return nil }
        return secs
    }

    /// The argv a space file's `command:` string runs as.
    public static func shellArgv(_ command: String) -> [String] { ["/bin/sh", "-c", command] }

    /// A secret file Dozable accepts: absolute, a regular file (never a link), the person's own, 0600 or tighter, at most
    /// 64 KiB — and not inside the folder the service runs from (a token kept in a repo is one push from public).
    public static func secretFileRefusal(_ path: String, folder: String, uid: uid_t = getuid()) -> String? {
        guard path.hasPrefix("/") else { return "\(path): a secret file is an absolute path" }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "\(path): no such file" }
        if (st.st_mode & S_IFMT) != S_IFREG { return "\(path): a secret file is a regular file (never a link)" }
        if st.st_uid != uid { return "\(path): it is not yours" }
        if (st.st_mode & 0o077) != 0 { return "\(path): its permissions let others read it — make it yours alone (chmod go-rwx \(path))" }
        if st.st_size > 64 << 10 { return "\(path): more than 64 KiB is no secret file" }
        let f = folder.hasSuffix("/") ? folder : folder + "/"
        if path.hasPrefix(f) { return "\(path) is inside the folder the service runs from — keep its secret outside it (a repo is one push from public)" }
        return nil
    }

    /// An `--env-file` file's value: its bytes, one trailing newline dropped.
    public static func envValue(_ data: Data) -> String {
        var s = String(decoding: data, as: UTF8.self)
        // "\r\n" is one Character in Swift.
        if s.hasSuffix("\r\n") || s.hasSuffix("\n") { s.removeLast() }
        return s
    }

    /// The row's words for a person (`doz service ls`).
    public static func line(_ r: ServiceRow) -> String {
        var t = "\(r.name)  \(r.state)"
        if let p = r.port { t += "  port \(p)" } else { t += "  no port" }
        if let h = r.healthState { t += "  health \(h)" }
        t += "  \(r.isolation == "unfenced" ? "No fence" : "Fenced")"
        t += "  owner \(OwnerWords.short(r.owner))"
        if let l = r.launchd { t += "  (managed elsewhere: launchd \(l))" }
        if let tn = r.tailnet { t += "  tailnet \(tn)" }
        return t
    }

    // MARK: 792 (SV-F1, SV-F3, SV-F4)

    /// SV-F1: the program a service runs, as it will be started from `runIn`: a relative path with a slash (`./serve.sh`,
    /// `bin/server`) is resolved against the folder it starts in — never against wherever `doz` was typed; an absolute path
    /// or a bare name (`node`, found on PATH) is kept. Answers the resolved argv[0], or why it cannot run.
    public static func resolveProgram(_ program: String, runIn: String,
                                      isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Result<String, HostError> {
        if program.hasPrefix("/") || !program.contains("/") { return .success(program) }
        let full = URL(fileURLWithPath: runIn).appendingPathComponent(program).standardizedFileURL.path
        guard full == runIn || full.hasPrefix(runIn.hasSuffix("/") ? runIn : runIn + "/") else {
            return .failure(HostError(.invalid, "\(program): a relative program is inside the folder it starts in (\(DisplayPath.tilde(runIn)))"))
        }
        guard isExecutable(full) else {
            return .failure(HostError(.invalid, "\(program): no program at \(DisplayPath.tilde(full)) (relative to the folder it starts in) — or it is not executable"))
        }
        return .success(full)
    }

    /// SV-F3: `--cwd SUB`, the folder it starts in — a folder inside its service folder (relative to it, or absolute under
    /// it). Answers the absolute folder, or why not.
    public static func startFolder(_ cwd: String?, folder: String) -> Result<String, HostError> {
        guard let cwd, !cwd.isEmpty else { return .success(folder) }
        let base = URL(fileURLWithPath: folder).standardizedFileURL.path
        let full = cwd.hasPrefix("/") ? URL(fileURLWithPath: cwd).standardizedFileURL.path
                                      : URL(fileURLWithPath: base).appendingPathComponent(cwd).standardizedFileURL.path
        guard full == base || full.hasPrefix(base + "/") else {
            return .failure(HostError(.invalid, "--cwd \(cwd): a folder inside its service folder (\(DisplayPath.tilde(base)))"))
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else {
            return .failure(HostError(.invalid, "--cwd \(cwd): no such folder in \(DisplayPath.tilde(base))"))
        }
        let realFull = WorkspaceStore.resolved(full), realBase = WorkspaceStore.resolved(base)
        if realFull != realBase && !realFull.hasPrefix(realBase + "/") {
            return .failure(HostError(.invalid, "--cwd \(cwd): a link out of its service folder"))
        }
        return .success(full)
    }

    /// SV-F4: a runtime's own banner, printed as it exits (Node's `Node.js v22.11.0`) — never the useful last line.
    public static func isRuntimeBanner(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.range(of: #"^(Node\.js|Bun|Deno) v?[0-9]+(\.[0-9]+)*$|^Python [0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
    }

    /// SV-F4: the last useful line of a screen's lines (a trailing runtime banner and blank lines skipped); nil: none.
    public static func usefulLastLine(_ lines: [String]) -> String? {
        lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !isRuntimeBanner($0) }
            ?? lines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// SV-F4 (`logs --follow`): the lines of `now` not already shown in `previous` — a screen scrolls, so the longest end
    /// of `previous` that `now` starts with is skipped; nothing when unchanged.
    public static func newLines(previous: [String], now: [String]) -> [String] {
        if previous == now { return [] }
        var k = min(previous.count, now.count)
        while k > 0 {
            if Array(previous.suffix(k)) == Array(now.prefix(k)) { return Array(now.dropFirst(k)) }
            k -= 1
        }
        return now
    }
}

/// 791e: whether a port on this Mac's loopback is taken, and by what (`lsof`, read only). nil: it is free.
public enum PortHolder {
    /// Can `port` be bound on 127.0.0.1 now? false: something listens there.
    public static func free(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return r == 0
    }

    /// What listens on `port` in words (`python3 (pid 812)`), or nil when the port is free. Unknown holder: "another program".
    /// 792 (SV-F2): only a LISTEN socket takes a port — a connection left in TIME_WAIT (a server just stopped) is not a
    /// holder: what is asked is lsof's LISTEN sockets and whether 127.0.0.1 accepts, never whether a plain bind succeeds.
    public static func holder(_ port: Int) -> String? {
        let accepting = listening(port)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return accepting ? "another program" : nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return decide(accepting: accepting, lsofListen: String(decoding: data, as: UTF8.self))
    }

    /// The holder from what was seen: a LISTEN socket lsof names, else "another program" when 127.0.0.1 accepts, else none.
    public static func decide(accepting: Bool, lsofListen: String) -> String? {
        parseLsof(lsofListen) ?? (accepting ? "another program" : nil)
    }

    /// Is something accepting on 127.0.0.1:`port`?
    public static func listening(_ port: Int) -> Bool { HealthProbe.tcp(port, timeout: 0.5) }

    /// `lsof -Fpc`'s first process: `p812\ncpython3` → `python3 (pid 812)`.
    public static func parseLsof(_ s: String) -> String? {
        var pid: String?, cmd: String?
        for line in s.split(separator: "\n") {
            if line.hasPrefix("p"), pid == nil { pid = String(line.dropFirst()) }
            else if line.hasPrefix("c"), cmd == nil { cmd = String(line.dropFirst()) }
            if pid != nil && cmd != nil { break }
        }
        guard let pid else { return nil }
        return "\(cmd ?? "a program") (pid \(pid))"
    }
}

/// 791e: the health probes, each with a timeout (no shell for http and tcp).
public enum HealthProbe {
    public static func tcp(_ port: Int, timeout: Double = 2) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&p, 1, Int32(timeout * 1000)) == 1 else { return false }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0
    }

    /// GET http://127.0.0.1:PORT/PATH answered 2xx or 3xx.
    public static func http(_ port: Int, path: String, timeout: Double = 3) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return false }
        var q = URLRequest(url: url)
        q.timeoutInterval = timeout
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        guard let (_, resp) = try? await session.data(for: q), let h = resp as? HTTPURLResponse else { return false }
        return (200..<400).contains(h.statusCode)
    }

    /// `/bin/sh -c CMD` in `folder` exited 0 within `timeout` (killed after it).
    public static func command(_ cmd: String, folder: String, timeout: Double = 10) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", cmd]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate(); return false }
        return p.terminationStatus == 0
    }
}

/// 792: who owns a service or a schedule, as a person reads it: `mac` (this Mac's), a workspace's name, or `group:G` (a
/// workspace group's — it outlives any member).
public enum OwnerWords {
    public static let groupPrefix = "group:"
    /// The group an owner names (nil: not a group's).
    public static func group(_ owner: String) -> String? { owner.hasPrefix(groupPrefix) ? String(owner.dropFirst(groupPrefix.count)) : nil }
    /// "this Mac's", "workspace W", "the group G's".
    public static func of(_ owner: String) -> String {
        if owner == "mac" { return "this Mac's" }
        if let g = group(owner) { return "the group \(g)'s" }
        return "workspace \(owner)"
    }
    /// "this Mac", "W", "the group G".
    public static func short(_ owner: String) -> String {
        if owner == "mac" { return "this Mac" }
        if let g = group(owner) { return "the group \(g)" }
        return owner
    }
}
