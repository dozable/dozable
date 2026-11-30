import Darwin
import Foundation
import DozableHost

/// One UI per store, and a way to get a NEW link from the one that runs (590; DeckStack 503's
/// `deck stack web link`, over its owner-only control socket).
///
///     <store>/ui.lock   flock'd by the running UI for its whole life
///     <store>/ui.sock   0600, in the user's own store directory; the peer's uid is checked too
///
/// The socket speaks one line each way: `link` → a fresh one-use launch URL; `rotate` → the same after
/// every session ended; `status` → the origin and the open pages; (605) `restart` → `restarting ORIGIN`
/// or `refused WHY` (the UI then restarts itself: `onRestart`). That URL is a bearer
/// credential (for the UI only, for a few minutes, once): the only other place it goes is a
/// browser (LaunchServices, never a process argument) or the TTY the user asked it be printed on.
/// 791 (W-F2): what keeps a dashboard in use now — `ui.sock`'s `usage` answer, and what `doz ui status` says keeps one
/// that was asked to stop when unused. Counts only: no address, cookie or key.
public struct WebInUse: Codable, Sendable, Equatable {
    public var pages: Int
    public var fileWatches: Int
    public var chatStreams: Int
    public var terminals: Int
    public var operations: Bool
    /// Set on the `usage` answer: the dashboard was asked to stop once nothing is in use.
    public var stopWhenUnused: Bool?

    public init(pages: Int, fileWatches: Int, chatStreams: Int, terminals: Int, operations: Bool, stopWhenUnused: Bool? = nil) {
        self.pages = pages
        self.fileWatches = fileWatches
        self.chatStreams = chatStreams
        self.terminals = terminals
        self.operations = operations
        self.stopWhenUnused = stopWhenUnused
    }

    public var isIdle: Bool { pages == 0 && fileWatches == 0 && chatStreams == 0 && terminals == 0 && !operations }

    /// What is still in use, in words ("1 terminal still attached"); empty when nothing is.
    public var reasons: [String] {
        func n(_ k: Int, _ one: String, _ many: String) -> String { "\(k) \(k == 1 ? one : many)" }
        var out: [String] = []
        if pages > 0 { out.append(n(pages, "page", "pages") + " open") }
        if terminals > 0 { out.append(n(terminals, "terminal", "terminals") + " still attached") }
        if chatStreams > 0 { out.append(n(chatStreams, "chat stream", "chat streams") + " open") }
        if fileWatches > 0 { out.append(n(fileWatches, "file watch", "file watches") + " open") }
        if operations { out.append("an operation running or waiting") }
        return out
    }
}

