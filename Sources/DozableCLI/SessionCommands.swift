import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "List the sandboxes: phase, RAM held, disk, sessions, network.")
    @OptionGroup var g: GlobalOptions

    func run() async throws {
        let rows = try decode(try await query(HostRequest(.ls), g), [SandboxInfo].self, g)
        if g.json { Out.json(rows); return }
        // The sessions on this Mac: one line of their own, last — never mixed into the sandbox rows.
        let mac = await MacCLI.summaryLine(g.dozableStore)
        if rows.isEmpty { Out.stdout("no sandboxes — doz up NAME --image lab|claude-code|pi\n" + (mac.map { $0 + "\n" } ?? "")); return }
        defer { if let mac { Out.stdout(mac + "\n") } }
        var t = [["NAME", "IMAGE", "PHASE", "RAM", "DISK", "SESSIONS", "AGENT", "NETWORK", "ACCOUNT", "FOLDER"]]
        for r in rows {
            var phase = Out.phaseLabel(r.phase) + (r.busy ? "…" : "")
            if r.diedWithHost == true { phase += " (died with the daemon)" }
            if r.unresponsive == true { phase += " (unresponsive)" }       // 678 B7: its guest does not answer
            var net = r.network + ((r.deniedConnections ?? 0) > 0 ? " (\(r.deniedConnections!) denied)" : "")
            if let n = r.foreignCredentials, n > 0 { net += " · own key" + (n > 1 ? " ×\(n)" : "") }
            var account = r.account ?? "—"
            if let s = r.credentialState, s != "ok" { account += " (\(s))" }
            if r.credentialPolicy == "strict" { account += " · strict" }
            // 594 (D17): no folder is said, not left blank.
            let ws = r.folder.map { DisplayPath.tilde($0) } ?? "isolated"
            t.append([r.name, r.image, phase, Out.mib(r.ramHeldMiB), DozableImages.formatBytes(r.diskBytes),
                      r.sessions.map(String.init) ?? "—", r.agentStatus?.label ?? "—", net, account, ws])
        }
        Out.stdout(Out.table(t, rightAligned: [3, 4, 5]))
        // 594 W28: a sandbox whose system disk came from an image an older doz made.
        for r in rows { if let line = r.olderImageLine { Out.stdout("\(r.name): \(line)\n") } }
        // 679 B6: why a sandbox's Mac account reads as unreadable — the host's own session.
        if rows.contains(where: { $0.account == "mac" && $0.credentialState != nil && $0.credentialState != "ok" }) { sayHostKeychainNote(g) }
    }
}

struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Everything about a sandbox, as JSON (--prompt: the agent's environment prompt, as its next session gets it).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(name: .long, help: "Print the environment prompt the agent gets at its next session (the facts block; --json adds the doz skill).") var prompt = false

    func run() async throws {
        if prompt {
            let r = try decode(try await query(HostRequest(.agentPrompt, name: name), g), AgentPromptReport.self, g)
            if g.json { Out.json(r); return }
            Out.stdout(Self.render(r, name: name))
            if r.enabled, r.error != nil { throw ExitCode(DozableExit.failed) }
            return
        }
        let v = try await query(HostRequest(.inspect, name: name), g)
        Out.json(try decode(v, SandboxDetail.self, g))
    }

    static func render(_ r: AgentPromptReport, name: String) -> String {
        guard r.enabled else {
            return "the environment prompt is off (agent.prompt = false) — \(name)'s agent gets no facts block and no doz skill\n"
        }
        if let e = r.error {
            return "the environment prompt of \(name) does not render: \(e)\nits sessions do not start until it does (or: doz config set agent.prompt false)\n"
        }
        let how = r.agent == "pi" ? "pi's --append-system-prompt \(r.promptPath)"
            : r.agent == "codex" ? "Codex's developer instructions (-c developer_instructions — the launcher reads \(r.promptPath))"
            : "Claude Code's --append-system-prompt (the launcher reads \(r.promptPath))"
        return "the environment prompt of \(name) (\(r.layers.joined(separator: " + "))) — \(how), written at every session start:\n\n"
            + (r.text ?? "") + "\n\nand the doz skill, \(r.skillPath) (\((r.skill ?? "").split(separator: "\n").count) lines; --json has its text)\n"
    }
}

/// `doz sessions NAME` (the list — the default) and, since 0.30.0, `doz sessions end|restart NAME SESSION`.
struct Sessions: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "The sandbox's terminal sessions: list them (the default), end one, restart one, type into one, or read its screen.",
        subcommands: [SessionsList.self, SessionsEnd.self, SessionsRestart.self, SessionsSend.self, SessionsScreen.self, SessionsWait.self, SessionsWatch.self,
                      SessionsResume.self, SessionsFg.self, SessionsBridges.self, SessionsKeep.self, SessionsUnkeep.self, SessionsConsent.self, SessionsStatus.self, SessionsFindConversation.self, SessionsAnswer.self, SessionsRef.self],
        defaultSubcommand: SessionsList.self)
}

/// 791m: `doz sessions find-conversation @mac S` (or `--folder DIR`) — re-discovery: the Claude conversations of an agent's
/// folder, newest first, to resume one with `doz sessions restart @mac S --conversation ID`.
struct SessionsFindConversation: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "find-conversation",
        abstract: "The Claude conversations of an agent's folder on this Mac, newest first, each with its name and its first and last lines — to resume one with doz sessions restart @mac SESSION --conversation ID.",
        discussion: """
            For an agent whose conversation is lost (its folder moved, a reboot that lost its record). Claude Code's own files \
            are only read, never changed. --folder DIR looks in another folder too (where the agent's folder moved to), or \
            alone, with no session. A conversation another Claude holds now is marked: resuming it would make two Claudes \
            write one conversation.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "@mac") var name: String
    @Argument(help: "The agent's session (none: --folder alone).") var session: String?
    @Option(name: .long, help: "A folder whose conversations to list (as well as the session's).") var folder: String?
    @Option(name: .long, help: "At most this many (default 20).") var limit = 20

    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "an agent on this Mac: \(CommandName.current) sessions find-conversation @mac SESSION"), g) }
        var r = HostRequest(.sessionFindConversation, name: name)
        r.session = session
        r.folder = folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        var l = try AgentHealthRelay.findConversation(r, g) ?? decode(try call(r, g, autostart: false), ClaudeConversations.Listing.self, g)
        l.candidates = Array(l.candidates.prefix(max(1, limit)))
        if g.json { Out.json(l); return }
        if let n = l.notice { Out.stdout(n + "\n"); return }
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        for c in l.candidates {
            var head = "\(c.id)  \(f.string(from: c.modifiedAt))"
            if let n = c.name { head += "  “\(n)”" }
            if c.current == true { head += "  (its recorded conversation)" }
            if let p = c.heldBy { head += "  open in another Claude (pid \(p))" }
            Out.stdout(head + "\n    in \(DisplayPath.tilde(c.folder))\n")
            if let a = c.firstLine { Out.stdout("    first: \(a)\n") }
            if let z = c.lastLine { Out.stdout("    last:  \(z)\n") }
        }
        if let how = l.resume { Out.stdout("\nresume one: \(how)\n") }
    }
}

/// A fenced session on this Mac: its bridges, read or changed live.
struct SessionsBridges: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "bridges",
        abstract: "A fenced session on this Mac: what it may hand to you — open web pages, open documents of its folder, the clipboard (doz sessions bridges @mac SESSION).",
        discussion: """
            A fenced program cannot open anything on this Mac itself, so it asks through its terminal: a web page opens in your \
            browser, a document of its own folder in your app, a copy reaches your clipboard (never a read) — each one announced. \
            Each switch changes at once, for the next one; with none given, prints them. The settings mac.open_url, \
            mac.open_files and mac.clipboard (and doz run @mac --open-url / --open-files / --clipboard) decide a new session's.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Option(name: .customLong("open-url"), help: "on or off: it may open web pages in your browser.") var openURL: String?
    @Option(name: .customLong("open-files"), help: "on or off: it may open documents of its folder in your apps.") var openFiles: String?
    @Option(name: .long, help: "write or off: it may put text on your clipboard.") var clipboard: String?

    func validate() throws {
        for (flag, v, ok) in [("--open-url", openURL, ["on", "off"]), ("--open-files", openFiles, ["on", "off"]), ("--clipboard", clipboard, ["write", "off"])] {
            if let v, !ok.contains(v) { throw ValidationError("\(flag) \(v): \(ok.joined(separator: " or "))") }
        }
    }

    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "bridges are switched here for a fenced session on this Mac — a sandbox's are doz config set --sandbox NAME"), g) }
        var r = HostRequest(.sessionBridges, name: name)
        r.session = session
        if openURL != nil || openFiles != nil || clipboard != nil {
            var b = MacFenceRequest()
            b.openURL = openURL.map { $0 == "on" }
            b.openFiles = openFiles.map { $0 == "on" }
            b.clipboard = clipboard.map { $0 == "write" }
            r.macBridges = b
        }
        let got = try decode(try call(r, g), SessionBridges.self, g)
        if g.json { Out.json(got); return }
        let b = got.bridges
        Out.stdout("\(session) on this Mac: open URL \(b.openURL ? "on" : "off") · open files \(b.openFiles ? "on" : "off") · clipboard \(b.clipboard ? "write" : "off")"
                   + (got.changed == nil ? "" : " — from the next one") + "\n")
    }
}

