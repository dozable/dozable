import Darwin
import DozableHost
import DozableKit
import Foundation

/// 861 — the CLI's side of the terminal handoff (`TerminalHandoff`): finds the terminal's `AGENT_HOST_HANDOFF`, checks it,
/// and runs it argv-only — never a shell —, stdin /dev/null, at most 5 s and 64 KiB of output. Its environment is this
/// terminal's (the app needs its own variables to find itself). Nothing here decides trust: the app decides whom it lets
/// in (it registers the pid itself), and the daemon checks everything it is handed.
enum TerminalHandoffRunner {
    static let timeout: Double = 5

    /// The executable, or why it is not used. nil `program` (no variable): no handoff, nothing said.
    static func executable(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> (path: String?, why: String?) {
        guard let p = environment[TerminalHandoff.programVariable], !p.isEmpty else { return (nil, nil) }
        if let why = refusal(p) { return (nil, why) }
        return (p, nil)
    }

    /// Why the file at `p` is not run: absolute, a regular file (no link), yours, executable, not writable by others.
    static func refusal(_ p: String) -> String? {
        guard p.hasPrefix("/"), !p.split(separator: "/").contains("..") else { return "\(TerminalHandoff.programVariable) is not an absolute path" }
        var st = stat()
        guard lstat(p, &st) == 0 else { return "\(TerminalHandoff.programVariable) names nothing (\(DisplayPath.tilde(p)))" }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return "\(DisplayPath.tilde(p)) is not a plain file" }
        guard st.st_uid == getuid() else { return "\(DisplayPath.tilde(p)) is not yours" }
        guard (st.st_mode & 0o022) == 0 else { return "\(DisplayPath.tilde(p)) may be changed by others" }
        guard access(p, X_OK) == 0 else { return "\(DisplayPath.tilde(p)) is not executable" }
        return nil
    }

    enum Outcome: Equatable {
        case handoff(TerminalHandoff)
        case failed(String)
    }

    /// Run it with `args`; its output parsed and checked.
    static func run(_ exe: String, _ args: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return .failed("it did not start (\(error.localizedDescription))") }
        final class Collected: @unchecked Sendable { let lock = NSLock(); var out = Data(); var err = Data(); var over = false }
        let got = Collected()
        let group = DispatchGroup()
        for (h, isOut) in [(out.fileHandleForReading, true), (err.fileHandleForReading, false)] {
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                while true {
                    let d = h.availableData
                    if d.isEmpty { break }
                    got.lock.lock()
                    if isOut {
                        if got.out.count + d.count > TerminalHandoff.maximumOutput { got.over = true } else { got.out.append(d) }
                    } else if got.err.count < 2048 { got.err.append(d.prefix(2048 - got.err.count)) }
                    got.lock.unlock()
                }
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(10_000) }
        if p.isRunning {
            p.terminate(); usleep(200_000)
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            return .failed("it took longer than \(Int(timeout)) s")
        }
        p.waitUntilExit()
        _ = group.wait(timeout: .now() + 1)
        got.lock.lock(); defer { got.lock.unlock() }
        if got.over { return .failed("it printed more than \(TerminalHandoff.maximumOutput / 1024) KiB") }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            let why = String(decoding: got.err, as: UTF8.self).split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            return .failed(why.isEmpty || TerminalHandoff.hasControl(why) ? "it exited \(p.terminationStatus)" : why)
        }
        do { return .handoff(try TerminalHandoff.parse(got.out)) } catch {
            return .failed((error as? HostError)?.message ?? "\(error)")
        }
    }

    /// Before a start: what the held program gets (`prepare`).
    static func prepare(_ exe: String, session: String, program: String, folder: String, args: [String],
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        run(exe, ["prepare", "--session", session, "--program", program, "--folder", folder, "--"] + args, environment: environment)
    }

    /// After a start, and at an attach: the app told which process it is (`connect`).
    static func connect(_ exe: String, session: String, pid: Int, environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        run(exe, ["connect", "--session", session, "--pid", String(pid)], environment: environment)
    }

    /// The programs a handoff is asked for — the agents the convention knows (others start as before).
    static func handoffProgram(_ argv: [String]) -> String? {
        guard let p = MacPlace.program(argv) else { return nil }
        let n = (p as NSString).lastPathComponent
        return ["claude", "agy", "codex"].contains(n) ? n : nil
    }

    /// The person's own words after the program (what `prepare` gets after `--`).
    static func programArgs(_ argv: [String]) -> [String] {
        guard let i = MacPlace.programIndex(argv), i < argv.count else { return [] }
        return Array(argv[(i + 1)...])
    }
}

/// 861 — what `doz hold` and `doz attach @mac` do with a terminal's handoff: prepare it before a start, connect the
/// program's pid after a start and at each attach, and arm Ctrl-] r to restart the program into THIS terminal's app.
/// Every failure is said in one line and the session goes on without it — never a refused start.
enum HoldHandoff {
    /// The CLI's own reading of `mac.terminal_handoff` (the daemon checks it again).
    static func on() -> Bool { DozableSettings.load().string(SettingKey.macTerminalHandoff) != "off" }

