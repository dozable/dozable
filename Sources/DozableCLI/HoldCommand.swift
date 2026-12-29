import ArgumentParser
import DozableHost
import DozableKit
import Foundation

/// 828: `doz hold` — a program held in a session on this Mac, in a folder; the same command brings you back to it.
/// What it decides is `HoldDecision` / `HoldNaming` / `HoldCommand` (DozableHost, pure); starting is `doz run @mac`'s own
/// open (`Run.open`), attaching `doz attach @mac`'s (`AttachClient.run`, the not-running panel kept).
struct Hold: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hold a program in a Dozable session in this folder (or --in DIR): it keeps running when your terminal closes, and the same command brings you back to it.",
        discussion: """
            doz hold runs your login shell; doz hold claude runs Claude Code (doz hold claude -- --model opus adds its \
            words); doz hold agy runs Antigravity with its permissions bypassed and its own terminal sandbox off (marked), full screen (agent.agy_full_screen) \
            (doz hold agy -- --settings JSON adds your keys to its one --settings); doz hold NAME -- CMD runs any program; doz hold -- CMD runs one in the folder's own session. The \
            session is named after the folder (my-app, my-app-claude; --session S names it outright) and runs on this Mac \
            with no isolation unless --fenced or the setting hold.fence says so. Run the same command again — from this \
            terminal or another — and you are back in it: a running one is attached (a different command given now is \
            not used; it says what runs), one whose program ended shows why and offers r to restart it. A session of that \
            name in another folder makes it <parent>-<folder>; doz hold never joins a session it did not start (doz \
            attach @mac NAME reaches those). Ctrl-] opens the menu; Ctrl-] twice detaches and the program keeps running. \
            --list shows this folder's sessions. --restart-connected, from a terminal that hands off (an app's terminal), \
            restarts a session that started without that handoff into it (the same conversation) and attaches — what \
            Ctrl-] r does. --restart-built-in restarts a session that runs the program without the built-in's own flags \
            (a plain agy, started as doz hold agy -- agy) with them, its conversation continued, and attaches; doz hold \
            agy says when a session lacks them.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "A program doz hold knows (claude, codex, agy), or a name of your own for the command after --.") var name: String?
    @Option(name: [.customLong("in"), .customLong("folder")], help: "The folder it works in (default: the one you are in).") var folder: String?
    @Option(name: .long, help: "The session's name, outright (default: the folder's, with -NAME).") var session: String?
    @Flag(name: .long, help: "Run it fenced: held to its folder, its own temp and caches, your Keychain, secrets and other folders closed (setting hold.fence).") var fenced = false
    @Flag(name: .long, help: "Run it with no isolation at all (the default; setting hold.fence).") var unfenced = false
    // 928: what a fenced agy needs that a fence closes by default (`doz run @mac`'s flags, the same words).
    @Flag(name: .long, help: "Fenced: open your Keychain to it (a fenced agy's sign-in is there; also your saved logins).") var keychain = false
    @Flag(name: .customLong("any-local-port"), help: "Fenced: it may listen on and connect to any port of this Mac's loopback but Dozable's own (a fenced agy's language server needs one) — other programs' local services become reachable to it.") var anyLocalPort = false
    @Option(name: .customLong("permissions"), parsing: .unconditionalSingleValue,
            help: "Fenced: what it may reach through Dozable's proxy — standard/locked/open, PERMISSION, site:HOST (as doz run @mac --permissions; default the setting mac.permissions).")
    var permissions: [String] = []
    @Flag(name: [.short, .customLong("detach")], help: "Start it (or say that it runs) and return; do not attach.") var detach = false
    @Flag(name: .long, help: "Watch only (read-only): nothing you type reaches the program. Ctrl-] c takes control.") var watch = false
    @Flag(name: .long, help: "Keep it running: Dozable restarts its program when it exits or dies, never when it is quiet.") var keep = false
    @Flag(name: .long, help: "List this folder's sessions: name, state, who made it and what it runs.") var list = false
    @Flag(name: .long, help: "From a terminal that hands off: restart a session that started without this terminal's handoff into it (its conversation continues), then attach — what Ctrl-] r does.") var restartConnected = false
    @Flag(name: .long, help: "Restart this folder's session of a program doz hold knows (agy) with the built-in's own flags it lacks (agy: its permissions bypassed, marked, and its own terminal sandbox off) — its conversation continues — then attach.") var restartBuiltIn = false
    @Flag(inversion: .prefixedNo, help: "Keep the bottom row of the terminal for the frame (the session, the mode, the menu's key) — overrides ui.terminal_frame for this attach.") var frame: Bool?
    @Option(name: .long, help: "The key that detaches: ctrl-] (default), ctrl-<letter>, or none.") var detachKey = "ctrl-]"
    @Argument(parsing: .postTerminator, help: "The program and its arguments, after -- (after a known NAME: words added to its command).") var command: [String] = []

    func validate() throws {
        if fenced && unfenced { throw ValidationError("--fenced and --unfenced contradict each other — pick one") }
        if (keychain || anyLocalPort || !permissions.isEmpty) && unfenced {
            throw ValidationError("--keychain, --any-local-port and --permissions are a fenced session's — an unfenced one has your Keychain and network as they are")
        }
        if restartConnected && fenced {
            throw ValidationError("--restart-connected and --fenced contradict each other — a fenced session never takes a terminal's handoff")
        }
        if list, name != nil || !command.isEmpty || session != nil || detach || watch || keep || fenced || unfenced || frame != nil || restartConnected || restartBuiltIn
            || keychain || anyLocalPort || !permissions.isEmpty {
            throw ValidationError("--list takes only --in DIR: doz hold --list")
        }
        // 928: one restart at a time — the built-in's flags, or this terminal's handoff.
        if restartBuiltIn && restartConnected {
            throw ValidationError("--restart-built-in and --restart-connected are two restarts — run one, then the other")
        }
        if restartBuiltIn, name.flatMap(HoldConfigs.lookup) == nil {
            throw ValidationError("--restart-built-in is for a program doz hold knows (\(HoldConfigs.names.joined(separator: ", "))): doz hold agy --restart-built-in")
        }
    }

    /// Whether a NEW session hold starts is fenced: the flag, else `hold.fence` (its environment variable, the file), else
    /// off. A session it joins keeps its own mode.
    static func fencedHold(fenced: Bool, unfenced: Bool, settings: DozableSettings) -> Bool {
        if fenced { return true }
        if unfenced { return false }
        return settings.string(SettingKey.holdFence) == "on"
    }

    func run() async throws {
        let key = try parseDetachKey(detachKey)
        let dir = HoldNaming.canonical(folder ?? FileManager.default.currentDirectoryPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
            throw fail(HostError(.invalid, "--in \(DisplayPath.tilde(dir)): not a folder on this Mac"), g)
        }
        let rows = try decode(try await query(HostRequest(.sessions, name: MacPlace.name), g), [SessionRow].self, g)
        let facts = rows.map(HoldSessionFact.init)
        if list { return printList(facts, dir) }
        // A known program's other name (antigravity, google/antigravity) is its first one (agy): one session per program.
        let name = self.name.map { HoldConfigs.lookup($0)?.name ?? $0 }

        // What runs is needed only to START one: `doz hold web` comes back to my-app-web with no `-- CMD`.
        var asked: HoldDefault.Resolved?
        var cannotStart: Error?
        do { asked = try HoldCommand.resolve(name: name, extra: command, folder: dir) } catch { cannotStart = error }
        let primary: String
        let fallback: String?
        do {
            if let s = session {
                try MacPlace.validateSessionName(s)
                primary = s
                fallback = nil
            } else {
                if let n = name { try MacPlace.validateSessionName(n) }
                primary = try HoldNaming.folderName(dir, suffix: name)
                fallback = HoldNaming.parentName(dir, suffix: name)
            }
        } catch {
            throw fail(HostError.from(error), g)
        }
        let decision = HoldDecision.decide(primary: primary, fallback: fallback, folder: dir, asked: asked?.argv, sessions: facts)
        switch decision {
        case .refuse(let why):
            throw fail(HostError(.conflict, why), g)
        case .attach(let s, let running):
            // 928: a built-in's session without its own flags: one line naming --restart-built-in (or, given, the restart).
            let fact = facts.first { $0.name == s }
            let builtIn = fact.map { HoldBuiltIn.line(asked: restartBuiltIn, name: name, fact: $0) } ?? .none
            if case .offer(let line) = builtIn, !g.json {
                Out.stderr("[doz] \(line)\n")
            } else if let running, !g.json, !restartBuiltIn {
                Out.stderr("[doz] session \(s) runs \(running.joined(separator: " ")) — not the command given now; attaching to it\n")
            }
            if restartBuiltIn {
                let done = try restartWithBuiltIn(s, builtIn)
                if detach || g.json {
                    answer(HoldAnswer(session: s, folder: dir, state: "running", created: false, command: done.command ?? fact?.argv ?? [], source: nil,
                                      restarted: done.restarted, note: done.note),
                           line: "session \(s) is running on this Mac — doz hold\(name.map { " \($0)" } ?? "") here attaches to it")
                    return
                }
                attach(s, key)
            }
            let restart = restartConnected ? try restartIntoThisTerminal(s, rows.first { $0.name == s }, dir) : nil
            if detach || g.json {
                answer(HoldAnswer(session: s, folder: dir, state: "running", created: false, command: running ?? asked?.argv ?? [], source: nil,
                                  restarted: restart?.restarted, note: restart?.note),
                       line: "session \(s) is running on this Mac — doz hold\(name.map { " \($0)" } ?? "") here attaches to it")
                return
            }
            attach(s, key)
        case .panel(let s):
            let fact = facts.first { $0.name == s }
            // 928: the same for one that is not running: said (the panel's r restarts it as it was), or restarted with them.
            let builtIn = fact.map { HoldBuiltIn.line(asked: restartBuiltIn, name: name, fact: $0) } ?? .none
            if case .offer(let line) = builtIn, !g.json { Out.stderr("[doz] \(line)\n") }
            if restartBuiltIn {
                let done = try restartWithBuiltIn(s, builtIn)
                if detach || g.json {
                    let running = done.restarted
                    answer(HoldAnswer(session: s, folder: dir, state: running ? "running" : (fact?.gone == true ? "gone" : "ended"), created: false,
                                      command: done.command ?? fact?.argv ?? [], source: nil, exitCode: running ? nil : fact?.exitCode,
                                      restarted: done.restarted, note: done.note),
                           line: running ? "session \(s) restarted on this Mac with doz hold\(name.map { " \($0)" } ?? "")'s own flags — doz hold\(name.map { " \($0)" } ?? "") here attaches to it"
                                         : "session \(s) on this Mac is not running (\(fact?.state ?? "ended")) — doz hold\(name.map { " \($0)" } ?? "") here shows it, and r restarts it")
                    return
                }
                attach(s, key)
            }
            let restart = restartConnected ? try restartIntoThisTerminal(s, rows.first { $0.name == s }, dir) : nil
            if restart?.restarted == true {
                if detach || g.json {
                    answer(HoldAnswer(session: s, folder: dir, state: "running", created: false, command: fact?.argv ?? [], source: nil,
                                      restarted: true, note: restart?.note),
                           line: "session \(s) restarted on this Mac, connected to this terminal's app — doz hold\(name.map { " \($0)" } ?? "") here attaches to it")
                    return
                }
                attach(s, key)
            }
            if detach || g.json {
                answer(HoldAnswer(session: s, folder: dir, state: fact?.gone == true ? "gone" : "ended", created: false,
                                  command: fact?.argv ?? asked?.argv ?? [], source: nil, exitCode: fact?.exitCode,
                                  restarted: restart?.restarted, note: restart?.note),
                       line: "session \(s) on this Mac is not running (\(fact?.state ?? "ended")) — doz hold\(name.map { " \($0)" } ?? "") here shows it, and r restarts it")
                return
            }
            attach(s, key)
        case .start(let s):
            guard let asked else { throw fail(HostError.from(cannotStart ?? HostError(.invalid, "nothing to run")), g) }
            let settings = DozableSettings.load()
            let fence = Self.fencedHold(fenced: fenced, unfenced: unfenced, settings: settings)
            if !fence, !g.quiet, !g.json { Out.stderr("[doz] \(MacPlace.noIsolationLine)\n") }
            var r = HostRequest(.openSession, name: MacPlace.name)
            r.start = true
            r.session = s
            // Claude Code labelled with the session's name (else it makes one up from the folder): what its own list,
            // Remote Control and the chat server's inbox lookup show.
            r.argv = AgentLaunch.namedArgv(asked.argv, session: s)
            r.folder = dir                                  // always the folder: an unfenced one never runs in your home
            if !fence, keychain || anyLocalPort || !permissions.isEmpty {
                throw fail(HostError(.invalid, "--keychain, --any-local-port and --permissions are for a fenced session — doz hold\(name.map { " \($0)" } ?? "") --fenced …"), g)
            }
            if fence {
                let words = PermissionPolicy.splitWords(permissions)
                r.macFence = MacFenceRequest(keychain: keychain || settings.string(SettingKey.macKeychain) == "on" ? true : nil, read: nil, write: nil,
                                             permissions: words.isEmpty ? [settings.string(SettingKey.macPermissions) ?? "standard"] : words, localPorts: nil)
                r.macFence?.anyLocalPort = anyLocalPort ? true : nil
            }
            if keep { r.keep = true }
            r.hold = MacHeld(source: asked.source)
            r.v = HostProtocol.holdVersion                  // ≥ fencedVersion and keepVersion: an older daemon refuses it whole
            // 861: started from a terminal that hands off (an app's terminal, say): what its app hands over goes with it.
            if let h = HoldHandoff.prepare(session: s, argv: asked.argv, folder: dir, fenced: fence, g) {
                r.terminalHandoff = h
                r.v = HostProtocol.handoffVersion
            }
            let size = terminalSize()
            r.cols = size.cols
            r.rows = size.rows
            let opened = try Run.open(r, onMac: true, fence: fence, keep: keep, g)
            if !g.quiet, !g.json {
                Out.stderr("[doz] holding \(asked.argv.joined(separator: " ")) (\(asked.source)) in session \(opened.session), \(DisplayPath.tilde(dir))"
                           + "\(fence ? ", fenced" : "") — doz hold\(name.map { " \($0)" } ?? "") here comes back to it\n")
            }
            // 861: the app told which program it is — the program can reach it from now on.
            if opened.created, opened.handoff != nil {
                if let h = HoldHandoff.connect(session: opened.session, pid: opened.pid, g, quietOK: true) {
                    if !g.quiet { HoldHandoff.say("connected to \(h.label)", g) }
                    AttachHandoff.attach = h
                }
            }
            if detach || g.json {
                answer(HoldAnswer(session: opened.session, folder: dir, state: "running", created: opened.created, command: asked.argv,
                                  source: asked.source, fenced: fence),
                       line: "session \(opened.session) \(opened.created ? "started" : "is already running") on this Mac — doz hold\(name.map { " \($0)" } ?? "") here attaches to it")
                return
            }
            attach(opened.session, key)
        }
    }

    /// 916: `--restart-connected` on a session that exists — restarted with this terminal's handoff when
    /// `HoldHandoff.restartConnectedPlan` says so (what Ctrl-] r sends: `session-restart` carrying it), else one line why not.
    /// A daemon's refusal is the command's error. After a restart, the attach that follows connects it (`beforeAttach`); with
    /// -d or --json it is connected here.
    func restartIntoThisTerminal(_ s: String, _ row: SessionRow?, _ dir: String) throws -> (restarted: Bool, note: String?) {
        let env = ProcessInfo.processInfo.environment
        let handsOff = HoldHandoff.on() && TerminalHandoffRunner.executable(env).path != nil
        switch HoldHandoff.restartConnectedPlan(row: row, handsOff: handsOff) {
        case .attachOnly(let why):
            HoldHandoff.say("not restarted: \(why)", g)
            return (false, why)
        case .restart:
            guard let row, let argv = row.argv,
                  let h = HoldHandoff.prepare(session: s, argv: argv, folder: row.folder ?? dir, fenced: false, g, environment: env) else {
                return (false, "this terminal's app gave no handoff")    // prepare said why
            }
            var r = HostRequest(.sessionRestart, name: MacPlace.name)
            r.session = s
            r.terminalHandoff = h
            r.v = HostProtocol.handoffVersion
            let size = terminalSize()
            r.cols = size.cols
            r.rows = size.rows
            let done = try decode(try call(r, g), SessionRestarted.self, g)
            if let n = done.notice { HoldHandoff.say(n, g) }
            HoldHandoff.say("restarted session \(s) connected to this terminal's app" + (done.resumed ? " — its conversation continues" : ""), g)
            if detach || g.json {
                let again = try? decode(try call(HostRequest(.sessions, name: MacPlace.name), g), [SessionRow].self, g)
                if let now = again?.first(where: { $0.name == s }), !now.ended {
                    HoldHandoff.connect(session: s, pid: now.pid, g, quietOK: true, environment: env)
                }
            }
            return (true, nil)
        }
    }

    /// 928: `--restart-built-in` on hold's own session here — `HoldBuiltIn.line` decided (refused: the command's error;
    /// nothing to add: said, nothing restarted); else `session-restart` with `builtIn` (the daemon checks it all again, and
    /// an older one refuses it: "version"). One line said; the command it runs now when it restarted.
    func restartWithBuiltIn(_ s: String, _ line: HoldBuiltIn.Line) throws -> (restarted: Bool, note: String?, command: [String]?) {
        switch line {
        case .none, .offer:
            return (false, nil, nil)
        case .refuse(let why):
            throw fail(HostError(.invalid, why), g)
        case .nothingToAdd(let why):
            HoldHandoff.say(why, g)
            return (false, why, nil)
        case .restart(let argv, _):
            var r = HostRequest(.sessionRestart, name: MacPlace.name)
            r.session = s
            r.builtIn = true
            r.v = HostProtocol.builtInVersion
            let size = terminalSize()
            r.cols = size.cols
            r.rows = size.rows
            let done = try decode(try call(r, g), SessionRestarted.self, g)
            if done.unchanged == true {
                let why = done.notice ?? "session \(s) already runs with the built-in's own flags — nothing restarted"
                HoldHandoff.say(why, g)
                return (false, why, nil)
            }
            if let n = done.notice { HoldHandoff.say(n, g) }
            HoldHandoff.say("restarted session \(s) with the built-in's own flags" + (done.resumed ? " — its conversation continues" : ""), g)
            return (true, done.notice, argv)
        }
    }

    func attach(_ s: String, _ key: UInt8?) -> Never {
        HoldHandoff.beforeAttach(session: s, store: g.dozableStore, g)     // 861
        g.useScreenColours()
        // `doz attach @mac S`: a terminal that stays — a program that is not running shows the panel (r restarts it).
        AttachClient.run(store: g.dozableStore, sandbox: MacPlace.name, session: s, wake: true, detachKey: key, quiet: g.quiet, stay: true,
                         frame: frame, watch: watch)
    }

    func answer(_ a: HoldAnswer, line: String) {
        if g.json { Out.json(a) } else { Out.stdout(line + "\n") }
    }

    func printList(_ facts: [HoldSessionFact], _ dir: String) {
        let here = facts.filter { $0.folder.map(HoldNaming.canonical) == dir }
        if g.json {
            Out.json(here.map { HoldListRow(session: $0.name, state: $0.state, owner: $0.owner, command: $0.argv ?? [], source: $0.hold?.source,
                                            startedWithHandoff: $0.startedWithHandoff) })
            return
        }
        if here.isEmpty {
            Out.stdout("no sessions in \(DisplayPath.tilde(dir)) — doz hold starts one\n")
            return
        }
        var t = [["SESSION", "STATE", "MADE BY", "COMMAND"]]
        for f in here {
            let by = f.hold.flatMap { $0.source.map { "hold (\($0))" } } ?? f.owner
            t.append([f.name, f.state, by, (f.argv ?? []).joined(separator: " ")])
        }
        Out.stdout(Out.table(t))
    }
}

/// 828: `doz unhold` — the held session `doz hold` (with the same words) would come back to: its program ended, and the
/// session forgotten. Only a session hold made, in this folder (the same decision, `HoldDecision`).
struct Unhold: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "End a session doz hold made in this folder (or --in DIR) and forget it: the program stops, and doz hold starts afresh next time.",
        discussion: """
            doz unhold ends the folder's own session (the one doz hold comes back to); doz unhold claude ends my-app-claude, \
            doz unhold web my-app-web. It asks first (--yes does not). A session doz hold did not make is never touched: \
            doz sessions end @mac NAME ends those. A conversation is carried back before the session is forgotten, as \
            doz sessions @mac --forget does.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The name given to doz hold (claude, web, …); none: the folder's own session.") var name: String?
    @Option(name: [.customLong("in"), .customLong("folder")], help: "The folder (default: the one you are in).") var folder: String?
    @Option(name: .long, help: "The session's name, outright.") var session: String?
    @Flag(name: [.short, .long], help: "Do not ask.") var yes = false

    func run() async throws {
        let dir = HoldNaming.canonical(folder ?? FileManager.default.currentDirectoryPath)
        let rows = try decode(try await query(HostRequest(.sessions, name: MacPlace.name), g), [SessionRow].self, g)
        let facts = rows.map(HoldSessionFact.init)
        let name = self.name.map { HoldConfigs.lookup($0)?.name ?? $0 }
        let primary: String
        let fallback: String?
        do {
            if let s = session { try MacPlace.validateSessionName(s); primary = s; fallback = nil }
            else {
                if let n = name { try MacPlace.validateSessionName(n) }
                primary = try HoldNaming.folderName(dir, suffix: name)
                fallback = HoldNaming.parentName(dir, suffix: name)
            }
        } catch { throw fail(HostError.from(error), g) }
        let target: String
        switch HoldDecision.decide(primary: primary, fallback: fallback, folder: dir, asked: nil, sessions: facts) {
        case .attach(let s, _), .panel(let s): target = s
        case .start:
            throw fail(HostError(.notFound, "no session doz hold\(name.map { " \($0)" } ?? "") made in \(DisplayPath.tilde(dir)) — doz hold --list shows this folder's"), g)
        case .refuse(let why):
            throw fail(HostError(.conflict, why.replacingOccurrences(of: "doz hold does not join it", with: "doz unhold does not end it")), g)
        }
        let fact = facts.first { $0.name == target }
        let what = (fact?.argv ?? []).joined(separator: " ")
        try confirm(fact?.running == true
                    ? "End and forget session \(target) (\(what))? Its program stops; what it is doing now is lost."
                    : "Forget session \(target) (\(what), not running)?", yes: yes || g.json, g)
        var ended: SessionEnded?
        if fact?.running == true {
            var r = HostRequest(.sessionEnd, name: MacPlace.name)
            r.session = target
            ended = try decode(try call(r, g), SessionEnded.self, g)
        }
        var f = HostRequest(.sessionForget, name: MacPlace.name)
        f.sessions = [target]
        let gone = try decode(try call(f, g), SessionsForgotten.self, g)
        if g.json { Out.json(UnholdAnswer(session: target, ended: ended != nil, forgotten: gone.forgotten.contains(target))); return }
        if ended != nil { Out.stdout("ended session \(target) on this Mac (\(SessionsEnd.howText(ended!.how)))\n") }
        if gone.forgotten.contains(target) { Out.stdout("forgot session \(target) — doz hold\(name.map { " \($0)" } ?? "") here starts afresh\n") }
        else { for k in gone.kept where k.name == target { Out.stdout("kept \(target): \(k.why)\n") } }
        for n in gone.notices ?? [] { Out.stdout("  \(n)\n") }
    }
}

/// `doz unhold --json`.
struct UnholdAnswer: Codable, Equatable {
    var session: String
    var ended: Bool
    var forgotten: Bool
}

/// `doz hold -d --json` / `--json`.
struct HoldAnswer: Codable, Equatable {
    var session: String
    var folder: String
    /// running, ended or gone.
    var state: String
    /// It was started now.
    var created: Bool
    var command: [String]
    /// What decided the command (a start only).
    var source: String?
    var fenced: Bool? = nil
    var exitCode: Int32? = nil
    /// 916: --restart-connected restarted it with this terminal's handoff (false: it did not, `note` says why).
    var restarted: Bool? = nil
    var note: String? = nil
}

/// `doz hold --list --json`: one row per session in the folder.
struct HoldListRow: Codable, Equatable {
    var session: String
    var state: String
    /// hold, workspace W, or run.
    var owner: String
    var command: [String]
    var source: String?
    /// 916: the running program was started (or restarted) with a terminal's handoff (`sessions ls --json`'s field).
    var startedWithHandoff: Bool? = nil
}