/// A fenced session on this Mac stopped for a git config change: continue it.
struct SessionsResume: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "resume",
        abstract: "Continue a fenced session on this Mac that was stopped for a git config change (doz sessions resume @mac SESSION).",
        discussion: """
            A fenced session that changes a git config in a way a fenced program may not (a hook path, an fsmonitor, a pager, an \
            unknown key) is stopped at once, the change taken out and kept aside: doz sessions @mac --quarantine SESSION shows \
            it. Resuming continues every process of the session — refused while such a change is there again.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String

    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "only a session on this Mac is stopped this way — doz sessions resume @mac SESSION"), g) }
        var r = HostRequest(.sessionResume, name: name)
        r.session = session
        let got = try decode(try call(r, g), SessionResumed.self, g)
        if g.json { Out.json(got); return }
        Out.stdout("resumed session \(session) on this Mac (\(got.processes) process\(got.processes == 1 ? "" : "es"))\n")
    }
}

/// A program that suspended itself on Ctrl-Z and waits for a `fg` nothing here can give: continue it.
struct SessionsFg: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "fg",
        abstract: "Bring a session's program back after Ctrl-Z, as a shell's fg would (doz sessions fg PLACE SESSION).",
        discussion: """
            A program held by Dozable has no shell above it, so a program that suspends itself on Ctrl-Z (Claude Code: \
            "suspended. Run `fg` to bring it back") waits for an fg nobody can type. Dozable continues such a program by \
            itself a moment after your Ctrl-Z; this command does it at any time, for a program suspended or stopped \
            (SIGCONT to it). Nothing is typed into it. Attached, Ctrl-] z does the same. A fenced session stopped for a git \
            config change is not continued this way: doz sessions resume @mac SESSION. PLACE is @mac or a running sandbox.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "@mac or a sandbox") var name: String
    @Argument var session: String

    func run() async throws {
        var r = HostRequest(.sessionFg, name: name)
        r.session = session
        let got = try decode(try call(r, g), SessionContinued.self, g)
        if g.json { Out.json(got); return }
        Out.stdout("continued \(got.program)" + (got.pid.map { " (pid \($0))" } ?? "") + "\n")
    }
}

/// Wait until a session's program says it is idle, done, blocked or in error (its own OSC 7501 reports).
struct SessionsWait: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "wait",
        abstract: "Wait until a session's program reports a state: idle, done, blocked or error (what doz sessions shows as AGENT), or waits on you.",
        discussion: """
            doz sessions wait NAME SESSION --until idle,done,blocked,error --timeout 90 (has it stopped working?). \
            --until waiting or your-turn waits for what doz sessions shows as ATTENTION: settled, so a blocked report \
            that is gone in a moment (a sign-in check at start) never arrives. \
            --until takes a comma list, or is given again. Returns as soon as the program reports \
            one of them (now included), printing the state; exit 124 when --timeout seconds pass first (--json says \
            timedOut). Only programs that report their status (Claude Code, pi, Grok Build) ever arrive. The sandbox must be \
            running — a wait never wakes one; NAME may be @mac. A program that ends first: exit 2, unless its last report \
            matches. A sandbox named wait needs doz sessions ls wait. From a script (no terminal), doz sessions end and \
            restart need --yes.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Option(name: .long, parsing: .upToNextOption, help: "The state(s) to wait for — idle, working, done, blocked, error, waiting, your-turn — as a comma list (idle,done,blocked,error) or repeated.") var until: [String] = []
    @Option(name: .long, help: "Give up after this many seconds (exit 124). Default: none (a wait ends after a day at most).") var timeout: Int64 = 0

    func validate() throws {
        let words = until.flatMap { $0.split(separator: ",").map(String.init) }
        if words.isEmpty { throw ValidationError("--until which state? idle, done, blocked or error") }
        for w in words where ProgramStatus.State(rawValue: w) == nil && w != "waiting" && w != "your-turn" {
            throw ValidationError("--until \(w): one of \((ProgramStatus.State.allCases.map(\.rawValue) + ["waiting", "your-turn"]).joined(separator: ", "))")
        }
        if timeout < 0 { throw ValidationError("--timeout is a number of seconds") }
    }

    func run() async throws {
        var r = HostRequest(.sessionWait, name: name)
        r.session = session
        r.until = until.flatMap { $0.split(separator: ",").map(String.init) }
        r.timeoutSeconds = timeout
        let w = try decode(try call(r, g), SessionWaited.self, g)
        if g.json { Out.json(w) } else if w.timedOut {
            Out.stderr("doz: \(session) \(MacCLI.inPlace(name)) did not become \(r.until!.joined(separator: " or ")) within \(timeout) s"
                       + (w.state.map { " (it is \($0))" } ?? "") + "\n")
        } else {
            // 859: an attention word arrived — said as ATTENTION says it.
            let att = ["waiting", "your-turn"].contains(w.state ?? "") ? w.status?.attention?.words : nil
            Out.stdout("\(session) \(MacCLI.inPlace(name)): \(att ?? w.status?.label ?? w.state ?? "?")\n")
        }
        if w.timedOut { throw ExitCode(DozableExitCode.timedOut) }
    }
}

/// 678 B5: type into a session from a script.
struct SessionsSend: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "send",
        abstract: "Type into a session: text, then keys, then Enter — it returns once the session's holder has every byte.",
        discussion: """
            doz sessions send NAME SESSION --text 'make test' --enter. In this order: --text (or --text - to read it from \
            stdin), then each --keys KEY as given (\(SessionInput.keyNames.joined(separator: ", "))), then --enter. --paste \
            wraps the text in a bracketed paste (an editor or Claude Code takes it as pasted, not typed). At most 64 KiB. A \
            sleeping or hibernated sandbox is woken first (--no-wake refuses instead); one that is shut down has no sessions. \
            The answer means the bytes reached the program's input, not that it acted on them: --then-screen[=MS] waits MS \
            milliseconds (alone: 0.6 s) and prints the screen as it is then. A sandbox named send needs doz sessions ls send.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Option(name: .long, help: "Text to type (- reads it from stdin).") var text: String?
    @Option(name: .long, parsing: .upToNextOption, help: "Keys to press after the text, in order.") var keys: [String] = []
    @Flag(name: .long, help: "Press Enter last.") var enter = false
    @Flag(name: .long, help: "Send the text as a bracketed paste.") var paste = false
    @Flag(name: .long, help: "Fail instead of waking a sleeping sandbox.") var noWake = false
    @Option(name: .customLong("then-screen"), help: ArgumentHelp("Then wait this many milliseconds and print the session's screen (0.6 s when given as --then-screen alone).", valueName: "MS"))
    var thenScreen: Int?
    @Flag(name: .customLong("then-screen-default"), help: .hidden) var thenScreenDefault = false

    /// `--then-screen` alone means 600 ms (ArgumentParser has no optional value; DozableEntry rewrites the bare flag).
    static let defaultThenScreenMs = 600

    /// A bare `--then-screen` (last, or before another option) → `--then-screen-default`; `--then-screen MS` and
    /// `--then-screen=MS` stay. Only before `--`, and only in `sessions send`.
    static func normalized(_ args: [String]) -> [String] {
        guard let s = args.firstIndex(of: "sessions"), args.index(after: s) < args.endIndex, args[args.index(after: s)] == "send" else { return args }
        var out = args
        for i in out.indices where out[i] == "--then-screen" {
            if out[..<i].contains("--") { break }
            let next = i + 1 < out.count ? out[i + 1] : nil
            if next == nil || next!.hasPrefix("-") || Int(next!) == nil { out[i] = "--then-screen-default" }
        }
        return out
    }

    func validate() throws {
        if let t = thenScreen, t < 0 || t > 60_000 { throw ValidationError("--then-screen is 0 to 60000 milliseconds") }
    }

    func run() async throws {
        var input = text
        if text == "-" {
            let d = FileHandle.standardInput.readDataToEndOfFile()
            guard d.count <= SessionInput.maximumBytes else { throw fail(HostError(.usage, "at most 64 KiB in one send"), g) }
            input = String(decoding: d, as: UTF8.self)
        }
        let bytes: Data, pieces: [Data]
        do {
            bytes = try SessionInput.bytes(text: input, keys: keys, enter: enter, paste: paste)
            pieces = try SessionInput.pieces(text: input, keys: keys, enter: enter, paste: paste)
        } catch let e as SessionInput.InputError {
            throw fail(HostError(.usage, e.message), g)
        }
        var r = HostRequest(.sessionSend, name: name)
        r.session = session
        r.input = bytes
        r.inputPieces = pieces              // the text, each key and Enter written apart (a TUI reads the Enter alone)
        r.wake = !noWake
        let sent = try decode(try call(r, g), SessionSent.self, g)
        let wait = thenScreen ?? (thenScreenDefault ? Self.defaultThenScreenMs : nil)
        var screen: SessionLive?
        if let wait {
            try? await Task.sleep(for: .milliseconds(wait))
            var q = HostRequest(.sessionLive, name: name)
            q.session = session
            screen = try decode(try call(q, g), SessionLive.self, g)
        }
        if g.json {
            var j = try JSONValue(encoding: sent)
            if let screen, case .object(var o) = j { o["screen"] = try JSONValue(encoding: screen); j = .object(o) }
            Out.json(j)
            return
        }
        Out.stdout("sent \(sent.bytes) byte\(sent.bytes == 1 ? "" : "s") to \(session) \(MacCLI.inPlace(name))" + (sent.woke ? " (woken first)" : "") + "\n")
        if let screen { Out.stdout(screen.text.isEmpty ? "" : screen.text + "\n") }
    }
}