public enum WebControl {
    public static func lockFile(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.lock") }
    public static func socket(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.sock") }
    /// 594 W18: the port the store's last UI listened on (0600) — the next `doz ui` asks for it again,
    /// so a page left open reconnects to the same origin. Not a secret; a page there still needs a
    /// new link to sign in.
    public static func portFile(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.port") }

    /// The address a new UI binds: the last port when nothing listens there, else the OS's pick.
    public static func address(_ store: DozableStore) -> WebLoopbackAddress {
        guard let port = rememberedPort(store), let a = WebLoopbackAddress(reusing: port) else { return WebLoopbackAddress() }
        return a
    }

    /// 605: the port the store's last UI listened on, if any.
    public static func rememberedPort(_ store: DozableStore) -> Int? {
        guard let s = try? String(contentsOf: portFile(store), encoding: .utf8),
              let port = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)), (1024...65_535).contains(port) else { return nil }
        return port
    }

    /// 605: where the next UI of this store will listen — `ui.port` when set (a fixed port), else the
    /// remembered one (nil: the OS will pick). What `doz ui restart` compares with the running port.
    public static func nextPort(_ store: DozableStore, configured: Int) -> Int? {
        configured != 0 ? configured : rememberedPort(store)
    }

    /// 605: why a cookie no longer signs in (`WebSessionStore`: digests and reasons, 0600).
    public static func revokedFile(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.revoked") }
    /// 605: the UI's operations ring, kept across a restart (`WebOperations`, 0600).
    public static func operationsFile(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.operations.json") }

    /// Remember the port this UI listens on.
    public static func rememberPort(_ store: DozableStore, _ port: Int) {
        let url = portFile(store)
        guard (try? "\(port)\n".write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        chmod(url.path, 0o600)
    }

    /// Take the store's UI lock for the life of the process; nil when another UI holds it.
    public static func takeLock(_ store: DozableStore) throws -> Int32? {
        try store.ensureDirectory()
        let fd = open(lockFile(store).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HostError(.failed, "cannot open \(lockFile(store).path): \(String(cString: strerror(errno)))") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return nil
        }
        // Who holds the lock — for `holderNote` when this UI stops answering (a Ctrl-Z'd one held it and every
        // later `doz ui` waited on it forever). Informational: the flock is what decides.
        let pid = Data("\(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = pid.withUnsafeBytes { pwrite(fd, $0.baseAddress, pid.count, 0) }
        return fd
    }

    /// How long a client waits for the running UI to answer one line on ui.sock (it answers at once).
    public static let answerTimeoutSeconds = 3

    /// When the store's UI lock is HELD but ui.sock gave no answer: one line naming the holder and what to do —
    /// nil when no UI holds the lock (then "no doz ui is running" is the truth). A process stopped with Ctrl-Z
    /// still has its socket accepted by the kernel, so only a timeout tells it apart from a live one.
    public static func holderNote(_ store: DozableStore) -> String? {
        let fd = open(lockFile(store).path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { flock(fd, LOCK_UN); return nil }      // nobody holds it
        var buf = [UInt8](repeating: 0, count: 32)
        let n = pread(fd, &buf, buf.count, 0)
        let pid = n > 0 ? Int32(String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        let who = pid.map { "a doz ui (pid \($0))" } ?? "a doz ui"
        if let pid, processIsStopped(pid) {
            return "\(who) holds this store but is suspended (Ctrl-Z) — type fg in its terminal and quit it, or: kill -CONT \(pid); kill \(pid) — then run doz ui again"
        }
        return "\(who) holds this store but is not answering — \(pid.map { "kill \($0)" } ?? "quit it"), then run doz ui again"
    }

    /// The pid of the process holding the store's UI lock; nil when nobody holds it (or no pid was recorded).
    public static func lockHolder(_ store: DozableStore) -> pid_t? {
        let fd = open(lockFile(store).path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { flock(fd, LOCK_UN); return nil }
        var buf = [UInt8](repeating: 0, count: 32)
        let n = pread(fd, &buf, buf.count, 0)
        guard n > 0, let pid = Int32(String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return nil }
        return pid
    }

    /// True when `pid` is stopped (SSTOP — Ctrl-Z, or SIGSTOP).
    public static func processIsStopped(_ pid: Int32) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat == SSTOP
    }

    /// 605: what `restart` does — answers nil to go ahead (then `restart()` runs after the answer is
    /// written), or why not.
    public struct Restarter: Sendable {
        public let check: @Sendable () -> String?
        public let restart: @Sendable () -> Void
        public init(check: @escaping @Sendable () -> String?, restart: @escaping @Sendable () -> Void) {
            self.check = check
            self.restart = restart
        }
    }

    /// Serve `link` requests for `server` on a background thread. Returns the listening fd.
    @discardableResult
    public static func serve(_ store: DozableStore, server: DozableWebServer, restarter: Restarter? = nil) throws -> Int32 {
        let lfd = try UnixSocket.listen(socket(store).path, backlog: 8)
        server.restarter = restarter                      // 714: the page's Restart dashboard restarts the same way
        Thread.detachNewThread {
            while true {
                let c = accept(lfd, nil, nil)
                if c < 0 {
                    if errno == EINTR { continue }
                    return
                }
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                answer(c, server: server, restarter: restarter)
                close(c)
            }
        }
        return lfd
    }

    private final class Box: @unchecked Sendable { var url: URL? }

    private static func answer(_ fd: Int32, server: DozableWebServer, restarter: Restarter?) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard let line = LineReader(fd: fd).readLine(limit: 64) else { return }
        let command = String(decoding: line, as: UTF8.self)
        // 617: `show try[/AGENT]` — the open pages go to the Quick try (`doz try --ui`); answers `shown N` (pages told).
        if let page = WebControl.showPage(command) {
            server.showPages("#/" + page)
            _ = UnixSocket.writeAll(fd, Data("shown \(server.openPages)\n".utf8))
            return
        }
        // 791 (W-F2): stop once nothing is open — `stopping-when-unused PAGES`.
        if command == "stop-when-unused" {
            server.stopWhenUnused = true
            _ = UnixSocket.writeAll(fd, Data("stopping-when-unused \(server.openPages)\n".utf8))
            return
        }
        // 791 (W-F2): `usage` → `usage {JSON}` — what is in use now (counts only), and whether it was asked to stop when
        // unused. A new line: an older doz ui answers nothing, and `status`'s line is unchanged for older clients.
        if command == "usage" {
            var u = server.inUse
            u.stopWhenUnused = server.stopWhenUnused
            let json = (try? JSONEncoder().encode(u)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            _ = UnixSocket.writeAll(fd, Data("usage \(json)\n".utf8))
            return
        }
        // 791 (W-F2): `started-for` → `started-for {JSON}` | `started-for none` (started by hand) — the app this dashboard
        // watches; `adopt-app PID` → `adopted {JSON}` | `refused WHY` — a relaunched app takes it over.
        if command == "started-for" {
            let json = server.startedFor.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "none"
            _ = UnixSocket.writeAll(fd, Data("started-for \(json)\n".utf8))
            return
        }
        if let pid = WebAppOwner.adoptLine(command) {
            switch server.adoptApp(pid) {
            case .adopted(let s):
                let json = (try? JSONEncoder().encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                _ = UnixSocket.writeAll(fd, Data("adopted \(json)\n".utf8))
            case .refused(let why):
                _ = UnixSocket.writeAll(fd, Data("refused \(why)\n".utf8))
            }
            return
        }
        guard ["link", "rotate", "status", "restart"].contains(command) else { return }
        if command == "restart" {
            guard let restarter else { _ = UnixSocket.writeAll(fd, Data("refused this doz ui cannot restart itself\n".utf8)); return }
            if let why = restarter.check() {
                _ = UnixSocket.writeAll(fd, Data("refused \(why.replacingOccurrences(of: "\n", with: " "))\n".utf8))
                return
            }
            _ = UnixSocket.writeAll(fd, Data("restarting \(server.origin.value)\n".utf8))
            restarter.restart()
            return
        }
        if command == "status" {
            // 594 W19: the origin and how many pages are open (no key in it).
            _ = UnixSocket.writeAll(fd, Data("\(server.origin.value) \(server.openPages)\n".utf8))
            return
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.url = command == "rotate" ? await server.rotate() : await server.newLink()
            done.signal()
        }
        done.wait()
        guard let url = box.url else { return }
        _ = UnixSocket.writeAll(fd, Data((url.absoluteString + "\n").utf8))
    }

    private static func ask(_ store: DozableStore, _ command: String) -> String? {
        guard let fd = UnixSocket.connect(socket(store).path) else { return nil }
        defer { close(fd) }
        // Never wait forever: a suspended UI's socket is still accepted by the kernel, and nothing ever answers.
        var tv = timeval(tv_sec: answerTimeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard UnixSocket.writeAll(fd, Data((command + "\n").utf8)), let line = LineReader(fd: fd).readLine(limit: 1024) else { return nil }
        return String(decoding: line, as: UTF8.self)
    }

    private static func launchURL(_ s: String?) -> URL? {
        guard let s, let url = URL(string: s), url.scheme == "http", url.host == WebLoopbackAddress.host,
              url.fragment?.hasPrefix("cap=") == true else { return nil }
        return url
    }

    /// 617: the pages a control line may show — the Quick try, with an agent or not; 789: the Workspaces page and one
    /// workspace's page (`doz ui open`). nil: not a `show` line, or another page.
    public static func showPage(_ command: String) -> String? {
        guard command.hasPrefix("show ") else { return nil }
        let page = String(command.dropFirst(5))
        return page.range(of: #"^(try(/[a-z0-9][a-z0-9-]{0,39})?|workspaces|w/[a-z0-9][a-z0-9-]{0,39})$"#, options: .regularExpression) != nil ? page : nil
    }

    /// 617: point the running UI's open pages at `page` (`try`, `try/AGENT`, `workspaces`, `w/NAME`); the number of pages told, or nil when no
    /// UI runs (or it is an older one that does not know the line).
    public static func requestShow(_ store: DozableStore, page: String) -> Int? {
        guard showPage("show " + page) != nil, let line = ask(store, "show " + page), line.hasPrefix("shown ") else { return nil }
        return Int(line.dropFirst(6))
    }

    /// 791 (W-F2): ask the running UI to stop once nothing is open; the pages open now, or nil when no UI runs (or an
    /// older one that does not know the line).
    public static func requestStopWhenUnused(_ store: DozableStore) -> Int? {
        guard let line = ask(store, "stop-when-unused"), line.hasPrefix("stopping-when-unused ") else { return nil }
        return Int(line.dropFirst("stopping-when-unused ".count))
    }

    /// 791 (W-F2): what the running UI has in use now; nil when no UI runs (or an older one that does not know the line).
    public static func requestUsage(_ store: DozableStore) -> WebInUse? {
        guard let line = ask(store, "usage"), line.hasPrefix("usage ") else { return nil }
        return try? JSONDecoder().decode(WebInUse.self, from: Data(line.dropFirst("usage ".count).utf8))
    }

    /// 791 (W-F2): the app the running UI was started for. `.none`: no UI answers (or an older one); `.some(nil)`: started by hand.
    public static func requestStartedFor(_ store: DozableStore) -> WebStartedFor?? {
        guard let line = ask(store, "started-for"), line.hasPrefix("started-for ") else { return .none }
        let rest = line.dropFirst("started-for ".count)
        if rest == "none" { return .some(nil) }
        guard let s = try? JSONDecoder().decode(WebStartedFor.self, from: Data(rest.utf8)) else { return .none }
        return .some(s)
    }

    /// 791 (W-F2): a relaunched app takes over the running UI (`adopt-app PID`). nil: no UI answers (or an older one).
    public static func requestAdopt(_ store: DozableStore, pid: Int32) -> WebAppOwner.Adoption? {
        guard let line = ask(store, "adopt-app \(pid)") else { return nil }
        if line.hasPrefix("refused ") { return .refused(String(line.dropFirst("refused ".count))) }
        guard line.hasPrefix("adopted "),
              let s = try? JSONDecoder().decode(WebStartedFor.self, from: Data(line.dropFirst("adopted ".count).utf8)) else { return nil }
        return .adopted(s)
    }

    /// Ask the store's running UI for a new link; nil when no UI runs for this store.
    public static func requestLink(_ store: DozableStore) -> URL? { launchURL(ask(store, "link")) }

    /// 594 W19: end every session of the running UI (each open page is told to use a new link) and
    /// get that new link; nil when no UI runs.
    public static func requestRotate(_ store: DozableStore) -> URL? { launchURL(ask(store, "rotate")) }

    /// 605: ask the running UI to restart itself: `.success(origin)` (it is restarting), `.failure` with
    /// why not; nil when no UI runs for this store.
    public static func requestRestart(_ store: DozableStore) -> Result<String, HostError>? {
        guard let line = ask(store, "restart") else { return nil }
        if line.hasPrefix("restarting ") { return .success(String(line.dropFirst("restarting ".count))) }
        if line.hasPrefix("refused ") { return .failure(HostError(.failed, String(line.dropFirst("refused ".count)))) }
        return .failure(HostError(.failed, "the running doz ui did not understand restart — it is an older doz ui; stop it (Ctrl-C) and run doz ui"))
    }

    /// 594 W19: the running UI's origin and its open pages; nil when no UI runs for this store.
    public static func requestStatus(_ store: DozableStore) -> (origin: String, pages: Int)? {
        guard let parts = ask(store, "status")?.split(separator: " "), parts.count == 2, let n = Int(parts[1]),
              parts[0].hasPrefix("http://\(WebLoopbackAddress.host):") else { return nil }
        return (String(parts[0]), n)
    }

    /// 594 W19: the sessions a restarted UI keeps (`WebSessionStore`: cookie digests, 0600).
    public static func sessionsFile(_ store: DozableStore) -> URL { store.root.appendingPathComponent("ui.sessions") }

    /// Remove the socket when the UI stops.
    public static func cleanUp(_ store: DozableStore, listenFD: Int32, lockFD: Int32) {
        unlink(socket(store).path)
        close(listenFD)
        flock(lockFD, LOCK_UN)
        close(lockFD)
    }
}
