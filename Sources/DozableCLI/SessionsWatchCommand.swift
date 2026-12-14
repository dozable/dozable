import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// 883: `doz sessions watch @mac [--json]` — this Mac's sessions as they change, pushed by the daemon (`sessions-watch`):
/// one snapshot, then one line per change, nothing while nothing changes. Made to be ONE long-lived child of an app (in
/// place of polling `doz sessions ls @mac --json`). It never starts a daemon: with none it says so once and waits, and
/// when one answers again (started, restarted, upgraded) it sends a fresh snapshot (`SessionWatchReconnect`). It ends when
/// its standard input closes (a pipe or a terminal), on SIGTERM, or when the process that started it is gone.
struct SessionsWatch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "watch",
        abstract: "Follow this Mac's sessions as they change: one snapshot, then a line per change (--json: one JSON object per line).",
        discussion: """
            doz sessions watch @mac --json is for an app or a script that shows what its agents are doing: it prints every \
            session first ({"v":1,"type":"snapshot","rows":[…]}), then one line per change ("changed" with the whole row, \
            "removed" with the name), and nothing while nothing changes — the daemon pushes them, nobody polls. A row has \
            the names doz sessions ls @mac --json uses: name, pid, ended, gone, and status (state, kind, app, updatedAt and \
            attention), without the program's own text. It never starts the daemon: while none runs it prints \
            {"v":1,"type":"daemon","state":"stopped"} once and tries again every few seconds, and when one answers it prints \
            a new snapshot (also after a restart or an upgrade). It stops when its standard input closes (a pipe or a \
            terminal), on SIGTERM, or when the process that started it ends. Each line is written whole and at once.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "@mac") var name: String

    func run() async throws {
        guard MacPlace.isPlace(name) else {
            throw fail(HostError(.usage, "sessions watch follows this Mac's sessions: \(CommandName.current) sessions watch @mac"), g)
        }
        TestSafety.checkStore(g.dozableStore.root)
        WatchExit.install()
        let json = g.json
        var machine = SessionWatchReconnect()
        var input = attempt()
        while true {
            var next: (input: SessionWatchReconnect.Input, client: HostClient?, first: HostMessage?)?
            for a in machine.next(input.input) {
                switch a {
                case .say(let state): emit(SessionWatchEvent.daemon(state), json: json)
                case .retry(let s):
                    usleep(useconds_t(s * 1_000_000))
                    next = attempt()
                case .stream:
                    if let c = input.client { follow(c, first: input.first, json: json) }
                    next = (.streamEnded, nil, nil)
                }
            }
            input = next ?? attempt()
        }
    }

    /// One try: a subscription and its first line, or why not.
    private func attempt() -> (input: SessionWatchReconnect.Input, client: HostClient?, first: HostMessage?) {
        let store = g.dozableStore
        guard store.hostIsRunning(), let c = try? HostClient.connect(store: store, autostart: false) else { return (.connectFailed, nil, nil) }
        do {
            try c.send(HostRequest(.sessionsWatch, name: MacPlace.name))
            guard let m = try c.next() else { return (.connectFailed, nil, nil) }
            if m.ok == false {
                // An older daemon cannot read the request ("invalid") or speaks another protocol ("version").
                if let code = m.error?.code, code == .invalid || code == .version { return (.unsupported, nil, nil) }
                return (.connectFailed, nil, nil)
            }
            return (.connected, c, m)
        } catch {
            return (.connectFailed, nil, nil)
        }
    }

    /// Print the subscription's lines until it ends.
    private func follow(_ c: HostClient, first: HostMessage?, json: Bool) {
        var m = first
        while true {
            if let v = m?.result {
                if let e = try? v.decode(SessionWatchEvent.self) { emit(e, json: json) }
                else if json, let d = try? HostWire.encoder.encode(v) { Self.write(d + Data([10])) }   // a newer type: as it came
            }
            guard let n = try? c.next() else { return }
            m = n
        }
    }

    private func emit(_ e: SessionWatchEvent, json: Bool) {
        if json { Self.write(e.jsonLine) } else { Self.write(Data(Self.text(e).utf8)) }
    }

    /// One write per line: a reader never sees half of one.
    static func write(_ d: Data) {
        d.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(STDOUT_FILENO, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; Darwin.exit(0) }      // nobody reads any more
                off += n
            }
        }
    }

    /// The lines a person reads.
    static func text(_ e: SessionWatchEvent) -> String {
        switch e.type {
        case .snapshot:
            let rows = e.rows ?? []
            return "this Mac: \(rows.count) session\(rows.count == 1 ? "" : "s")\n" + rows.map(rowLine).joined()
        case .changed: return e.row.map(rowLine) ?? ""
        case .removed: return "\(e.name ?? "?"): removed\n"
        case .daemon:
            return e.state == "unsupported"
                ? "the running daemon cannot be watched (an older build) — waiting for a newer one (\(CommandName.current) daemon stop starts it)\n"
                : "no daemon is running — waiting for one\n"
        }
    }

    static func rowLine(_ r: SessionWatchRow) -> String {
        var parts = [r.name + ":", r.gone == true ? "gone" : r.ended ? "ended" : "running"]
        if let s = r.status {
            parts.append((s.app.map { $0 + " " } ?? "") + s.label)
            if let a = s.attention, !r.ended { parts.append("· " + a.words) }
        }
        return parts.joined(separator: " ") + "\n"
    }
}

/// How a watcher ends besides SIGTERM (whose default ends it): its standard input closing — when it is a pipe, a socket or
/// a terminal (never /dev/null, which is closed from the start) — and the process that started it going away (it would
/// otherwise run forever, adopted by launchd).
enum WatchExit {
    static func install(parent: pid_t = getppid()) {
        var st = stat()
        if fstat(STDIN_FILENO, &st) == 0 {
            let kind = st.st_mode & S_IFMT
            if kind == S_IFIFO || kind == S_IFSOCK || isatty(STDIN_FILENO) == 1 {
                Thread.detachNewThread {
                    var buf = [UInt8](repeating: 0, count: 256)
                    while true {
                        let n = read(STDIN_FILENO, &buf, buf.count)
                        if n < 0 && errno == EINTR { continue }
                        if n <= 0 { exit(0) }
                    }
                }
            }
        }
        guard parent > 1 else { return }               // started by launchd itself: nothing to outlive
        Thread.detachNewThread {
            while true {
                sleep(2)
                if orphaned(started: parent, now: getppid()) { exit(0) }
            }
        }
    }

    /// The process that started it is gone (pure): it was re-parented.
    static func orphaned(started: pid_t, now: pid_t) -> Bool { started > 1 && now != started }
}