    static func say(_ line: String, _ g: GlobalOptions) { if !g.json { Out.stderr("[doz] \(line)\n") } }

    /// Before a NEW session starts: the handoff to send with it (nil: none — no such terminal, fenced, another program,
    /// the setting off, or it failed, said).
    static func prepare(session: String, argv: [String], folder: String, fenced: Bool, _ g: GlobalOptions,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> TerminalHandoff? {
        let term = TerminalHandoffRunner.executable(environment)
        guard term.path != nil || term.why != nil else { return nil }
        guard on() else { return nil }
        if let why = term.why { say("not connected to this terminal's app: \(why)", g); return nil }
        if fenced { say("fenced: not connected to this terminal's app (a fenced session never takes its handoff)", g); return nil }
        guard let program = TerminalHandoffRunner.handoffProgram(argv) else { return nil }
        switch TerminalHandoffRunner.prepare(term.path!, session: session, program: program, folder: folder,
                                             args: TerminalHandoffRunner.programArgs(argv), environment: environment) {
        case .handoff(let h): return h
        case .failed(let why): say("not connected to this terminal's app: \(why)", g); return nil
        }
    }

    /// The app told which process the held program is; the handoff it answers (for the attach request), nil when it was not.
    @discardableResult
    static func connect(session: String, pid: Int?, _ g: GlobalOptions, quietOK: Bool = false,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> TerminalHandoff? {
        guard on(), let exe = TerminalHandoffRunner.executable(environment).path else { return nil }
        guard let pid, pid > 1 else { say("not connected: its program's pid is not known", g); return nil }
        switch TerminalHandoffRunner.connect(exe, session: session, pid: pid, environment: environment) {
        case .handoff(let h):
            if !quietOK, !g.quiet { say("connected to \(h.label)", g) }
            return h
        case .failed(let why):
            say("not connected to this terminal's app: \(why)", g)
            return nil
        }
    }

    /// An attach (`doz hold` coming back, `doz attach @mac S`) from a terminal that hands off: a running unfenced session
    /// that started with a handoff is connected to THIS terminal's app (it re-scopes there), and the attach carries the
    /// answer so the daemon rewrites the session's file. One that started without: told how to bring it in (Ctrl-] r).
    /// Either way Ctrl-] r restarts it into this terminal's app.
    static func beforeAttach(session: String, store: DozableStore, _ g: GlobalOptions,
                             environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard on(), TerminalHandoffRunner.executable(environment).path != nil,
              let m = try? HostClient.request(HostRequest(.sessions, name: MacPlace.name), store: store, autostart: false), m.ok == true,
              let rows = try? m.result?.decode([SessionRow].self), let row = rows.first(where: { $0.name == session }) else { return }
        if row.fenced == true { say("fenced: not connected to this terminal's app", g); return }
        guard let argv = row.argv, TerminalHandoffRunner.handoffProgram(argv) != nil else { return }
        AttachHandoff.restart = { prepare(session: session, argv: argv, folder: row.folder ?? FileManager.default.currentDirectoryPath, fenced: false, g, environment: environment) }
        AttachHandoff.afterRestart = {
            guard let m = try? HostClient.request(HostRequest(.sessions, name: MacPlace.name), store: store, autostart: false), m.ok == true,
                  let rows = try? m.result?.decode([SessionRow].self), let r = rows.first(where: { $0.name == session }), !r.ended else { return }
            connect(session: session, pid: r.pid, g, quietOK: true, environment: environment)
        }
        guard !row.ended else { return }
        if row.handoff == nil {
            say("session \(session) started without this terminal's handoff — Ctrl-] r restarts it connected", g)
            return
        }
        if AttachHandoff.attach == nil { AttachHandoff.attach = connect(session: session, pid: row.pid, g, environment: environment) }
    }
}

/// 861 — the attach client's side: what its first attach request carries, and how Ctrl-] r / the panel's r restart a
/// session on this Mac into the terminal's app. Set before `AttachClient.run`; nil: nothing of the handoff.
enum AttachHandoff {
    nonisolated(unsafe) static var attach: TerminalHandoff?
    nonisolated(unsafe) static var restart: (() -> TerminalHandoff?)?
    nonisolated(unsafe) static var afterRestart: (() -> Void)?

    /// A restart request with this terminal's handoff (and its version); the request as it was when there is none.
    static func restartRequest(_ r: HostRequest) -> HostRequest {
        guard r.op == .sessionRestart, MacPlace.isPlace(r.name ?? ""), let make = restart, let h = make() else { return r }
        var out = r
        out.terminalHandoff = h
        out.v = max(out.v, HostProtocol.handoffVersion)
        return out
    }

    /// Send a restart through `send`; an older daemon's "version" is retried without the handoff. After a restart that
    /// carried one, the new program is connected.
    static func sendRestart(_ r: HostRequest, _ send: (HostRequest) throws -> HostMessage) throws -> HostMessage {
        let withHandoff = restartRequest(r)
        var m = try send(withHandoff)
        if m.ok != true, m.error?.code == .version, withHandoff.terminalHandoff != nil { m = try send(r) }
        else if m.ok == true, withHandoff.terminalHandoff != nil { afterRestart?() }
        return m
    }
}