/// 678 B5: a session's screen now.
struct SessionsScreen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "screen",
        abstract: "A session's screen as it is now (its rows as text).",
        discussion: """
            While the sandbox runs: the screen now. Asleep or hibernated: its last saved screen, and stderr says so — \
            nothing is woken unless --wake. --json adds the cursor, the size, primary or alt, the session's status and, for \
            Claude Code, its prompt box (input: the text, and whether it is Claude's suggestion rather than typed). \
            Shut down: it has no sessions. A sandbox named screen needs doz sessions ls screen.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Flag(name: .long, help: "Wake a sleeping or hibernated sandbox first and read the screen live.") var wake = false

    func run() async throws {
        var r = HostRequest(.sessionLive, name: name)
        r.session = session
        r.wake = wake ? true : nil
        // Looking never starts the host — unless --wake asks for it.
        let s = try decode(wake ? try call(r, g) : try await query(r, g), SessionLive.self, g)
        // 818: a session on this Mac with no program: what its panel offers, as data (`panel`) — never the panel's drawing.
        if g.json {
            if let n = s.notRunning, case .object(var o) = try JSONValue(encoding: s) {
                o["panel"] = NotRunningPanel.agentPanel(n)
                Out.json(JSONValue.object(o))
            } else { Out.json(s) }
            return
        }
        if !s.live {
            let when = s.savedAt.map { " saved \(Out.ago($0))" } ?? ""
            Out.stderr(s.reason == "ended"
                ? "\(session) on this Mac ended (exit \(s.exitCode.map(String.init) ?? "?")) — this is its last screen, not live (doz sessions restart @mac \(session) starts it again)\n"
                : s.reason == "gone"
                ? "\(session) on this Mac is gone — this is its screen\(when), not live (doz sessions restart @mac \(session) starts it again)\n"
                : s.reason == "unresponsive"
                ? "\(name) does not answer — this is the screen\(when), not live\n"
                : "\(name) is not running — this is the screen\(when), not live (--wake wakes it)\n")
        }
        Out.stdout(s.text.isEmpty ? "" : s.text + "\n")
        if let n = s.notRunning { Out.stderr(NotRunningPanel.agentLine(n) + "\n") }
        // 816 (791.B14): the screen's text cannot show Claude's dimming — say which it is.
        if let i = s.input, !i.text.isEmpty {
            Out.stderr(i.suggested ? "its prompt box shows Claude's suggestion (dimmed), not text anyone typed\n"
                                   : "its prompt box holds text typed and not sent\n")
        }
    }
}

struct SessionsEnd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "end",
        abstract: "End a session's program: it is hung up (as when its terminal closes), then terminated, then killed if it must be. Its viewers see it end.",
        discussion: "A running sandbox only — this never wakes one. What the program was doing is lost.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Flag(name: [.short, .long], help: "Do not ask.") var yes = false
    func run() async throws {
        if !MacPlace.isPlace(name) { try await requireSandbox(name, g) }
        try confirm("End session \(session) \(MacCLI.inPlace(name))? Its program stops; what it is doing now is lost.", yes: yes || g.json, g)
        var r = HostRequest(.sessionEnd, name: name)
        r.session = session
        let relayed = MacPlace.isPlace(name) ? try AgentHealthRelay.act("end", session: session, g) : nil
        let e = try decode(try relayed ?? call(r, g), SessionEnded.self, g)
        if g.json { Out.json(e); return }
        Out.stdout(e.how == "not-running" ? "session \(session) \(MacCLI.inPlace(name)) was not running\n"
                   : "ended session \(session) \(MacCLI.inPlace(name)) (\(SessionsEnd.howText(e.how)))\n")
        if let n = e.notice { Out.stdout("\(n)\n") }
    }

    static func howText(_ how: String) -> String {
        switch how {
        case "hangup": "it hung up"
        case "terminate": "it did not hang up — terminated"
        case "kill": "it ignored hangup and terminate — killed"
        default: how
        }
    }
}

extension SessionsList {
    /// `--forget-ended` / `--forget S`: what would go and what stays (in-process, no daemon needed), asked once on the
    /// terminal (no terminal and no --yes: declined), then the daemon forgets them — each carried back first.
    func forgetSessions() async throws {
        var r = HostRequest(.sessionForget, name: name)
        r.session = forget
        r.forgetEnded = forgetEnded ? true : nil
        r.discardTranscripts = discardTranscripts ? true : nil
        r.dryRun = true
        let plan = try decode(try await query(r, g), SessionsForgotten.self, g)
        func say(_ f: SessionsForgotten, verb: String) {
            if f.forgotten.isEmpty { Out.stdout("nothing to forget on this Mac\n") } else {
                Out.stdout("\(verb) \(f.forgotten.count) session\(f.forgotten.count == 1 ? "" : "s"): \(f.forgotten.joined(separator: ", "))\n")
            }
            // A name that is not there was never "kept" — said as what it is.
            for k in f.kept { Out.stdout(k.why.hasPrefix("no such session") ? "  \(k.name): \(k.why)\n" : "  kept \(k.name): \(k.why)\n") }
            for n in f.notices ?? [] { Out.stdout("  \(n)\n") }
        }
        if dryRun || plan.forgotten.isEmpty {
            if g.json { Out.json(plan); return }
            say(plan, verb: "would forget")
            return
        }
        if !g.json { say(plan, verb: "to forget") }
        try confirm("Forget \(plan.forgotten.joined(separator: ", "))? A gone session can no longer be restarted; their conversations are carried back first"
                    + (discardTranscripts ? ", then discarded where a closed run's verified archive holds the same bytes" : ""), yes: yes, g)
        r.dryRun = nil
        r.sessions = plan.forgotten
        r.session = nil
        r.forgetEnded = nil
        let done = try decode(try call(r, g), SessionsForgotten.self, g)
        if g.json { Out.json(done); return }
        say(done, verb: "forgot")
    }
}

struct SessionsRestart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "restart",
        abstract: "Restart a session: end its program and start the same one again, in the same folder. An agent's session continues its conversation — each Claude Code session its own; Codex's and pi's own session the folder's newest — only the turn in progress is lost.",
        discussion: """
            A running sandbox only — this never wakes one. --fresh starts a new conversation instead. \
            Afterwards it attaches, as doz run does, when stdin and stdout are a terminal; from a script \
            (no terminal), with --json or with -d it restarts the session and returns. --attach attaches \
            even without a terminal.

            After an upgrade, doz sessions restart @mac --outdated restarts every session on this Mac that \
            still runs an older doz (doz sessions @mac says "on an older doz"), onto the doz running now, one \
            at a time — each continues its conversation, a kept one stays kept and a fenced one fenced. It never \
            restarts one that is working, asks a question or holds text you have not sent, nor a program that \
            reports no state (a shell): each is listed as skipped, with why. It shows what it would do and asks \
            once; --dry-run only shows it, --yes does not ask, and naming sessions narrows it to them. It never \
            attaches. A restart already under way finishes even if this command is stopped.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument(help: "The session (with --outdated: only these, none for every one on an older doz).") var sessions: [String] = []
    @Flag(name: .long, help: "@mac: restart every session that runs an older doz than the running one (see below).") var outdated = false
    @Flag(name: .customLong("dry-run"), help: "With --outdated: say what would be restarted and skipped, with why; change nothing.") var dryRun = false
    @Flag(name: .long, help: "A new conversation instead of continuing the last one (agent sessions).") var fresh = false
    @Option(name: .long, help: "Resume this Claude conversation (an id doz sessions find-conversation lists) — an agent on this Mac.") var conversation: String?
    @Option(name: .long, help: "With --conversation: the agent's folder moved here — it starts from this folder (No fence only).") var folder: String?
    @Flag(name: [.short, .customLong("detach")], help: "Restart it and return; attach later.") var detach = false
    @Flag(name: .long, help: "Attach afterwards even when stdin or stdout is not a terminal.") var attach = false
    @Flag(name: [.short, .long], help: "Do not ask.") var yes = false
    @Option(name: .long, help: "The key that detaches: ctrl-] (default), ctrl-<letter>, or none.") var detachKey = "ctrl-]"
    func validate() throws {
        if attach && detach { throw ValidationError("--attach and -d/--detach contradict each other — pick one") }
        if attach && g.json { throw ValidationError("--attach and --json contradict each other — --json answers and returns") }
        if let why = Self.outdatedRefusal(name: name, sessions: sessions, outdated: outdated, dryRun: dryRun, fresh: fresh,
                                          conversation: conversation != nil, folder: folder != nil, attach: attach) {
            throw ValidationError(why)
        }
    }

    /// 942: what the arguments may not be (nil: they may) — exactly one session without --outdated; --outdated is this
    /// Mac's, never with a way to restart that changes what runs (a fresh conversation, another one, another folder) or an
    /// attach; --dry-run only with it.
    static func outdatedRefusal(name: String, sessions: [String], outdated: Bool, dryRun: Bool, fresh: Bool, conversation: Bool,
                                folder: Bool, attach: Bool) -> String? {
        guard outdated else {
            if dryRun { return "--dry-run goes with --outdated (doz sessions restart @mac --outdated --dry-run)" }
            if sessions.isEmpty { return "which session? doz sessions restart PLACE SESSION (or @mac --outdated for every one on an older doz)" }
            if sessions.count > 1 { return "one session at a time: doz sessions restart PLACE SESSION (or @mac --outdated \(sessions.joined(separator: " ")))" }
            return nil
        }
        guard MacPlace.isPlace(name) else { return "--outdated is for this Mac's sessions: doz sessions restart @mac --outdated" }
        let bad = [(fresh, "--fresh"), (conversation, "--conversation"), (folder, "--folder"), (attach, "--attach")].filter(\.0).map(\.1)
        if !bad.isEmpty {
            return "\(bad.joined(separator: ", ")) \(bad.count == 1 ? "does" : "do") not go with --outdated — it restarts each on its own conversation and never attaches"
        }
        return nil
    }

    /// Whether the restart attaches afterwards (610, issue 609.B2: a script's `doz sessions restart … --yes` attached and
    /// never returned). Only on a terminal — stdin AND stdout — unless asked for with --attach; never with -d or --json.
    static func attaches(detach: Bool, attach: Bool, json: Bool, stdinTTY: Bool, stdoutTTY: Bool) -> Bool {
        if detach || json { return false }
        return attach || (stdinTTY && stdoutTTY)
    }

    func run() async throws {
        let key = try parseDetachKey(detachKey)
        if outdated { try await restartOutdated(); return }
        let session = sessions[0]
        if !MacPlace.isPlace(name) { try await requireSandbox(name, g) }
        try confirm("Restart session \(session) \(MacCLI.inPlace(name))? Its program stops and starts again; what it is doing now is lost.", yes: yes || g.json, g)
        var r = HostRequest(.sessionRestart, name: name)
        r.session = session
        r.fresh = fresh ? true : nil
        if conversation != nil || folder != nil {
            guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "--conversation and --folder are for an agent on this Mac (@mac)"), g) }
            r.conversation = conversation
            r.folder = folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        }
        if let relayed = try AgentHealthRelay.restart(name, session, r, g) { if g.json { Out.json(relayed) } else { Out.stdout("restarted session \(session) \(MacCLI.inPlace(name)) (as your agent's token allows)\n") }; return }
        let size = startSize()
        r.cols = size.cols
        r.rows = size.rows
        let s = try decode(try call(r, g), SessionRestarted.self, g)
        if g.json { Out.json(s); return }
        if let n = s.notice { Out.stderr("[doz] \(n)\n") }
        // 942: a holder that was older than the running doz comes back on it.
        Out.stdout("restarted session \(session) \(MacCLI.inPlace(name))" + (s.holderVersion.map { " on doz \($0)" } ?? "")
                   + (s.resumed ? " — its conversation continues" : "") + "\n")
        guard Self.attaches(detach: detach, attach: attach, json: g.json,
                            stdinTTY: isatty(STDIN_FILENO) != 0, stdoutTTY: isatty(STDOUT_FILENO) != 0) else { return }
        AttachClient.run(store: g.dozableStore, sandbox: name, session: session, wake: false, detachKey: key, quiet: g.quiet, stay: true)
    }

    /// 942: `--outdated` — the plan first (in-process when no daemon runs: nothing is started to look), asked once, then the
    /// daemon restarts the sessions shown, judging each again right before. Yours: never relayed for an agent's token, never
    /// `--as` (an agent restarts one session at a time, under `agent.health`).
    func restartOutdated() async throws {
        let one = "\(CommandName.current) sessions restart @mac SESSION"
        if ActAs.value != nil || AgentHealthRelay.target() != nil {
            throw fail(HostError(.notPermitted, "restarting every session on an older doz at once is the owner's — an agent restarts one at a time: \(one) (it needs agent.health)"), g)
        }
        var r = HostRequest(.sessionsRestartOutdated, name: MacPlace.name)
        r.v = HostProtocol.outdatedVersion
        // Who asks, in-process too (the client adds it on the socket): the session it runs in is never restarted under it.
        r.actor = HostClient.actor
        r.outdatedRestart = OutdatedRestartRequest(sessions: sessions.isEmpty ? nil : sessions, dryRun: true)
        let plan = try decode(try await query(r, g), SessionsRestartedOutdated.self, g)
        if dryRun || plan.restart.isEmpty {
            if g.json { Out.json(plan); return }
            Self.say(plan)
            return
        }
        if !g.json { Self.say(plan) }
        try confirm(OutdatedRestart.question(plan.restart), yes: yes || g.json, g)
        r.outdatedRestart = OutdatedRestartRequest(sessions: plan.restart, dryRun: nil)
        // The run is the daemon's from here: stopping this command does not stop it.
        if !g.quiet {
            Out.stderr("restarting \(plan.restart.joined(separator: ", ")) onto doz \(plan.current), one at a time — each looked at again first "
                       + "(it goes on if you stop this command)\n")
        }
        var done = try decode(try call(r, g), SessionsRestartedOutdated.self, g)
        // The plan's skips are said again with what was done (the act names only the sessions it restarts).
        let again = Set(done.skipped.map(\.session))
        done.skipped = plan.skipped.filter { !again.contains($0.session) } + done.skipped
        if g.json { Out.json(done) } else { Self.say(done) }
        if !done.failed.isEmpty { throw ExitCode(DozableExit.failed) }
    }

    /// The plan or what was done, in words.
    static func say(_ p: SessionsRestartedOutdated) {
        func from(_ v: String?) -> String { v.map { " (doz \($0))" } ?? "" }
        if p.dryRun {
            if p.restart.isEmpty && p.skipped.isEmpty {
                Out.stdout("nothing on this Mac runs an older doz than \(p.current)\n")
                return
            }
            Out.stdout(p.restart.isEmpty ? "nothing to restart onto doz \(p.current) now\n"
                       : "\(p.restart.count == 1 ? "would restart 1 session" : "would restart \(p.restart.count) sessions") onto doz \(p.current): \(p.restart.joined(separator: ", "))\n")
        }
        for s in p.restarted {
            Out.stdout("restarted \(s.session)\(from(s.from)) onto doz \(p.current)" + (s.resumed ? " — its conversation continues" : "") + "\n")
            if let n = s.notice { Out.stderr("[doz] \(s.session): \(n)\n") }
        }
        for s in p.skipped { Out.stdout("  skipped \(s.session)\(from(s.from)): \(s.why)\n") }
        for f in p.failed { Out.stdout("  not restarted \(f.session): \(f.error)\n") }
    }
}

