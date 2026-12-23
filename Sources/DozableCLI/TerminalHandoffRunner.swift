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
        // Its folder: one where others may write (and not sticky) lets them swap the program.
        let parent = (p as NSString).deletingLastPathComponent
        var pd = stat()
        guard lstat(parent, &pd) == 0, (pd.st_mode & S_IFMT) == S_IFDIR else { return "\(DisplayPath.tilde(parent)) is not a folder" }
        guard pd.st_uid == getuid() || pd.st_uid == 0 else { return "\(DisplayPath.tilde(parent)) is neither yours nor the system's" }
        guard (pd.st_mode & 0o022) == 0 || (pd.st_mode & S_ISVTX) != 0 else { return "others may write in \(DisplayPath.tilde(parent))" }
        return nil
    }

    enum Outcome: Equatable {
        case handoff(TerminalHandoff)
        case failed(String)
    }

    /// Run it with `args`; its output parsed and checked. It runs in a process group of its own: at the deadline the whole
    /// group is killed (what it started too), and output not read to its end by then is a failure, never half an answer.
    static func run(_ exe: String, _ args: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        var outP: [Int32] = [-1, -1], errP: [Int32] = [-1, -1]
        guard pipe(&outP) == 0 else { return .failed("it did not start (no pipe)") }
        guard pipe(&errP) == 0 else { close(outP[0]); close(outP[1]); return .failed("it did not start (no pipe)") }
        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fa, outP[1], 1)
        posix_spawn_file_actions_adddup2(&fa, errP[1], 2)
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Its own process group (killed whole), only stdin/stdout/stderr inherited.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        let argv = ([exe] + args).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &fa, &attr, argv, envp)
        close(outP[1]); close(errP[1])
        guard rc == 0 else { close(outP[0]); close(errP[0]); return .failed("it did not start (\(String(cString: strerror(rc))))") }
        var out = Data(), err = Data(), over = false
        var open: [Int32] = [outP[0], errP[0]]
        let deadline = Date().addingTimeInterval(timeout)
        var buf = [UInt8](repeating: 0, count: 16_384)
        while !open.isEmpty {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }
            var fds = open.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let n = poll(&fds, nfds_t(fds.count), Int32(min(left, 1) * 1000))
            if n < 0 { if errno == EINTR { continue } else { break } }
            for f in fds where f.revents != 0 {
                let got = read(f.fd, &buf, buf.count)
                if got <= 0 { close(f.fd); open.removeAll { $0 == f.fd }; continue }
                if f.fd == outP[0] {
                    if out.count + got > TerminalHandoff.maximumOutput { over = true } else { out.append(contentsOf: buf[0..<got]) }
                } else if err.count < 2048 { err.append(contentsOf: buf[0..<min(got, 2048 - err.count)]) }
            }
        }
        let timedOut = !open.isEmpty
        for fd in open { close(fd) }
        var status: Int32 = 0
        if timedOut {
            killpg(pid, SIGTERM)
            for _ in 0..<20 where waitpid(pid, &status, WNOHANG) == 0 { usleep(10_000) }
            killpg(pid, SIGKILL)
            _ = waitpid(pid, &status, 0)
            return .failed("it took longer than \(Int(timeout)) s")
        }
        // Its output ended: its exit, within the time left (a program that closed its output and lingers is killed). Seen
        // WITHOUT reaping it (WNOWAIT), so its group id is still its own when what it left in the group is killed.
        var info = siginfo_t()
        while true {
            info.si_pid = 0
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { break }
            if Date() >= deadline { killpg(pid, SIGKILL); _ = waitpid(pid, &status, 0); return .failed("it took longer than \(Int(timeout)) s") }
            usleep(10_000)
        }
        killpg(pid, SIGKILL)        // anything it left in its group
        _ = waitpid(pid, &status, 0)
        if over { return .failed("it printed more than \(TerminalHandoff.maximumOutput / 1024) KiB") }
        let exited = (status & 0x7f) == 0
        let code = (status >> 8) & 0xff
        guard exited, code == 0 else {
            let why = String(decoding: err, as: UTF8.self).split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            return .failed(why.isEmpty || TerminalHandoff.hasControl(why) ? "it exited \(exited ? code : 128 + (status & 0x7f))" : why)
        }
        do { return .handoff(try TerminalHandoff.parse(out)) } catch {
            return .failed((error as? HostError)?.message ?? "\(error)")
        }
    }

    /// Before a start: what the held program gets (`prepare`).
    static func prepare(_ exe: String, session: String, program: String, folder: String, args: [String],
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Outcome {
        run(exe, ["prepare", "--session", session, "--program", program, "--folder", folder, "--"] + args, environment: environment)
    }

    /// After a start, and at an attach: the app told which process it is (`connect`) — and, in its environment, how to
    /// attach to it again (`reattachEnvironment`), which an app that does not know the variables ignores.
    static func connect(_ exe: String, session: String, pid: Int, environment: [String: String] = ProcessInfo.processInfo.environment,
                        executable: String = StableExecutable.path()) -> Outcome {
        run(exe, ["connect", "--session", session, "--pid", String(pid)],
            environment: reattachEnvironment(environment, executable: executable))
    }

    /// The re-attach hint (`connect` only): `AGENT_HOST_REATTACH` = this doz's own absolute program (its stable path, so an
    /// upgrade keeps it), `AGENT_HOST_REATTACH_ENV` = the store and settings it runs with, one `NAME=VALUE` a line — only
    /// `DOZ_STORE` and `XDG_CONFIG_HOME`, only absolute paths. The app runs `<program> attach @mac <session>` itself (it
    /// builds the arguments); nothing else of doz's environment is handed on.
    static let reattachVariable = "AGENT_HOST_REATTACH"
    static let reattachEnvironmentVariable = "AGENT_HOST_REATTACH_ENV"
    static func reattachEnvironment(_ environment: [String: String], executable: String) -> [String: String] {
        var env = environment
        env[reattachVariable] = nil
        env[reattachEnvironmentVariable] = nil
        guard executable.hasPrefix("/"), !TerminalHandoff.hasControl(executable) else { return env }
        env[reattachVariable] = executable
        let lines = ["DOZ_STORE", "XDG_CONFIG_HOME"].compactMap { n -> String? in
            guard let v = environment[n], v.hasPrefix("/"), !TerminalHandoff.hasControl(v), v.utf8.count <= 1024 else { return nil }
            return n + "=" + v
        }
        if !lines.isEmpty { env[reattachEnvironmentVariable] = lines.joined(separator: "\n") }
        return env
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
    /// answer so the daemon rewrites the session's file. One that started without: connected only (915 — the app shows it),
    /// and told how to bring it in (Ctrl-] r).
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
        switch attachPlan(row) {
        case .connectOnly:
            // 915: the app is told which program it is (it shows the agent, and that it started without its handoff),
            // but the attach carries no answer: the session's record and file stay "without", so the next attach says so
            // again. Nothing reaches the running program.
            say("session \(session) started without this terminal's handoff — Ctrl-] r restarts it connected", g)
            connect(session: session, pid: row.pid, g, quietOK: true, environment: environment)
        case .connectAndCarry:
            if AttachHandoff.attach == nil { AttachHandoff.attach = connect(session: session, pid: row.pid, g, environment: environment) }
        }
    }

    /// 915: what an attach from a terminal that hands off does with a running unfenced session: one whose program started
    /// with a handoff is connected AND the answer carried (the daemon points its file at this terminal's app); one that
    /// started without is connected only.
    /// 916: what `doz hold --restart-connected` does with the session it found: restart it with this terminal's handoff —
    /// an agent's unfenced session whose running program started without one, or one not running — or attach only, saying
    /// why (this terminal hands nothing off, fenced, a program that takes none, already started with one).
    enum RestartConnectedPlan: Equatable { case restart, attachOnly(String) }
    static func restartConnectedPlan(row: SessionRow?, handsOff: Bool) -> RestartConnectedPlan {
        guard handsOff else { return .attachOnly("this terminal hands nothing off to an app") }
        guard let row else { return .attachOnly("the session is not listed") }
        if row.fenced == true { return .attachOnly("a fenced session never takes a terminal's handoff") }
        guard let argv = row.argv, TerminalHandoffRunner.handoffProgram(argv) != nil else {
            return .attachOnly("its program takes no terminal's handoff")
        }
        if !row.ended, row.startedWithHandoff ?? (row.handoff != nil) { return .attachOnly("it already started with a terminal's handoff") }
        return .restart
    }

    enum AttachPlan: Equatable { case connectOnly, connectAndCarry }
    static func attachPlan(_ row: SessionRow) -> AttachPlan {
        (row.startedWithHandoff ?? (row.handoff != nil)) ? .connectAndCarry : .connectOnly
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
