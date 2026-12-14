import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// `doz sessions watch @mac [--json]` — the status of every session on this Mac as it changes, without polling: the
/// daemon's `session-watch` stream turned into the public NDJSON (`SessionWatchWire`; docs/engineering/sessions.md,
/// "Watching sessions"). It never starts a daemon (and respects `doz daemon stop`); it ends when its stdin reaches EOF
/// (exit 0: whoever started it is gone), when the daemon goes away (exit 6), or when the running daemon is older than
/// the stream (exit 7, after a last `{"type":"unsupported"}` line).
struct SessionsWatch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "watch",
        abstract: "Follow the status of this Mac's sessions as it changes (no polling): one line per change.",
        discussion: """
            doz sessions watch @mac prints every session on this Mac and what its program reports, then one line each \
            time a status changes or a session ends, until stdin closes (exit 0). With --json: NDJSON for a program — \
            a hello line, a snapshot line, then status and ended lines (the program's own message and title are never \
            included). It never starts a daemon: with none running it exits 6, and when the daemon stops it exits 6. \
            A daemon too old to stream exits 7 (doz daemon stop; the next command starts this build's) — then read \
            doz sessions @mac --json instead.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "@mac (this Mac's sessions).") var name: String

    func run() async throws {
        guard MacPlace.isPlace(name) else {
            throw fail(HostError(.usage, "doz sessions watch is for this Mac's sessions: doz sessions watch @mac"), g)
        }
        signal(SIGPIPE, SIG_IGN)
        let store = g.dozableStore
        let client: HostClient
        do {
            client = try HostClient.connect(store: store, autostart: false, respectStop: true)
        } catch {
            throw stop(DozableExit.unavailable, "no daemon is running (this command never starts one): \(HostError.from(error).message)")
        }
        var r = HostRequest(.sessionWatch, name: MacPlace.name)
        r.v = HostProtocol.sessionWatchVersion
        let first: HostMessage?
        do {
            try client.send(r)
            first = try client.next()
        } catch {
            throw stop(DozableExit.unavailable, "the daemon closed the connection: \(HostError.from(error).message)")
        }
        guard let first else { throw stop(DozableExit.unavailable, "the daemon closed the connection before answering") }
        if first.ok == false {
            let e = first.error ?? HostError(.failed, "the daemon gave no reason")
            let code = SessionWatchExit.forRefusal(e.code)
            if code == DozableExit.notImplemented {
                if g.json { _ = emit(SessionWatchWire.unsupported) }
                throw stop(code, "the running daemon cannot stream its sessions' status (\(e.message)) — doz daemon stop switches to this build; meanwhile read doz sessions @mac --json")
            }
            throw stop(code, e.message)
        }
        guard let snapshot = try? (first.result ?? .null).decode(SessionWatchSnapshot.self) else {
            throw stop(DozableExit.notImplemented, "an answer this doz cannot read — is the daemon of another build? (doz daemon stop)")
        }
        if g.json {
            guard emit(SessionWatchWire.hello(place: snapshot.place, daemon: snapshot.daemon)), emit(SessionWatchWire.snapshot(snapshot))
            else { throw ExitCode.success }
        } else {
            guard emit("watching this Mac's sessions (daemon \(snapshot.daemon)) — Ctrl-D or Ctrl-C to stop") else { throw ExitCode.success }
            for s in snapshot.sessions {
                _ = emit("\(s.name): " + (s.ended ? "ended" : s.status.map { $0.label + ($0.app.map { " (\($0))" } ?? "") } ?? "no status"))
            }
        }
        Self.exitAtStdinEOF()
        while true {
            let m: HostMessage?
            do { m = try client.next() } catch { m = nil }
            guard let m else { throw stop(DozableExit.unavailable, "the daemon went away") }
            if m.ok == false { throw stop(DozableExit.code(for: m.error ?? HostError(.failed, "stream ended")), m.error?.message ?? "the stream ended") }
            guard let e = m.event, let line = g.json ? SessionWatchWire.line(e) : SessionWatchWire.human(e) else { continue }
            if !emit(line) { throw ExitCode.success }                   // nobody reads stdout any more
        }
    }

    /// One line on stdout (false: it cannot be written — the reader is gone).
    private func emit(_ line: String) -> Bool { UnixSocket.writeAll(STDOUT_FILENO, Data((line + "\n").utf8)) }

    /// The reason on stderr (never stdout: a reader of --json reads only the wire there), then `code`.
    private func stop(_ code: Int32, _ message: String) -> ExitCode {
        if !g.quiet || code != 0 { Out.stderr("doz: \(message)\n") }
        return ExitCode(code)
    }

    /// stdin is read only to see it close: the parent that started this went away (exit 0). A stdin that cannot be read
    /// at all (none open) is not watched.
    static func exitAtStdinEOF() {
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(STDIN_FILENO, &buf, buf.count)
                if n > 0 { continue }
                if n < 0 && errno == EINTR { continue }
                if n == 0 { Darwin.exit(0) }
                return
            }
        }
    }
}

/// How `doz sessions watch` exits for a daemon's refusal — pure. A daemon that cannot read the op (an older one answers
/// "invalid": it cannot decode the request) or speaks an older protocol ("version"), or a build without sessions on this
/// Mac ("not implemented"): 7, the reader falls back to `doz sessions @mac --json`. Anything else: its usual code.
enum SessionWatchExit {
    static func forRefusal(_ code: HostError.Code) -> Int32 {
        switch code {
        case .version, .invalid, .notImplemented: DozableExit.notImplemented
        default: ExitCodes.exit(for: code)
        }
    }
}