struct SessionsList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls",
        abstract: "The sandbox's terminal sessions (they survive pause, sleep and hibernate).",
        discussion: """
            While the sandbox is paused, asleep or hibernated, its sessions are listed from their saved screens \
            (saved when it pauses, sleeps or hibernates, and every daemon.screen_capture_minutes while it runs) — \
            nothing is woken. A shut-down sandbox has no sessions (Start boots it fresh). --screen SESSION \
            prints that session's last saved screen as text; add --vt to write the terminal bytes instead (to \
            a file or a pipe — never to a terminal). With no NAME, every sandbox's sessions and this Mac's (@mac).
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "A sandbox, or @mac for this Mac's sessions (none: every sandbox's and this Mac's).") var name: String?
    @Option(name: .long, help: "Print this session's last saved screen (text).") var screen: String?
    @Flag(name: .long, help: "With --screen: write the saved VT bytes (redraw with `cat` in a terminal) — only to a file or a pipe.") var vt = false
    @Option(name: .long, help: "@mac: what was taken out of this fenced session's git configs (why it stopped).") var quarantine: String?
    @Option(name: .long, help: "@mac: what this session can do — one line per capability (its fence, Keychain, network, settings folder, bridges…).") var capabilities: String?
    @Option(name: .long, help: "@mac: this session's conversations — a fenced one's in Dozable's archive and carried back, an unfenced one's recorded ones.") var transcripts: String?
    @Option(name: .long, help: "With --transcripts: copy them, with a manifest, into this new or empty folder (no link followed, every file swept for tokens).") var export: String?
    @Option(name: .long, help: "@mac: forget this ended or gone session (its conversations carried back first; never a running one or a workspace's).") var forget: String?
    @Flag(name: .customLong("forget-ended"), help: "@mac: forget every ended or gone session — listed, then asked once.") var forgetEnded = false
    @Flag(name: .customLong("discard-transcripts"), help: "With --forget: also discard its conversations — each only while it is the same as the copy a closed run's verified archive holds (a finished workspace's session too: it starts fresh on wake).")
    var discardTranscripts = false
    @Flag(name: .customLong("dry-run"), help: "With --forget-ended or --forget: say what would be forgotten and kept; change nothing (no daemon needed).") var dryRun = false
    @Flag(name: [.short, .long], help: "With --forget-ended or --forget: do not ask.") var yes = false

    /// One place's sessions, in `doz sessions --json` with no NAME.
    struct PlaceSessions: Codable {
        var place: String
        var sessions: [SessionRow]
    }

    func run() async throws {
        guard let name else {
            if screen != nil || quarantine != nil || capabilities != nil || transcripts != nil || export != nil || forget != nil || forgetEnded
                || vt || discardTranscripts || dryRun || yes {
                throw fail(HostError(.usage, "name the sandbox, or @mac, for that: doz sessions NAME …"), g)
            }
            try await listEverywhere()
            return
        }
        try await run(name)
    }

    /// Every sandbox's sessions, then this Mac's — nothing woken, nothing started.
    func listEverywhere() async throws {
        var ls = HostRequest(.ls)
        ls.withSessions = false
        let boxes = try decode(try await query(ls, g), [SandboxInfo].self, g).map(\.name).sorted()
        var all: [PlaceSessions] = []
        for b in boxes + [MacPlace.name] {
            guard let rows = try? decode(try await query(HostRequest(.sessions, name: b), g), [SessionRow].self, g) else { continue }
            all.append(PlaceSessions(place: b, sessions: rows))
        }
        if g.json { Out.json(all); return }
        var t = [["PLACE", "SESSION", "STATE", "AGENT", "ATTENTION", "COMMAND"]]
        for p in all {
            for s in p.sessions {
                let state = s.saved == true ? "screen saved" : s.ended ? "ended (exit \(s.exitCode.map(String.init) ?? "?"))" : "running"
                t.append([p.place, s.name, state, s.status?.label ?? "—", AttentionColumn.words(s.status), s.command])
            }
        }
        Out.stdout(t.count == 1 ? "no sessions — doz run NAME -- CMD, or doz run @mac -d --session NAME --folder DIR -- CMD\n" : Out.table(t))
        // 942: this Mac's sessions on an older doz, said once.
        if let f = MacCLI.outdatedFooter(all.first { $0.place == MacPlace.name }?.sessions ?? []) { Out.stderr(f + "\n") }
    }

    func run(_ name: String) async throws {
        if let screen { try await printScreen(screen); return }
        if forget != nil || forgetEnded {
            guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "--forget and --forget-ended are for doz sessions @mac"), g) }
            try await forgetSessions()
            return
        }
        if dryRun || yes { throw fail(HostError(.usage, "--dry-run and --yes go with --forget-ended or --forget SESSION"), g) }
        if discardTranscripts { throw fail(HostError(.usage, "--discard-transcripts goes with --forget SESSION"), g) }
        if vt { throw fail(HostError(.usage, "--vt goes with --screen SESSION"), g) }
        if (capabilities != nil || transcripts != nil), !MacPlace.isPlace(name) {
            throw fail(HostError(.usage, "--capabilities and --transcripts are for doz sessions @mac"), g)
        }
        if export != nil, transcripts == nil { throw fail(HostError(.usage, "--export goes with --transcripts SESSION"), g) }
        if let c = capabilities {
            let rows = try decode(try await query(HostRequest(.sessions, name: name), g), [SessionRow].self, g)
            guard let row = rows.first(where: { $0.name == c }), let caps = row.capabilities else {
                throw fail(HostError(.notFound, "no session \(c) on this Mac opened by doz (doz sessions @mac)"), g)
            }
            if g.json { Out.json(caps); return }
            Out.stdout("\(c) on this Mac — what it can do (\(row.fenced == true ? "fenced" : "no isolation")):\n" + MacFence.capabilitiesText(caps))
            return
        }
        if let s = transcripts {
            var r = HostRequest(.sessionTranscripts, name: name)
            r.session = s
            let got = try decode(try await query(r, g), MacTranscripts.Listing.self, g)
            if let dir = export {
                // One copier for every session on this Mac: no link followed, only the session's own files, swept.
                let folder: ExportFolder
                let m: MacTranscriptExport.Manifest
                do {
                    folder = try ExportFolder(dir, store: g.dozableStore)
                    m = try MacTranscriptExport.export(got, into: folder, sweep: ExportSweep.forStore(g.dozableStore))
                } catch { throw fail(HostError.from(error), g) }
                if g.json { Out.json(m); return }
                Out.stdout("exported \(m.files.count) conversation file\(m.files.count == 1 ? "" : "s") of \(s) to \(DisplayPath.tilde(folder.path)) (manifest.json lists each, with its sha256)\n")
                for x in m.skipped ?? [] { Out.stdout("  not exported: \(x.name) — \(x.why)\n") }
                for n in m.notes ?? [] { Out.stdout("  \(n)\n") }
                for f in m.sweep.findings { Out.stdout("  " + f.sentence + "\n") }
                return
            }
            if g.json { Out.json(got); return }
            let own = got.conversations ?? []
            if got.items.isEmpty && own.isEmpty {
                Out.stdout("no conversations of \(s) are kept in Dozable's archive" + (got.carriedTo.map { " (they are copied to \(DisplayPath.tilde($0)) when it ends)" } ?? "") + "\n")
                for n in got.notes ?? [] { Out.stdout("  \(n)\n") }
                return
            }
            var t = [["ENDED", "CONVERSATION", "SIZE"]]
            for i in got.items { t.append([i.endedAt, i.name, "\(i.bytes / 1024) KiB"]) }
            for i in own { t.append([i.source == "carried" ? "carried back" : "recorded", i.name, "—"]) }
            Out.stdout(Out.table(t))
            for n in got.notes ?? [] { Out.stdout("  \(n)\n") }
            if let to = got.carriedTo { Out.stderr("also copied back to \(DisplayPath.tilde(to)); doz sessions @mac --transcripts \(s) --export DIR copies these\n") }
            return
        }
        if let q = quarantine {
            guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "--quarantine is for doz sessions @mac"), g) }
            var r = HostRequest(.sessionQuarantine, name: name)
            r.session = q
            let got = try decode(try await query(r, g), SessionQuarantine.self, g)
            if g.json { Out.json(got); return }
            if got.items.isEmpty { Out.stdout("nothing was taken out of \(q)'s git configs\n"); return }
            for i in got.items { Out.stdout("── \(i.name)\n\(i.text)\n") }
            return
        }
        let rows = try decode(try await query(HostRequest(.sessions, name: name), g), [SessionRow].self, g)
        if g.json { Out.json(rows); return }
        if MacPlace.isPlace(name) {
            let fencedRows = rows.filter { $0.fenced == true }.count
            Out.stdout(rows.isEmpty
                       ? (DozableSettings.load().string(SettingKey.macFence) == "off"
                          ? "this Mac — new sessions have no isolation (mac.fence is off)\n"
                          : "this Mac — new sessions are fenced (doz run @mac --unfenced for none)\n")
                       : fencedRows == rows.count ? "this Mac — fenced sessions, each held to its folder\n"
                       : fencedRows > 0 ? "this Mac — fenced sessions are held to their folders; the others have no isolation\n"
                       : "this Mac — no isolation (your files, Keychain and network)\n")
            for s in rows where s.fence?.stoppedForGit != nil {
                Out.stderr("\(s.name) is STOPPED: a git config change a fenced session may not make (\(s.fence!.stoppedForGit!)) — doz sessions @mac --quarantine \(s.name); doz sessions resume @mac \(s.name)\n")
            }
            Out.stdout(rows.isEmpty ? "no sessions on this Mac — doz run @mac -d --session NAME --folder DIR -- CMD\n" : MacCLI.table(rows))
            if let f = MacCLI.outdatedFooter(rows) { Out.stderr(f + "\n") }          // 942
            return
        }
        if rows.isEmpty {
            var ls = HostRequest(.ls)
            ls.withSessions = false
            let phase = (try? decode(try await query(ls, g), [SandboxInfo].self, g))?.first { $0.name == name }?.phase
            if phase == Phase.off.rawValue || phase == Phase.failed.rawValue {
                Out.stdout("no sessions — \(name) is \(phase == Phase.off.rawValue ? "shut down" : "failed") (doz start \(name) boots it fresh, with new sessions)\n")
            } else {
                Out.stdout("no sessions — doz run \(name) -- CMD, or doz up \(name)\n")
            }
            return
        }
        var t = [["SESSION", "PID", "SIZE", "CLIENTS", "STATE", "AGENT", "ATTENTION", "COMMAND"]]
        for s in rows {
            let state: String
            if s.saved == true {
                state = "screen saved" + (s.savedAt.map { " " + Out.ago($0) } ?? "")
            } else {
                state = s.ended ? "ended (exit \(s.exitCode.map(String.init) ?? "?"))" : "running"
            }
            t.append([s.name, s.pid.map(String.init) ?? "—", s.cols.map { "\($0)×\(s.rows ?? 0)" } ?? "—", "\(s.clients)", state,
                      s.status?.label ?? "—", AttentionColumn.words(s.status), s.command])
        }
        if rows.contains(where: { $0.saved == true }) {
            Out.stderr("\(name) is not running: its sessions as last saved (doz sessions \(name) --screen SESSION shows one)\n")
        }
        Out.stdout(Out.table(t))
    }

    /// S5: the last saved screen — text (inert) by default; the VT bytes only off a terminal.
    private func printScreen(_ session: String) async throws {
        var r = HostRequest(.sessionScreen, name: name)
        r.session = session
        let s = try decode(try await query(r, g), SessionScreen.self, g)
        if vt {
            guard isatty(STDOUT_FILENO) == 0 else {
                throw fail(HostError(.usage, "--vt writes the guest's terminal bytes: send them to a file or a pipe, not a terminal"), g)
            }
            FileHandle.standardOutput.write(s.vt)
            return
        }
        if g.json { Out.json(s); return }
        let size = s.cols.map { " · \($0)×\(s.rows ?? 0)" } ?? ""
        Out.stderr("\(name) · \(s.session) — saved \(Out.ago(s.savedAt)) (\(s.reason))\(size)\(s.truncated ? " · oldest scrollback dropped" : "")\n")
        Out.stdout(s.text.isEmpty ? "" : s.text + "\n")
    }
}

struct Attach: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Attach this terminal to a session (a paused or sleeping sandbox is woken). No name: choose one from a list.",
        discussion: "doz attach (or doz a) with no name opens the session picker: every session, on this Mac (@mac) and in each sandbox, in the Ctrl-] menu's order — waiting on you first (longest wait at the top), then your turn, then the rest — with where it runs and how long it has waited. The rows are numbered as in the Ctrl-] menu. ↑/↓ (or Ctrl-P/Ctrl-N) choose; Enter or 1-9 attaches in control, Shift-1-9 (the characters !@#$%^&*( on a US keyboard) watches, c always takes control and w always watches — the setting ui.picker_default watch (or --watch) swaps what Enter and 1-9 do. / opens a filter line at the bottom: what you type keeps the sessions whose name has it, Enter goes back to the keys on the narrowed list, Esc clears the filter; Esc with no filter, or Ctrl-C, leaves. Tab opens a box with the highlighted session's details (state, program, fence, folder, terminals attached, started, last activity); its keys stay the menu's, and Esc or Tab closes it. With no session at all it offers to start one with doz hold. Not on a terminal it prints the list and exits 64; --json prints it as a document. doz attach --waiting (doz a -w) attaches straight to the session that has waited on you longest, and when none waits says so and exits 2. Ctrl-] opens a one-line menu (d detach · n next · p prev · s sessions · a all · w watch or c control · Esc back); Ctrl-] twice detaches (the session keeps running). Its a opens this picker again: choosing a session attaches to it, and Esc comes back to the session you left, in the same mode. --watch attaches read-only; w and c in the menu switch between watching and control. With ui.terminal_frame on (or --frame) the bottom row of the terminal is Dozable's: the session, where it runs, the mode and the menu's key, and the program gets one row fewer. The terminal's title is ui.terminal_title while attached. Hibernating disconnects you; the client waits and reattaches when the sandbox runs again. A session on this Mac whose program is not running keeps the terminal: a panel says why and offers r restart, e end, k keep running and d detach; its next program appears in the same terminal.",
        aliases: ["a"])
    @OptionGroup var g: GlobalOptions
    @Argument(help: "A sandbox, or @mac (none: choose a session from the picker).") var name: String?
    @Argument(help: "The session (default: the image's own — claude, pi or shell).") var session: String?
    @Flag(name: [.short, .long], help: "Attach to the session that has waited on you longest, with no picker (none waiting: exit 2).") var waiting = false
    @Flag(name: .long, help: "The session picker without the Dozable wordmark at the top.") var noWordmark = false
    @Flag(name: .long, help: "Do not wake a sleeping sandbox; wait for it instead.") var noWake = false
    @Option(name: .long, help: "The key that detaches: ctrl-] (default), ctrl-<letter>, or none.") var detachKey = "ctrl-]"
    @Flag(name: .long, help: "Watch only (read-only): nothing you type reaches the program and your terminal never resizes the session. Ctrl-] c takes control. With no name: the picker's Enter and 1-9 watch.") var watch = false
    @Flag(inversion: .prefixedNo, help: "Keep the bottom row of the terminal for a frame (the session, the mode, the menu's key) — overrides ui.terminal_frame for this attach.") var frame: Bool?
    // The Ctrl-] menu's a: the picker, and where its Esc goes back to (set by the attach itself, never typed).
    @Option(name: .long, help: .hidden) var backPlace: String?
    @Option(name: .long, help: .hidden) var backSession: String?
    @Flag(name: .long, help: .hidden) var backWatch = false

    func run() async throws {
        let key = try parseDetachKey(detachKey)
        guard let name else { try await pick(key); return }
        if waiting { throw fail(HostError(.usage, "--waiting chooses the session itself: give no name (doz attach --waiting)"), g) }
        attach(name, session, key)
    }

    /// The ordinary attach (it never returns). `watch`: the mode (894: the picker's choice); nil: `--watch`.
    func attach(_ place: String, _ session: String?, _ key: UInt8?, watch: Bool? = nil) -> Never {
        let watch = watch ?? self.watch
        noteHostBuild(g)                // W33: before the terminal is taken over
        if MacPlace.isPlace(place), let s = session { Self.noteOlderHolder(session: s, g) }     // 942
        g.useScreenColours()            // -q silences the notes, never the menu's, frame's and panel's colours
        // 818: on a terminal, a session on this Mac whose program is not running keeps it (the not-running panel).
        // 861: from a terminal that hands off, a session on this Mac is connected to its app.
        if MacPlace.isPlace(place), let s = session, !watch { HoldHandoff.beforeAttach(session: s, store: g.dozableStore, g) }
        // 899: the Ctrl-] menu's a opens this command's picker again (the store goes with it), on a terminal only.
        if isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 {
            if let s = g.store { setenv("DOZ_STORE", s, 1) }
            AttachClient.pickerCommand = ["doz", "attach", "--detach-key", detachKey] + (self.watch ? ["--watch"] : [])
                + (noWordmark ? ["--no-wordmark"] : []) + (frame.map { [$0 ? "--frame" : "--no-frame"] } ?? []) + (g.quiet ? ["--quiet"] : [])
        }
        AttachClient.run(store: g.dozableStore, sandbox: place, session: session, wake: !noWake, detachKey: key, quiet: g.quiet, stay: true,
                         frame: frame, watch: watch)
    }

    /// 942: a session on this Mac whose holder is older than the running doz — one note on stderr before the terminal is
    /// taken over (never with -q; nothing started to say it).
    static func noteOlderHolder(session: String, _ g: GlobalOptions) {
        guard !g.quiet, g.dozableStore.hostIsRunning(),
              let m = try? HostClient.request(oneSessionRequest(MacPlace.name, session), store: g.dozableStore, autostart: false), m.ok == true,
              let rows = try? m.result?.decode([SessionRow].self), let row = rows.first(where: { $0.name == session }), !row.ended,
              let line = MacHolderAge.attachNote(session: session, row.holder) else { return }
        FileHandle.standardError.write(Data("note: \(line)\n".utf8))
    }

    /// 879: no name — `--waiting`, the list (`--json`, not a terminal), or the picker.
    func pick(_ key: UInt8?) async throws {
        let rows = await SessionPicker.load(g)
        // 899: opened from the Ctrl-] menu — leaving the picker goes back to the session it was opened from.
        let back: (() -> Void)? = backPlace.flatMap { p in backSession.map { s in { attach(p, s, key, watch: backWatch) } } }
        if waiting {
            guard let r = SessionPicker.firstWaiting(rows) else {
                throw fail(HostError(.notFound, "nothing is waiting on you — doz attach to choose a session"), g)
            }
            attach(r.place, r.name, key)
        }
        if g.json { Out.json(SessionPicker.listing(rows)); return }
        guard isatty(STDIN_FILENO) != 0, isatty(STDOUT_FILENO) != 0 else {
            guard !rows.isEmpty else { throw fail(HostError(.notFound, "no sessions — start one: \(SessionPicker.startHints)"), g) }
            Out.stdout(SessionPicker.plain(rows, now: Date()))
            throw fail(HostError(.usage, "name the session to attach to: doz attach PLACE SESSION (on a terminal, doz attach alone opens a picker)"), g)
        }
        guard !rows.isEmpty else {
            back?()
            guard let words = SessionPicker.offerToStart() else { return }
            // `doz hold` in this folder, by this same program (the store goes with it in DOZ_STORE).
            if let s = g.store { setenv("DOZ_STORE", s, 1) }
            let me = HostLauncher.executablePath
            let argv = ["doz"] + words
            var cargs = argv.map { strdup($0) } + [nil]
            execv(me, &cargs)
            throw fail(HostError(.failed, "could not start doz hold: \(String(cString: strerror(errno)))"), g)
        }
        let store = g.dozableStore
        g.useScreenColours()
        // 894: what Enter and 1–9 do — watch with --watch or ui.picker_default watch; control otherwise.
        let watchDefault = watch || DozableSettings.load().string(SettingKey.pickerDefault) == "watch"
        let picked = await SessionPicker.run(rows, depth: SessionPicker.depthNow(), wordmark: !noWordmark, watchDefault: watchDefault,
                                             back: backPlace.flatMap { p in backSession.map { (p, $0) } }) {
            store.hostIsRunning() ? await SessionPicker.load(g) : nil
        }
        if case .attach(let r, let w) = picked { attach(r.place, r.name, key, watch: w) }
        back?()
    }
}

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Open a NEW session running a program, and attach to it. Exits with the program's exit code.",
        discussion: """
            doz run NAME -- top. The program starts without a shell in front of it; say `-- bash -lc '…'` for one. \
            doz run @mac -- CMD runs it on THIS Mac instead, held like a sandbox's session, and by default FENCED \
            (no CMD: your login shell): it reads and writes only its folder (--folder, default: the one you \
            are in) and its own temp and caches, reads your tools but not your secrets or other folders, cannot use your \
            Keychain (--keychain opens it), and reaches the network only through Dozable's proxy, by its permissions \
            (--permissions, the setting mac.permissions; doz net allow|deny @mac --session SESSION changes them live) — never \
            this Mac's own addresses, and its own ports only with --local-port N; a git config change a fenced program may \
            not make stops it until doz sessions resume @mac SESSION. --github read|push gives it GitHub as you (the token \
            stays on the Mac; read-only refuses pushes), --ssh-agent your SSH agent for listing and signing only (git over \
            ssh goes through the proxy), --xcode Xcode's build services (DerivedData in the session: -derivedDataPath \
            "$DOZ_DERIVED"), --simulator the Simulator too (a guard rail, not a boundary: what it launches runs outside), \
            --chrome lets Chrome and Chromium run (browser tests; with --no-sandbox, and it still opens no app), \
            --any-local-port any port of this Mac's loopback but Dozable's own (test servers on a free port). \
            doz run @mac --unfenced -- CMD runs it with no isolation at all: your files, Keychain and network (--folder \
            default your home) — what signing and notarisation need. The setting mac.fence (on by default) decides for a \
            new session; a session keeps its mode when it is restarted.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(name: .long, help: "The session's name (default: the program's).") var session: String?
    @Option(name: .long, help: "The directory in the sandbox to run in (default: the image's). Not for @mac: see --folder.") var cwd: String?
    @Option(name: .long, help: "@mac: the folder on this Mac the session works in (fenced: default the one you are in; --unfenced: default your home).") var folder: String?
    @Option(name: .long, help: "Run as this guest user (agent images default to their user).") var user: String?
    @Option(name: [.short, .customLong("env")], help: "KEY=VALUE for the program (repeatable).") var env: [String] = []
    @Flag(name: [.short, .customLong("detach")], help: "Start it and return; attach later.") var detach = false
    @Option(name: .long, help: "The key that detaches: ctrl-] (default), ctrl-<letter>, or none.") var detachKey = "ctrl-]"
    @Flag(name: .long, help: "Fail instead of starting (cold-booting) a sandbox that is off.") var noStart = false
    @Flag(name: .long, help: "@mac: run it fenced (the default; setting mac.fence) — its folder, its own temp and caches; your Keychain, secrets and other folders closed.") var fenced = false
    @Flag(name: .long, help: "@mac: run it with no isolation at all, whatever mac.fence says.") var unfenced = false
    @Flag(name: .long, help: "@mac, fenced: open your Keychain to it (signing, notarisation — and your saved logins).") var keychain = false
    @Option(name: .customLong("read"), help: "@mac, fenced: one more folder it may read (repeatable).") var readDirs: [String] = []
    @Option(name: .customLong("write"), help: "@mac, fenced: one more folder it may read and write (repeatable).") var writeDirs: [String] = []
    @Option(name: .customLong("permissions"), parsing: .unconditionalSingleValue,
            help: "@mac, fenced: what it may reach through Dozable's proxy — standard/locked/open, PERMISSION, -PERMISSION, site:HOST[:PORT] (a site, or just ports of it: site:HOST:P1,P2), host:PORT (a port of this Mac, as host.dozable.internal:PORT — the same as --host-port) (doz net permissions); comma-separated or repeated (setting mac.permissions).")
    var permissions: [String] = []
    @Option(name: .customLong("local-port"), help: "@mac, fenced: a port of this Mac's loopback it may listen on and connect to — its dev server, a sign-in callback (repeatable).")
    var localPorts: [Int] = []
    @Option(name: .customLong("host-port"), help: "A port of this Mac the sandbox or fenced session may reach, as host.dozable.internal:PORT (a service on this Mac — a message server, a dev server; --local-port is the session's OWN listener instead); PORT:tag also names it to that service in an X-Dozable-Session header on plain-HTTP requests (identification, not authentication). Repeatable; a sandbox keeps it. Not with --unfenced (an unfenced session already reaches every port).")
    var hostPorts: [String] = []
    @Option(name: .customLong("secret"), help: ArgumentHelp(secretHelp + " A sandbox keeps it until it is shut down; a fenced session until it is removed. Not with --unfenced."))
    var secrets: [String] = []
    @Option(name: .customLong("agent-config"), help: "@mac, fenced: the agent's settings folder — private (its own; your instructions and skills read-only) or shared (your own: less isolated) (setting mac.agent_config).")
    var agentConfig: String?
    @Option(name: .long, help: "@mac, fenced: keep its conversations (keep: copied back to yours and archived) or follow the agent's own rule (agent-default) (setting agent.history).")
    var history: String?
    @Option(name: .long, help: "@mac, fenced: the Claude login swapped in by Dozable's proxy — an account (doz account ls), mac or none (setting mac.account).")
    var account: String?
    @Option(name: .customLong("open-url"), help: "@mac, fenced: on or off — it may open web pages in your browser, each announced (setting mac.open_url).")
    var openURL: String?
    @Option(name: .customLong("open-files"), help: "@mac, fenced: on or off — it may open documents of its folder in your apps (setting mac.open_files).")
    var openFiles: String?
    @Option(name: .long, help: "@mac, fenced: write or off — it may put text on your clipboard, each copy announced (setting mac.clipboard).")
    var clipboard: String?
    @Flag(name: .long, help: "@mac, fenced: Xcode's build services too (xcodebuild with -derivedDataPath \"$DOZ_DERIVED\"); LaunchServices and the Simulator stay closed.") var xcode = false
    @Flag(name: .long, help: "@mac, fenced: --xcode and the Simulator — LaunchServices and the Simulator open; what they launch runs OUTSIDE the fence (a guard rail, not a boundary).") var simulator = false
    @Option(name: .long, help: "@mac, fenced: GitHub as you through Dozable's proxy — off, read (clone and read; pushes refused) or push; the token never enters the session.")
    var github: String?
    @Flag(name: .customLong("ssh-agent"), help: "@mac, fenced: your SSH agent, filtered to listing keys and signing (git over ssh, signed commits); never adding, removing or reading keys.") var sshAgent = false
    @Flag(name: .customLong("any-local-port"), help: "@mac, fenced: it may listen on any port and connect to any port of this Mac's loopback (a test server on a free port) — never Dozable's own; other programs' local services become reachable to it, and a server it opens on every address is reachable from your network.") var anyLocalPort = false
    @Flag(name: .long, help: "@mac, fenced: Chrome and Chromium may run (browser tests): LaunchServices' check-in and Chromium's own services open, the browsers Playwright and Puppeteer download readable; it still opens no app. Run Chrome with --no-sandbox (the fence is its sandbox).") var chrome = false
    @Flag(name: .customLong("dry-run"), help: "@mac: say what the session would be able to do, and open nothing.") var dryRun = false
    @Flag(name: .long, help: "@mac: keep it running — Dozable restarts its program when it exits or dies (quitting it included), never when it is quiet; doz sessions end does not restart it. Not with -e.") var keep = false
    @Argument(parsing: .postTerminator, help: "The program and its arguments, after --.") var command: [String] = []

    var fenceFlags: Bool {
        keychain || !readDirs.isEmpty || !writeDirs.isEmpty || !permissions.isEmpty || !localPorts.isEmpty || !hostPorts.isEmpty || !secrets.isEmpty || agentConfig != nil || history != nil
            || account != nil || openURL != nil || openFiles != nil || clipboard != nil || xcode || simulator || github != nil || sshAgent || chrome || anyLocalPort
    }

    func validate() throws {
        if command.isEmpty, !MacPlace.isPlace(name) { throw ValidationError("which program? doz run NAME -- CMD…") }
        if MacPlace.isPlace(name), user != nil { throw ValidationError("--user does not apply on this Mac: its sessions run as you") }
        if unfenced && !hostPorts.isEmpty {
            throw ValidationError("--host-port is for a fenced session or a sandbox — an unfenced session already reaches every port of this Mac (it runs as you)")
        }
        // 692: a secret is held by a proxy — a sandbox's or a fenced session's.
        if unfenced && !secrets.isEmpty {
            throw ValidationError("--secret is for a fenced session or a sandbox — an unfenced session has no proxy to hold a secret")
        }
        _ = try CreateArguments.hostPorts(hostPorts, words: [])
        if !MacPlace.isPlace(name), fenced || unfenced || (fenceFlags && !onlyHostPorts) || dryRun {
            throw ValidationError("--fenced, --unfenced, --keychain, --read, --write, --permissions, --local-port, --agent-config, --history, --account, --open-url, --open-files, --clipboard, --xcode, --simulator, --github, --ssh-agent, --chrome, --any-local-port and --dry-run are for doz run @mac (a sandbox is a small Linux machine of its own)")
        }
        if fenced && unfenced { throw ValidationError("--fenced and --unfenced contradict each other — pick one") }
        // 790a: a kept session restarts from its record, which never holds an -e value.
        if keep, !MacPlace.isPlace(name) { throw ValidationError("--keep is for doz run @mac: keeping a Sandbox's program running comes in a later version") }
        if keep, !env.isEmpty { throw ValidationError(HostCore.keepWithEnvironmentRefusal.message) }
        if unfenced && fenceFlags {
            throw ValidationError("--keychain, --read, --write, --permissions, --local-port, --agent-config, --history, --account, --open-url, --open-files, --clipboard, --xcode, --simulator, --github, --ssh-agent, --chrome and --any-local-port are for a fenced session — not with --unfenced")
        }
        for (flag, v, ok) in [("--agent-config", agentConfig, MacAgentConfig.modes), ("--history", history, AgentHistory.values),
                              ("--open-url", openURL, ["on", "off"]), ("--open-files", openFiles, ["on", "off"]), ("--clipboard", clipboard, ["write", "off"]),
                              ("--github", github, ["off", "read", "push"])] {
            if let v, !ok.contains(v) { throw ValidationError("\(flag) \(v): \(ok.joined(separator: " or "))") }
        }
        if let a = account, a.isEmpty || a.count > 64 { throw ValidationError("--account: an account's name, mac or none") }
    }

    /// 691: `--host-port` (692: and `--secret`) are the fence flags a sandbox takes too.
    var onlyHostPorts: Bool {
        (!hostPorts.isEmpty || !secrets.isEmpty) && !(keychain || !readDirs.isEmpty || !writeDirs.isEmpty || !permissions.isEmpty || !localPorts.isEmpty || agentConfig != nil
            || history != nil || account != nil || openURL != nil || openFiles != nil || clipboard != nil || xcode || simulator || github != nil || sshAgent || chrome || anyLocalPort)
    }

    /// The fence request this run sends (nil: unfenced).
    func fenceRequest(_ settings: DozableSettings, absolute: (String) -> String) -> MacFenceRequest {
        // 691: `--host-port` and `--permissions host:PORT` — this Mac's ports, never permission words.
        let words = PermissionPolicy.splitWords(permissions)
        let ports = (try? CreateArguments.hostPorts(hostPorts, words: words)) ?? []
        let rest = words.filter { !HostRoute.isWord($0) }
        var q = MacFenceRequest(keychain: (keychain || settings.string(SettingKey.macKeychain) == "on") ? true : nil,
                                read: readDirs.isEmpty ? nil : readDirs.map(absolute),
                                write: writeDirs.isEmpty ? nil : writeDirs.map(absolute),
                                permissions: rest.isEmpty ? [settings.string(SettingKey.macPermissions) ?? "standard"] : rest,
                                localPorts: localPorts.isEmpty ? nil : localPorts)
        q.hostPorts = ports.isEmpty ? nil : ports
        q.agentConfig = agentConfig
        q.history = history
        q.account = account
        q.openURL = openURL.map { $0 == "on" }
        q.openFiles = openFiles.map { $0 == "on" }
        q.clipboard = clipboard.map { $0 == "write" }
        q.xcode = xcode || simulator ? true : nil
        q.simulator = simulator ? true : nil
        q.github = github.flatMap { $0 == "off" ? nil : $0 }
        q.sshAgent = sshAgent ? true : nil
        q.chrome = chrome ? true : nil
        q.anyLocalPort = anyLocalPort ? true : nil
        return q
    }

    /// `--dry-run`: the capabilities of the session this would open (from the flags and the settings — the same one
    /// source as `doz sessions @mac --capabilities`). Opens nothing, asks no host.
    func dryRunShape(_ settings: DozableSettings, fence: Bool, workdir: String, absolute: (String) -> String) -> MacCapabilityShape {
        let argv = command.isEmpty ? [ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", "-l"] : command
        return MacCapabilityShape.planned(session: session ?? (((MacPlace.program(argv) ?? argv[0]) as NSString).lastPathComponent), workdir: workdir, argv: argv,
                                          fenced: fence, request: fence ? fenceRequest(settings, absolute: absolute) : nil,
                                          settings: settings, accounts: AccountStore(store: g.dozableStore, settings: settings).load(),
                                          home: MacSessions.plannedHome())
    }

    /// Whether this `doz run @mac` is fenced: the flag, else `mac.fence` (its environment variable, the file), else its
    /// default — ON since 683 M6. Only a NEW session reads this; a restart, resume or adoption keeps the record's mode.
    func fencedOnMac(_ settings: DozableSettings) -> Bool {
        if fenced { return true }
        if unfenced { return false }
        if fenceFlags { return true }
        return settings.string(SettingKey.macFence) == "on"
    }

    func run() async throws {
        let key = try parseDetachKey(detachKey)
        let onMac = MacPlace.isPlace(name)
        // A sandbox's session runs in a directory of the guest (--cwd); a session on this Mac works in a folder (--folder).
        if onMac, cwd != nil { throw fail(HostError(.usage, "--cwd is a directory in a sandbox — on @mac say --folder DIR"), g) }
        if !onMac, folder != nil { throw fail(HostError(.usage, "--folder is for @mac — in a sandbox say --cwd DIR (its folder is at /workspace)"), g) }
        let settings = DozableSettings.load()
        let fence = onMac && fencedOnMac(settings)
        if dryRun {
            func abs(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.path }
            let wd = folder.map(abs) ?? (fence ? FileManager.default.currentDirectoryPath : NSHomeDirectory())
            let shape = dryRunShape(settings, fence: fence, workdir: wd, absolute: abs)
            let caps = MacFence.capabilities(shape)
            if g.json { Out.json(caps); return }
            Out.stdout("doz run @mac would open a session that can (\(fence ? "fenced" : "no isolation") — nothing was started):\n" + MacFence.capabilitiesText(caps)
                       + MacBuildCommands.text(MacBuildCommands.commands(profile: fence ? shape.profile : "")))
            return
        }
        if onMac, !fence, !g.quiet { Out.stderr("[doz] \(MacPlace.noIsolationLine)\n") }
        var r = HostRequest(.openSession, name: name)
        r.start = !noStart      // 594 W27: an off sandbox boots first
        r.session = session
        r.argv = command.isEmpty ? nil : command
        // A folder on this Mac is absolute (the host runs elsewhere): relative to where doz runs. A fenced session's
        // folder is, by default, the one doz runs in.
        func absolute(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.path }
        if onMac { r.folder = folder.map(absolute) ?? (fence ? FileManager.default.currentDirectoryPath : nil) } else { r.cwd = cwd }
        r.user = user
        r.environment = try parseEnv(env)
        // 691: a sandbox's ports of this Mac — added to it (and kept) before the session opens.
        if !onMac, !hostPorts.isEmpty { r.hostPorts = try CreateArguments.hostPorts(hostPorts, words: []) }
        // 692: its secrets, read from their files here (never argv, never -e) — a sandbox's or a fenced session's.
        if !onMac || fence {
            do { let s = try readLaunchSecrets(secrets); r.secrets = s.isEmpty ? nil : s } catch { throw fail(HostError.from(error), g) }
        }
        if fence {
            r.v = HostProtocol.fencedVersion
            r.macFence = fenceRequest(settings, absolute: absolute)
        }
        // 790a: an older daemon refuses it ("version") rather than silently not keeping it.
        if keep {
            r.keep = true
            r.v = HostProtocol.keepVersion
        }
        let size = startSize()
        r.cols = size.cols
        r.rows = size.rows
        let opened = try Self.open(r, onMac: onMac, fence: fence, keep: keep, g)
        if detach || g.json {
            if g.json { Out.json(opened) } else if onMac {
                Out.stdout("session \(opened.session) \(opened.created ? "started" : "is already running") on this Mac — doz attach @mac \(opened.session)\n")
            } else {
                Out.stdout("session \(opened.session) \(opened.created ? "started" : "is already running") in \(name) — \(reattachCommand(sandbox: name, session: opened.session, defaultSession: opened.defaultSession))\n")
            }
            return
        }
        AttachClient.run(store: g.dozableStore, sandbox: name, session: opened.session, wake: true, detachKey: key, quiet: g.quiet)
    }

    /// The open of a session as `doz run` does it — the request sent, its refusals, and the lines it says (a fence's, a
    /// keep's, a bypass's). 828: `doz hold` starts its sessions through this too.
    static func open(_ r: HostRequest, onMac: Bool, fence: Bool, keep: Bool, _ g: GlobalOptions) throws -> SessionOpened {
        // A program the sandbox does not have is doz's failure, not the program's: 125, like exec.
        var m = try rawCall(r, g)
        // 861: a daemon older than the terminal handoff refuses the request whole ("version"): started without it, said.
        if m.ok != true, m.error?.code == .version, let h = r.terminalHandoff {
            var again = r
            again.terminalHandoff = nil
            again.v = r.hold != nil ? HostProtocol.holdVersion : r.keep == true ? HostProtocol.keepVersion : HostProtocol.version
            if !g.json { Out.stderr("[doz] the running daemon predates the terminal handoff: started without \(h.label)'s (doz daemon stop, then start it again, connects it)\n") }
            m = try rawCall(again, g)
        }
        guard m.ok == true else {
            // A daemon that predates fenced sessions predates protocol 3 too: `rawCall` already says to restart it.
            let e = m.error ?? HostError(.failed, "the daemon gave no reason")
            throw fail(e, g, code: e.code == .notFound && r.argv != nil ? DozableExit.dozableFailed : nil)
        }
        let opened = try decode(m.result ?? .null, SessionOpened.self, g)
        if fence, opened.fenced != true {
            // Never run unfenced silently: a host that did not fence it says nothing of a fence.
            throw fail(HostError(.failed, "the daemon did not open \(opened.session) fenced — doz sessions end @mac \(opened.session); doz daemon stop, then run this again"), g)
        }
        if !g.json, let n = opened.notice { Out.stderr("[doz] \(n)\n") }
        if fence, !g.quiet, !g.json {
            if let line = opened.fenceLine { Out.stderr("[doz] \(line)\n") }
            for n in opened.fenceNotes ?? [] { Out.stderr("[doz] note: \(n)\n") }
        }
        if !g.quiet, !g.json { for l in opened.secretLines ?? [] { Out.stderr("[doz] \(l)\n") } }          // 692
        if keep, opened.created, opened.kept != true {
            throw fail(HostError(.failed, "the daemon did not keep \(opened.session) — doz daemon stop, then doz sessions keep @mac \(opened.session)"), g)
        }
        if keep, !opened.created, !g.json {
            Out.stderr("[doz] \(opened.session) was already running, so --keep did nothing: doz sessions keep @mac \(opened.session) keeps it\n")
        } else if keep, !g.quiet, !g.json {
            Out.stderr("[doz] session \(opened.session) is kept running: restarted when it dies, never when it is quiet (\(CommandName.current) sessions unkeep @mac \(opened.session) stops that)\n")
        }
        if onMac, opened.bypassed == true, !g.quiet {
            Out.stderr("[doz] session \(opened.session): \(fence ? "permissions bypassed — fenced" : MacPlace.bypassedMark) (its own command line asked for it)\n")
        }
        return opened
    }
}

func parseEnv(_ pairs: [String]) throws -> [String: String]? {
    guard !pairs.isEmpty else { return nil }
    var out: [String: String] = [:]
    for p in pairs {
        guard let eq = p.firstIndex(of: "="), eq != p.startIndex else { throw ValidationError("--env \(p): KEY=VALUE") }
        out[String(p[..<eq])] = String(p[p.index(after: eq)...])
    }
    return out
}

struct Exec: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run a command in the sandbox, non-interactively; its output and exit code pass through.",
        discussion: "doz exec NAME -- CMD…. No terminal, no stdin; for an interactive program use run. A paused or sleeping sandbox is woken first, and one that is off is started (--no-wake, --no-start refuse instead).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(name: .long, help: "The directory in the sandbox to run in (default: the image's).") var cwd: String?
    @Option(name: .long, help: "Run as this guest user (agent images default to their user; `root` for root).") var user: String?
    @Option(name: [.short, .customLong("env")], help: "KEY=VALUE (repeatable).") var env: [String] = []
    @Option(name: .long, help: "Give up after this many seconds, counted from when doz started — a wake or a start included; exit code 124 (--json says timedOut). The command is killed; a wake or a start under way goes on. Default 120.") var timeout: Int64 = 120
    @Flag(name: .long, help: "Fail instead of waking a sleeping sandbox.") var noWake = false
    @Flag(name: .long, help: "Fail instead of starting (cold-booting) a sandbox that is off.") var noStart = false
    @Argument(parsing: .postTerminator, help: "The command and its arguments, after --.") var command: [String] = []

    func validate() throws {
        if command.isEmpty { throw ValidationError("which command? doz exec NAME -- CMD…") }
    }

    /// 678: what the deadline stopped, in words.
    static func during(_ w: String?) -> String {
        switch w {
        case "waking": return " — the sandbox was still waking (the wake goes on)"
        case "starting": return " — the sandbox was still starting (the start goes on)"
        case "running": return " — the command was killed; " + ExecDeadline.hint
        default: return ""
        }
    }

    func run() async throws {
        var r = HostRequest(.exec, name: name)
        r.argv = command
        r.cwd = cwd
        r.user = user
        r.environment = try parseEnv(env)
        // 678: the deadline counts from when this doz started (its watchdog, `ExecDeadline.arm`, ends it a little
        // after); the host answers at it whatever is under way. An older host gets the seconds left.
        if timeout > 0 {
            let deadline = ExecDeadline.deadline(seconds: timeout, start: ProcessStart.date ?? Date())
            r.deadline = deadline.timeIntervalSince1970
            r.timeoutSeconds = ExecDeadline.remaining(deadline)
        } else {
            r.timeoutSeconds = timeout
        }
        r.wake = !noWake
        r.start = !noStart      // 594 W27: an off sandbox boots first (its progress on stderr)
        let m = try rawCall(r, g)
        guard m.ok == true, let v = m.result else {
            throw fail(m.error ?? HostError(.failed, "exec failed"), g, code: DozableExit.dozableFailed)
        }
        let out = try decode(v, ExecOutput.self, g)
        if g.json {
            var j: [String: JSONValue] = ["exitCode": .number(Double(out.exitCode)), "stdout": .string(String(decoding: out.stdout, as: UTF8.self)),
                                          "stderr": .string(String(decoding: out.stderr, as: UTF8.self)), "milliseconds": .number(out.milliseconds),
                                          // 594 W27: what had to happen first.
                                          "started": .bool(out.started == true), "woke": .bool(out.woke == true)]
            if let b = out.bootMilliseconds { j["bootMilliseconds"] = .number(b) }
            // 678: a deadline's 124 is told apart from a program's own.
            if out.timedOut == true { j["timedOut"] = .bool(true) }
            if let w = out.timedOutDuring { j["timedOutDuring"] = .string(w) }
            Out.json(j)
        } else {
            FileHandle.standardOutput.write(out.stdout)
            FileHandle.standardError.write(out.stderr)
            if out.timedOut == true {
                Out.stderr("\(ExecDeadline.message(timeout))\(Self.during(out.timedOutDuring))\n")
            }
        }
        if out.exitCode != 0 { throw ExitCode(out.exitCode) }
    }
}
