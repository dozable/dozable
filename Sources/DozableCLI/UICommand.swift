// 675: the dashboard — not in a build without it (the helper; HelperBuild.swift answers doz ui and doz serve).
#if !DOZ_NO_WEB
import ArgumentParser
import CoreServices
import Darwin
import Foundation
import DozableKit
import DozableHost
import DozableWeb

// 590 — `doz ui`: a local web UI for the whole store, served by THIS process (a client of the
// store's host, like every other command) on 127.0.0.1 and a port the OS picks. Phase 1 is a
// read-only dashboard. The security design is changes/590-*/590.01-DESIGN.md (workspace).
// 645 — the ONE dashboard command: its LAN option (`doz serve` before) is built in ServeCommand.swift
// (`LANDashboard`) — this file, which opens browsers through LaunchServices, never constructs the LAN profile.

struct UICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ui",
        abstract: "The web dashboard for this store — on this Mac, and with --lan on your other computers, tablets and phones.",
        discussion: """
        doz ui (doz ui start) serves http://127.0.0.1:<port> — this Mac only — until Ctrl-C, and opens it in your browser \
        with a link that works ONCE, for five minutes. The link signs the browser in (for 14 days without use, renewed \
        while a page is open); nothing else can. The port is the setting ui.port: 0 = automatic (the port this store's \
        last doz ui had, when it is free, so an open page reconnects; else one the system picks) or a fixed port. \
        The dashboard can be installed as an app (Chrome: Install; Safari: Add to Dock); while doz ui is not running \
        it shows a page that reconnects by itself. \
        A page left open by the last doz ui reconnects by itself, still signed in (same port), and then no new tab \
        opens (ui.open_browser: auto | always | never; --open, --no-open). Running `doz ui` while one runs reuses it: \
        a tab opens only when none of its pages is open. `doz ui link` opens another browser (or tab); \
        `doz ui restart` restarts the running one (open pages and their terminals carry on by themselves); \
        --detach runs it in the background (its log: <store>/ui.log) until doz ui stop; \
        --new-link (or doz ui link --rotate) signs every page out for a new link.

        With --lan (or the setting ui.lan) the SAME dashboard, on the same port, also serves the other browsers of your \
        network — every network interface of this Mac and Tailscale, never a sandbox's network — at \
        http://<this Mac>.local:<port> (the port: ui.port, else serve.port, 7443). This Mac's browser stays signed in by \
        the link; another browser gets in ONCE with an invite — a QR code, a short code and a link, printed at start on a \
        terminal and by doz ui share (any browser already in can make one too: Devices › Add another browser) — and stays \
        in until it is removed (doz ui devices, doz ui revoke). Over plain HTTP another browser can do everything except \
        type a key or token, or open a window on this Mac's screen (a folder picker, Terminal). For HTTPS behind your own \
        reverse proxy: serve.public_origins and serve.trusted_proxies (doz doctor checks them). What the other browsers \
        did: doz ui log. `doz serve` is the earlier name of `doz ui --lan`.

        doz ui publish tailscale puts the dashboard on your tailnet at its own https address, with Dozable's own \
        Tailscale node (Homebrew's tailscale; the Mac's own Tailscale is left as it is); doz ui publish status shows it; \
        doz ui unpublish tailscale takes it off.

        doz ui macs keeps the list of your other Macs' dashboards that the machine picker shows (doz ui macs add NAME \
        ADDRESS): picking one opens its address in a new tab, where you sign in to that Mac.
        """,
        subcommands: [UIStart.self, UIOpen.self, UILink.self, UIRestart.self, UIStop.self, UIStatus.self, ServeShare.self, ServeDevices.self,
                      ServeRevoke.self, ServeRename.self, ServeLog.self, UIPublish.self, UIUnpublish.self, UIMacs.self, UIServe.self],
        defaultSubcommand: UIStart.self)
}

/// How a link is handed over.
struct LinkDelivery: ParsableArguments {
    @Flag(name: .long, help: "Open a browser tab, even when a page is already open.") var open = false
    @Flag(name: .customLong("no-open"), help: "Never open a browser tab (doz ui link opens one later).") var noOpen = false
    @Flag(name: .customLong("print-url"), help: "Print the link on this terminal instead of opening it. The link is a one-use key to the UI: do not paste it anywhere else.") var printURL = false

    func validate(json: Bool) throws {
        if open && printURL { throw ValidationError("--open or --print-url, not both") }
        if open && noOpen { throw ValidationError("--open or --no-open, not both") }
        if printURL && json { throw ValidationError("--print-url prints a key to the UI for a person to use; it is not part of --json output") }
        if printURL && isatty(STDOUT_FILENO) == 0 { throw ValidationError("--print-url prints only to a terminal (stdout is redirected) — the link is a key to the UI") }
    }

    /// 594 W19: when a tab opens — `--open` always, `--no-open` never, else the setting
    /// `ui.open_browser` (auto: only when no page of this UI is open).
    func openMode(_ settings: DozableSettings) -> String {
        if open { return "always" }
        if noOpen { return "never" }
        return settings.string(SettingKey.openBrowser) ?? "auto"
    }

    /// Open (LaunchServices — the link never becomes a process argument) or print it on the TTY.
    func deliver(_ url: URL, _ g: GlobalOptions) throws {
        if printURL {
            Out.stdout("open this link once (it expires in a few minutes; it is a key to the UI — do not share it):\n  \(url.absoluteString)\n")
            return
        }
        try openDashboardLink(url, g)
    }
}

/// Open a dashboard link in the default browser through LaunchServices — the link never becomes a process argument.
/// 594 W19: a TEST seam (the probes count the tabs `doz ui` opens): record that a tab would open, and on which origin
/// (617: and which page) — never the link itself (it is a key).
func openDashboardLink(_ url: URL, _ g: GlobalOptions) throws {
    if let log = ProcessInfo.processInfo.environment["DOZ_TEST_BROWSER_LOG"], !log.isEmpty {
        let page = url.fragment.flatMap { f in f.range(of: "&to=").map { "  page " + f[$0.upperBound...] } } ?? ""
        let line = "open \(url.scheme ?? "http")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")\(page)\n"
        if let h = FileHandle(forWritingAtPath: log) ?? { FileManager.default.createFile(atPath: log, contents: nil); return FileHandle(forWritingAtPath: log) }() {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        }
        return
    }
    let status = LSOpenCFURLRef(url as CFURL, nil)
    guard status == noErr else {
        throw fail(HostError(.failed, "could not open a browser (LaunchServices \(status)) — try doz ui link --print-url"), g)
    }
}

/// 617 (owner: "I want to end up looking at Quick try"): bring the default browser forward through LaunchServices — the
/// app that opens this origin, activated (no AppleScript, no Automation permission). The page itself calls
/// window.focus() and marks its title. An installed dashboard app is its own window, not the browser's: its title says it.
func bringBrowserForward(_ origin: String) {
    if let log = ProcessInfo.processInfo.environment["DOZ_TEST_BROWSER_LOG"], !log.isEmpty {
        if let h = FileHandle(forWritingAtPath: log) ?? { FileManager.default.createFile(atPath: log, contents: nil); return FileHandle(forWritingAtPath: log) }() {
            h.seekToEndOfFile()
            h.write(Data("activate the default browser\n".utf8))
            try? h.close()
        }
        return
    }
    guard let url = URL(string: origin), let app = LSCopyDefaultApplicationURLForURL(url as CFURL, .all, nil)?.takeRetainedValue() else { return }
    _ = LSOpenCFURLRef(app, nil)
}

/// 617: `doz try --ui [AGENT]` — the dashboard's Quick try (`page`: `try` or `try/AGENT`). doz ui is started in the
/// background when none runs for this store; an open page of it is pointed there (`show`, the control socket) — per
/// `ui.open_browser` (auto: a page already open is reused, no new tab); else a new link opens straight on that page.
/// 789: also a workspace's page (`w/NAME`) and the Workspaces page (`workspaces`) — `doz ui open`; `words` names the page
/// in what it prints ("the Quick try" for `doz try --ui`, unchanged).
func showDashboardPage(_ page: String, _ g: GlobalOptions, words: String = "the Quick try", titleCue: String? = "Quick try",
                       forApp: Int32? = nil) async throws {
    let store = g.dozableStore
    guard store.socketPathFits else { throw fail(HostError(.unavailable, UnixSocket.Failure.pathTooLong(store.socket.path).localizedDescription), g) }
    let mode = WebSettingsStore(environment: ProcessInfo.processInfo.environment, flags: configFlags(g)).current.string(SettingKey.openBrowser) ?? "auto"
    PublishedDashboard.startedByPerson(store, forAppOnly: forApp != nil)
    var running = WebControl.requestStatus(store)
    if running == nil {
        let log = DetachedLauncher.uiLog(store.root)
        let pid: pid_t
        do {
            pid = try DetachedLauncher.spawnViaIntermediate(
                DetachedLauncher.uiIntermediateArgs(executable: StableExecutable.path(), store: store.root.path,
                                                    extra: forApp.map { ["--for-app", String($0)] } ?? []), log: log)
        } catch let e as HostError { throw fail(e, g) }
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            if let s = WebControl.requestStatus(store) { running = s; break }
            if kill(pid, 0) != 0 { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard running != nil else { throw fail(HostError(.unavailable, "doz ui did not start in the background — its log: \(log.path)"), g) }
        if !g.quiet { Out.stdout("doz ui is running in the background on \(running!.origin) — stop it: doz ui stop\(g.store.map { " --store \($0)" } ?? "")\n") }
    } else if let forApp {
        // 791 (W-F2): the app that asks takes over a dashboard started for an app (one started by hand: refused).
        _ = WebControl.requestAdopt(store, pid: forApp)
    }
    let ui = running!
    if ui.pages > 0, mode != "always", let n = WebControl.requestShow(store, page: page), n > 0 {
        // A page cannot raise its own window: bring the browser forward (the page focuses itself and marks its title).
        bringBrowserForward(ui.origin)
        if !g.quiet {
            Out.stdout("\(words) is open in doz ui (\(ui.origin)) — \(n == 1 ? "its open page" : "its \(n) open pages") went there"
                       + (titleCue.map { " (an installed Dozable app's window shows it too: look for \"\($0)\" in its title)" } ?? "") + "\n")
        }
        return
    }
    if mode == "never" {
        Out.stdout("doz ui runs at \(ui.origin) — open \(words): \(ui.origin)/#/\(page) (doz ui link opens a page)\n")
        return
    }
    // A browser that is still signed in (a session kept for this port) needs no new link: open the page itself.
    if let port = Int(ui.origin.split(separator: ":").last ?? ""), WebSessionStore.keptSessions(file: WebControl.sessionsFile(store), port: port) > 0,
       let url = URL(string: ui.origin + "/#/" + page) {
        try openDashboardLink(url, g)
        if !g.quiet { Out.stdout("opened \(words) in doz ui (\(ui.origin)) — if it asks you to sign in: doz ui link\n") }
        return
    }
    guard let link = WebControl.requestLink(store), let url = URL(string: link.absoluteString + "&to=" + page) else {
        throw fail(HostError(.unavailable, "doz ui at \(ui.origin) gave no link — doz ui link"), g)
    }
    try openDashboardLink(url, g)
    if !g.quiet { Out.stdout("opened \(words) in doz ui (\(ui.origin))\n") }
}

/// 789: `doz ui open NAME | --workspaces` — a page of the dashboard, opened the way `doz try --ui` opens the
/// Quick try (`showDashboardPage`): doz ui started in the background when none runs; an open page pointed there; else a
/// browser still signed in gets the page's address, or a new one-use link that names it. What the menu bar app's
/// workspace items run (it never sees a link).
struct UIOpen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "open",
        abstract: "Open a page of the dashboard: a workspace's page, or the Workspaces page (doz ui starts in the background when none runs).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace whose page opens.") var workspace: String?
    @Flag(name: .long, help: "The Workspaces page (every workspace).") var workspaces = false
    /// 791 (W-F2): as `doz ui --for-app` — the menu bar app's workspace items.
    @Option(name: .customLong("for-app"), help: .hidden) var forApp: Int32?

    /// The page's address after `#/` — the one `WebControl.showPage` allows.
    var page: String { workspace.map { "w/" + $0 } ?? "workspaces" }

    func validate() throws {
        if (workspace != nil) == workspaces { throw ValidationError("a workspace's name or --workspaces, one of them") }
        if let forApp, forApp <= 1 { throw ValidationError("--for-app is a process id") }
        if let w = workspace, !UIOpen.isWorkspaceName(w) { throw ValidationError("\(w) is not a workspace's name (a-z, 0-9 and -, at most 40)") }
    }

    static func isWorkspaceName(_ s: String) -> Bool { s.range(of: #"^[a-z0-9][a-z0-9-]{0,39}$"#, options: .regularExpression) != nil }

    func run() async throws {
        let words = workspace.map { "workspace \($0)'s page" } ?? "the Workspaces page"
        try await showDashboardPage(page, g, words: words, titleCue: nil, forApp: forApp)
    }
}

/// What `doz ui start` takes (and the hidden `serve` it was called before).
struct UIStartOptions: ParsableArguments {
    @OptionGroup var g: GlobalOptions
    @OptionGroup var delivery: LinkDelivery
    @Flag(name: .customLong("new-link"), help: "End every signed-in page's session (each is told to use the new link) and make a new link — on the running UI, or for the one this starts.") var newLink = false
    @Option(name: .long, help: "The port, on 127.0.0.1 only: 1024–65535, or 0 = automatic (default: the setting ui.port, $DOZ_UI_PORT).") var port: Int?
    /// `doz ui restart`'s own re-start (no tab, no printed link: the open pages reconnect by themselves).
    @Flag(name: .customLong("restarted"), help: .hidden) var restarted = false
    @Flag(name: [.customShort("d"), .long], help: "Run it in the background, detached from this terminal (its log: <store>/ui.log), open the dashboard, and return. Stop it with doz ui stop.") var detach = false
    /// The detached start's intermediate (its own session): spawn the detached doz ui, print its pid, exit.
    @Flag(name: .customLong("launch-detached"), help: .hidden) var launchDetached = false
    /// The detached doz ui itself (its parent is launchd; no terminal).
    @Flag(name: .customLong("launched"), help: .hidden) var launched = false
    /// 645: the LAN option for this run (the setting ui.lan otherwise).
    @Flag(name: .customLong("lan"), help: "Also serve your other computers, tablets and phones on your network (every network interface of this Mac and Tailscale, never a sandbox's network) — each browser gets in once with an invite (doz ui share). Default: the setting ui.lan (off).") var lan = false
    @Flag(name: .customLong("no-lan"), help: "This Mac only, whatever ui.lan says.") var noLAN = false
    @Option(name: .long, help: "With --lan, where to listen for the other browsers: lan, loopback, or this Mac's addresses separated by commas (default: the setting serve.bind).") var bind: String?
    @Flag(name: .customLong("no-invite"), help: "With the LAN option, do not print an invite at start (doz ui share makes one).") var noInvite = false
    /// 791 (W-F2): the menu bar app's pid — the dashboard is started for it (and stops once it is gone and nothing is in
    /// use); a running one started for an app is adopted by it (`adopt-app`). Never a person's flag.
    @Option(name: .customLong("for-app"), help: .hidden) var forApp: Int32?

    func validate() throws {
        try delivery.validate(json: g.json)
        if let forApp, forApp <= 1 { throw ValidationError("--for-app is a process id") }
        if let port, port != 0, !(1024...65_535).contains(port) { throw ValidationError("--port is 0 (automatic) or a port 1024–65535") }
        if lan && noLAN { throw ValidationError("--lan or --no-lan, not both") }
        if let bind, !ServeSettingValues.isBind(bind) { throw ValidationError("--bind is lan, loopback, or this Mac's own addresses separated by commas") }
    }

    /// The settings flags this command gives (the store, the port, the LAN option, where it listens).
    var flags: [String: TOMLValue] {
        var f = configFlags(g)
        if let port { f[SettingKey.uiPort] = .int(port) }
        if lan { f[SettingKey.uiLAN] = .bool(true) }
        if noLAN { f[SettingKey.uiLAN] = .bool(false) }
        if let bind { f[SettingKey.serveBind] = .string(bind) }
        return f
    }

    /// The flags a detached start (and a restart's re-exec, through its argv) passes on.
    var passthrough: [String] {
        var a: [String] = []
        if let port { a += ["--port", String(port)] }
        if lan { a.append("--lan") }
        if noLAN { a.append("--no-lan") }
        if let bind { a += ["--bind", bind] }
        if let forApp { a += ["--for-app", String(forApp)] }
        return a
    }
}

struct UIStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start", abstract: "Start the UI (the default) — or, when one runs for this store, open a new link to it.")
    @OptionGroup var o: UIStartOptions

    func validate() throws { try o.validate() }

    func run() async throws { try await UIRunner(o: o).run() }
}

/// The command's earlier name (`doz ui serve`, before `doz serve` took the word — and 645, before that became `doz ui --lan`).
struct UIServe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "serve", abstract: "The earlier name of doz ui start.", shouldDisplay: false)
    @OptionGroup var o: UIStartOptions

    func validate() throws { try o.validate() }

    func run() async throws {
        if !o.g.json && !o.g.quiet { Out.stderr("doz: `doz ui serve` is now `doz ui start` (or just `doz ui`)\n") }
        try await UIRunner(o: o).run()
    }
}

/// `doz ui restart`: the running UI stops (its pages told it is restarting) and starts again as the doz
/// on your PATH now — after an upgrade, the new one — on the same port (or the one ui.port now names: the
/// open pages follow). Sessions are kept; open terminals reattach by themselves.
struct UIRestart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "restart",
        abstract: "Restart the running UI of this store — the same port (or a changed ui.port), open pages stay signed in and reconnect by themselves.")
    @OptionGroup var g: GlobalOptions

    func run() async throws {
        let store = g.dozableStore
        guard let r = WebControl.requestRestart(store) else {
            throw fail(HostError(.unavailable, WebControl.holderNote(store) ?? "no doz ui is running for \(store.root.path) — start one: doz ui"), g)
        }
        let old: String
        switch r {
        case .failure(let e): throw fail(e, g)
        case .success(let o): old = o
        }
        if !g.json && !g.quiet { Out.stderr("doz ui at \(old) is restarting…\n") }
        // The old one goes (its control socket with it), then the new one answers.
        let end = Date().addingTimeInterval(20)
        var gone = false
        var back: (origin: String, pages: Int)?
        while Date() < end {
            let s = WebControl.requestStatus(store)
            if s == nil { gone = true } else if gone { back = s; break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard let back else {
            throw fail(HostError(.failed, "doz ui did not come back within 20 s — its terminal says why; start it again: doz ui"), g)
        }
        if g.json {
            Out.jsonLine(["origin": back.origin, "previous": old])
        } else {
            Out.stdout("doz ui restarted on \(back.origin)\(back.origin == old ? "" : " (it was \(old) — the pages there say where it went; it opens the dashboard here)")\n")
        }
    }
}

/// `doz ui stop`: the store's running doz ui quits as on Ctrl-C (SIGTERM — its pages are told it stopped). It finds
/// the process by the pid its lock records; a suspended one (Ctrl-Z) is continued first so it can quit.
struct UIStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop",
        abstract: "Stop the running UI of this store (a detached one, or one in another terminal); its open pages say it stopped.")
    @OptionGroup var g: GlobalOptions
    @Flag(name: .customLong("when-unused"), help: "Stop it once no page has been open for a few seconds, instead of now.") var whenUnused = false

    func run() async throws {
        let store = g.dozableStore
        if whenUnused {
            guard let pages = WebControl.requestStopWhenUnused(store) else {
                if !g.quiet { Out.stdout("no doz ui is running for \(store.root.path)\n") }
                return
            }
            if !g.quiet { Out.stdout(pages == 0 ? "doz ui stops in a few seconds (no page is open)\n" : "doz ui stops once its \(pages == 1 ? "open page closes" : "\(pages) open pages close")\n") }
            return
        }
        // 715: the person's word — a published dashboard is not started again by the daemon until doz ui starts it.
        // 800: nor one they had started (it is no longer wanted at login).
        PublishedDashboard.stoppedNow(store)
        guard let pid = WebControl.lockHolder(store) else {
            if !g.quiet { Out.stdout("no doz ui is running for \(store.root.path)\n") }
            return
        }
        if WebControl.processIsStopped(pid) { kill(pid, SIGCONT) }
        guard kill(pid, SIGTERM) == 0 else { throw fail(HostError(.failed, "could not stop doz ui (pid \(pid)): \(String(cString: strerror(errno)))"), g) }
        let end = Date().addingTimeInterval(10)
        while Date() < end, WebControl.lockHolder(store) != nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard WebControl.lockHolder(store) == nil else {
            throw fail(HostError(.failed, "doz ui (pid \(pid)) did not stop within 10 s — kill \(pid)"), g)
        }
        if !g.quiet { Out.stdout("doz ui stopped (pid \(pid))\n") }
    }
}

/// The body of `doz ui start` (and `serve`).
struct UIRunner {
    /// 791 (W-F2): how long nothing is open before a dashboard asked to stop when unused stops.
    static let unusedGrace: Double = 10
    /// 791 (W-F2): the longest a stop's close may take before the process exits anyway (`doz ui stop` waits 10 s).
    static let stopDeadline: Double = 8
    /// 791 (W-F2): how often a dashboard started for an app looks whether the app still runs.
    static let appWatchTick: Double = 2
    /// 800 (D-F17): only Ctrl-C (SIGINT) is a person stopping a dashboard by a signal; SIGTERM and SIGHUP come from a
    /// logout, a shutdown or a closed terminal (and from `doz ui stop`, which records the stop itself first).
    static func signalIsPersonsStop(_ sig: Int32) -> Bool { sig == SIGINT }

    let o: UIStartOptions
    var g: GlobalOptions { o.g }
    var delivery: LinkDelivery { o.delivery }

    func run() async throws {
        let store = g.dozableStore
        guard store.socketPathFits else {
            throw fail(HostError(.unavailable, UnixSocket.Failure.pathTooLong(store.socket.path).localizedDescription), g)
        }
        let env = ProcessInfo.processInfo.environment
        let mode = delivery.openMode(WebSettingsStore(environment: env, flags: o.flags).current)
        let passthrough = o.passthrough
        // 715: a person starting the dashboard lifts an earlier doz ui stop (the daemon keeps a published one running again).
        // 800: and the daemon brings it back after a restart or a lost login — never one started only for the app's window.
        if !o.launched && !o.launchDetached && !o.restarted { PublishedDashboard.startedByPerson(store, forAppOnly: o.forApp != nil) }
        if o.launchDetached {
            // The intermediate: the detached doz ui in a session of its own; its pid on stdout; exit (its parent → launchd).
            let pid = try DetachedLauncher.spawnDetached(
                DetachedLauncher.uiProcessArgs(executable: StableExecutable.path(), store: store.root.path, extra: passthrough),
                log: DetachedLauncher.uiLog(store.root))
            Out.stdout("\(pid)\n")
            return
        }
        // --detach (owner, 2026-10-09: "doz ui runs in the background now?"): the host's double spawn, as doz serve
        // --detach does; this process waits until the detached one answers, then goes on below as for a running UI
        // (which opens the tab — the detached one has no terminal and never opens one itself).
        if o.detach && !o.launched && WebControl.requestStatus(store) == nil {
            let log = DetachedLauncher.uiLog(store.root)
            let pid: pid_t
            do {
                pid = try DetachedLauncher.spawnViaIntermediate(
                    DetachedLauncher.uiIntermediateArgs(executable: StableExecutable.path(), store: store.root.path, extra: passthrough), log: log)
            } catch let e as HostError { throw fail(e, g) }
            var up: (origin: String, pages: Int)?
            let end = Date().addingTimeInterval(20)
            while Date() < end {
                if let s = WebControl.requestStatus(store) { up = s; break }
                if kill(pid, 0) != 0 { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard let up else {
                throw fail(HostError(.unavailable, "doz ui did not start in the background — its log: \(log.path)"), g)
            }
            if !g.quiet && !g.json {
                Out.stdout("doz ui is running in the background (pid \(pid)) on \(up.origin) — its log: \(log.path); stop it: doz ui stop\(g.store.map { " --store \($0)" } ?? "")\n")
                // 645: with the LAN option, where the other browsers reach it and an invite (a terminal only).
                LANDashboard.printDetached(store, invite: !o.noInvite)
            }
            if o.newLink, let url = WebControl.requestRotate(store) { try delivery.deliver(url, g); return }
            if mode != "never" || delivery.printURL, let url = WebControl.requestLink(store) { try delivery.deliver(url, g) }
            return
        }
        // 594 W19: one UI per store — a running one is reused, never a second started; and a tab is
        // opened only when none of its pages is open (owner: "a new web page opening up every time").
        if let running = WebControl.requestStatus(store) {
            // 791 (W-F2): the app that asks takes over a dashboard started for an app (one started by hand: refused).
            if let pid = o.forApp { _ = WebControl.requestAdopt(store, pid: pid) }
            if o.newLink, let url = WebControl.requestRotate(store) {
                if mode == "never" && !delivery.printURL {
                    Out.stdout("doz ui is running at \(running.origin) — every page signed out; open a page: doz ui link\(g.store.map { " --store \($0)" } ?? "")\n")
                } else {
                    try delivery.deliver(url, g)
                    if !g.quiet { Out.stderr("doz ui at \(running.origin): every page's session ended — \(delivery.printURL ? "here is" : "opened") the new link\n") }
                }
                return
            }
            if delivery.printURL || mode == "always" || (mode == "auto" && running.pages == 0), let url = WebControl.requestLink(store) {
                try delivery.deliver(url, g)
                if !g.quiet { Out.stderr("a doz ui is already running for \(store.root.path) — \(delivery.printURL ? "here is" : "opened") a new link to it\n") }
                return
            }
            let pages = running.pages == 1 ? "1 page is open" : "\(running.pages) pages are open"
            Out.stdout("doz ui is already running at \(running.origin) — \(pages)\(mode == "auto" ? "; not opening another (--open does)" : "; doz ui link opens one")\n")
            // 645: asked for the LAN, but the running one is this Mac's only — say how (it is the same process).
            if o.lan, !LANDashboard.isServing(store) {
                Out.stdout("it is not on your network: doz config set ui.lan true, then doz ui restart\n")
            }
            return
        }
        // 605: the kept sessions end as "a new link was made" (their pages are told why), not silently.
        if o.newLink { WebSessionStore.revokeKept(sessions: WebControl.sessionsFile(store), revoked: WebControl.revokedFile(store)) }
        let lockFD: Int32
        do {
            guard let fd = try WebControl.takeLock(store) else {
                throw fail(HostError(.unavailable, WebControl.holderNote(store) ?? "another doz ui is starting for this store — try doz ui link"), g)
            }
            lockFD = fd
        } catch let e as HostError { throw fail(e, g) }
        let assets: WebAssets
        // 714: named for this Mac (the installed app's name, the page's title).
        do { assets = try WebAssets.load().forMac(WebAppName.current(env)) } catch {
            throw fail(HostError(.failed, "the web UI's resources are missing or altered (\(error)) — \(WebAssets.bundleName) must sit beside the doz executable (make install-cli copies it)"), g)
        }
        let data = UIRunner.webData(store, env)
        // 591: the Settings page edits the settings file this process's environment names.
        let settings = WebSettingsStore(environment: env, flags: o.flags)
        // 605 (owner Q10): `ui.port` — 0: 594 W18's reuse (the port this store's last UI had, when free —
        // an open page then reconnects by itself — else the OS's pick, said below); N: exactly N, never a
        // silent move (an installed app belongs to its port). 645: with the LAN option the port is always fixed
        // (`ui.port`, else serve.port — 7443): the LAN's devices, bookmarks and Bonjour belong to it.
        let lan = settings.bool(SettingKey.uiLAN)
        let portChoice = UIRunner.portChoice(settings)
        let configured: Int = if case .fixed(let p) = portChoice { p } else { 0 }
        let remembered = WebControl.rememberedPort(store)
        let server: DozableWebServer
        let lanSide: LANDashboard.Handle?
        if lan {
            // The LAN profile is built in ServeCommand.swift (the dashboard's LAN side) — never in this file.
            let side: LANDashboard.Handle
            do {
                side = try await LANDashboard.bind(store: store, data: data, assets: assets, settings: settings, port: configured,
                                                   launched: o.launched)
            } catch {
                WebControl.cleanUp(store, listenFD: -1, lockFD: lockFD)
                throw fail((error as? HostError) ?? HostError(.unavailable, "\(error)"), g)
            }
            lanSide = side
            server = side.server
        } else {
            lanSide = nil
            let address: WebLoopbackAddress
            if configured != 0 {
                guard let a = WebLoopbackAddress(reusing: configured) else {
                    WebControl.cleanUp(store, listenFD: -1, lockFD: lockFD)
                    throw fail(HostError(.unavailable, "ui.port is \(configured), and \(PortHolder.describe(configured) ?? "another program") listens on 127.0.0.1:\(configured) — stop it, or choose another port: doz config set ui.port N (0 = automatic)"), g)
                }
                address = a
            } else {
                address = WebControl.address(store)
            }
            do {
                server = try await DozableWebServer.bind(data: data, assets: assets, version: DozableCommand.version, settings: settings,
                                                       address: address, fixedPort: configured != 0, sessionsFile: WebControl.sessionsFile(store),
                                                       revokedFile: WebControl.revokedFile(store), operationsFile: WebControl.operationsFile(store))
            } catch {
                WebControl.cleanUp(store, listenFD: -1, lockFD: lockFD)
                throw fail(HostError(.unavailable, "could not listen on 127.0.0.1\(configured != 0 ? ":\(configured)" : ""): \(error)"), g)
            }
        }
        if configured == 0, let remembered, remembered != server.origin.port, !g.json {
            Out.stderr("doz ui: this store's last port, 127.0.0.1:\(remembered), is taken (by \(PortHolder.describe(remembered) ?? "another program")) — listening on 127.0.0.1:\(server.origin.port) instead. A page or an installed app of the old port needs a new link (doz ui link); a fixed port: doz config set ui.port N\n")
        }
        WebControl.rememberPort(store, server.origin.port)
        // 791 (W-F2): started for an app (the menu bar app's `--for-app PID`): watched below.
        if let pid = o.forApp {
            server.startedFor = WebAppOwner.identify(pid)
            if server.startedFor == nil { Out.stderr("doz ui: --for-app \(pid): no such process — started as by hand\n") }
        }
        let fds = ControlFDs(lock: lockFD)
        let flags = o.flags, json = g.json
        let restarter = WebControl.Restarter(check: {
            // Where the new process will listen: ui.port (and 645: ui.lan) as the file says NOW (a flag or variable still wins).
            guard case .fixed(let next) = UIRunner.portChoice(WebSettingsStore(environment: env, flags: flags)), next != server.origin.port else { return nil }
            guard !WebLoopbackAddress.inUse(next) else {
                return "the dashboard's port would be \(next), and \(PortHolder.describe(next) ?? "another program") listens on 127.0.0.1:\(next) — doz ui stays on \(server.origin.port)"
            }
            return nil
        }, restart: {
            // One restart (714: the page's button, `doz ui restart` and the restart after an install may meet).
            guard fds.takeRestart() else { return }
            Task {
                if case .fixed(let next) = UIRunner.portChoice(WebSettingsStore(environment: env, flags: flags)), next != server.origin.port,
                   let to = try? WebOrigin(port: next) {
                    await server.close(.moving(to))
                } else {
                    await server.close(.restarting)
                }
                lanSide?.cleanUp()
                WebControl.cleanUp(store, listenFD: fds.listen, lockFD: fds.lock)
                if !json { Out.stderr("\ndoz ui restarting…\n") }
                UIRunner.reexec(forApp: server.startedFor?.pid)
            }
        })
        let listenFD: Int32
        do { listenFD = try WebControl.serve(store, server: server, restarter: restarter) } catch {
            throw fail(HostError(.unavailable, "could not create \(WebControl.socket(store).path): \(error.localizedDescription)"), g)
        }
        fds.listen = listenFD
        setvbuf(stdout, nil, _IOLBF, 0)
        signal(SIGPIPE, SIG_IGN)
        // 715: published on Tailscale (`doz ui publish tailscale`) — port 80's redirect to the https address, on the
        // loopback port `tailscale serve --http=80` hands plain-http requests to (716: the marker's redirectPort, TCP on
        // 127.0.0.1 — never a unix socket). Only with the LAN option (the published setup). A marker without the port (an
        // older publish) has none until the next publish; a port taken is said, and doctor shows it.
        var redirect: WebPublishRedirect?
        if lanSide != nil, let marker = TailscalePublish.readMarker(store) {
            if let rport = marker.redirectPort {
                do { redirect = try await WebPublishRedirect.start(port: rport, origin: marker.origin) } catch {
                    if !g.json { Out.stderr("doz ui: the redirect from http to \(marker.origin) could not listen on 127.0.0.1:\(rport) (\(error)) — doz doctor says more\n") }
                }
            } else if !g.json {
                Out.stderr("doz ui: the redirect from http to \(marker.origin) has no port yet — run doz ui publish tailscale again\n")
            }
        }
        let redirectNow = redirect
        // One stop, from a signal or (645, the LAN option) serve.sock's `stop` (`doz serve stop`, an earlier client).
        let stopping = StopOnce()
        let foreground = !o.launched
        // 715: Ctrl-C of a dashboard in a terminal is the person's stop too (the daemon does not start it again). 800
        // (D-F17): a SIGTERM or SIGHUP is NOT — that is a logout, a shutdown or a closed terminal, after which the daemon
        // brings the dashboard back; `doz ui stop` records its own stop before it sends SIGTERM.
        let stopAs: @Sendable (_ byPerson: Bool) -> Void = { byPerson in
            guard stopping.first(), !fds.restarting else { return }
            if byPerson { PublishedDashboard.stoppedNow(store) }
            // 791 (W-F2): a stop always ends the process — a close held up (a terminal's last frame to a page that reads
            // nothing, a host call under way) must never leave a dashboard that answers `status` but serves nothing.
            Task.detached {
                try? await Task.sleep(for: .seconds(UIRunner.stopDeadline))
                lanSide?.cleanUp()
                WebControl.cleanUp(store, listenFD: listenFD, lockFD: lockFD)
                Out.stderr("\ndoz ui stopped (its close took over \(Int(UIRunner.stopDeadline)) s)\n")
                Darwin.exit(0)
            }
            Task {
                await redirectNow?.close()
                lanSide?.recordStop()
                await server.close()
                lanSide?.cleanUp()
                WebControl.cleanUp(store, listenFD: listenFD, lockFD: lockFD)
                Out.stderr("\ndoz ui stopped\n")
                Darwin.exit(0)
            }
        }
        let stop: @Sendable () -> Void = { stopAs(foreground) }
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            // 792 (W-F5): which stop it was goes into ui.log — a dashboard that stops while a page is open is then explained.
            src.setEventHandler {
                if !stopping.started {
                    Out.stderr("doz ui: \(sig == SIGINT ? "SIGINT" : sig == SIGTERM ? "SIGTERM" : "SIGHUP") — stopping (\(server.inUse.reasons.isEmpty ? "nothing in use" : server.inUse.reasons.joined(separator: ", ")))\n")
                }
                stopAs(foreground && UIRunner.signalIsPersonsStop(sig))
            }
            src.resume()
            sources.append(src)
        }
        if let lanSide {
            do { try lanSide.serveControl(onStop: stop) } catch {
                await server.close()
                lanSide.cleanUp()
                WebControl.cleanUp(store, listenFD: listenFD, lockFD: lockFD)
                throw fail(HostError(.unavailable, "could not create the LAN's control socket: \(error.localizedDescription)"), g)
            }
            lanSide.announce(json: g.json)
        }
        if g.json {
            Out.jsonLine(["origin": server.origin.value, "store": store.root.path, "pid": String(getpid())]
                         .merging(lanSide.map { ["lan": $0.origins.joined(separator: " ")] } ?? [:]) { a, _ in a })
        } else {
            // The origin, never the link: the link is a key (a browser gets it, or --print-url's TTY).
            Out.stdout("doz ui on \(server.origin.value) — store \(store.root.path)\n")
            if let lanSide { Out.stdout(lanSide.startText()) }
            Out.stdout(o.launched ? "Running detached (pid \(getpid())): doz ui stop stops it. A browser or tab: doz ui link\n"
                                  : "Ctrl-C stops it. Another browser or tab: doz ui link\(g.store.map { " --store \($0)" } ?? "")\n")
        }
        if let lanSide, !g.json, !o.noInvite, !o.restarted, !o.launched { await lanSide.printInvite() }
        let serving = Task { try await server.run() }
        // 714 (like the daemon's restart in place, 693): a dashboard whose program was REPLACED — an install renamed a new
        // file over it, or `brew upgrade` relinked the formula's opt to a new keg — restarts itself as `doz ui restart`
        // does, but only while nothing is open (no page, stream, terminal or operation): nobody is interrupted, and the next
        // page loads the new build. With a page open the page offers Restart dashboard instead.
        if let identity = ExecutableIdentity.of(path: HostLauncher.executablePath) {
            let every = UIRunner.programCheckInterval(env)
            Task.detached {
                while true {
                    try? await Task.sleep(for: .seconds(every))
                    if fds.restarting || stopping.started { return }
                    let stable = StableExecutable.path(for: identity.path)
                    // 791 (W-F2): asked to stop when unused, it stops rather than restart (a restart would forget it).
                    guard !server.stopWhenUnused, UIRunner.programReplaced(identity, stable: stable), server.isIdle,
                          restarter.check() == nil else { continue }
                    if !json { Out.stderr("doz ui: a new doz was installed at \(stable) and no page is open — restarting from it\n") }
                    restarter.restart()
                    return
                }
            }
        }
        // 791 (W-F2): asked to stop once unused (`doz ui stop --when-unused`): it stops when nothing has been in use for
        // `unusedGrace` seconds — a page reloading or reconnecting in between keeps it (`DozableWebServer.watchUnused`).
        // 791 (W-F2): started for an app — once it is gone (quit, killed, crashed), stop when unused, as its quit asks.
        server.onAppGone = { owner in
            Out.stderr("doz ui: \(owner.app) (pid \(owner.pid)), which this dashboard was started for, is gone — stopping once nothing is in use\n")
        }
        let appWatch = server.watchApp(tick: UIRunner.appWatchTick, cancelled: { fds.restarting || stopping.started })
        let unused = server.watchUnused(grace: UIRunner.unusedGrace, cancelled: { fds.restarting || stopping.started }) {
            if !json { Out.stderr("doz ui: nothing is in use — stopping, as asked\n") }
            stop()
        }
        // 611: doz ui looks for an update when it starts (whatever the day's check said), then once a day while it runs;
        // the dashboard's banner reads what was found (UpdateChecker.remembered) — the page never asks the network.
        Task.detached {
            var force = true
            while true {
                let ctx = UpdateContext.current(version: DozableCommand.version, executable: HostLauncher.executablePath)
                if ctx.disabledReason(manual: false) == nil { _ = await UpdateChecker.check(ctx, force: force) }
                force = false
                try? await Task.sleep(nanoseconds: UInt64(UpdateChecker.interval * 1_000_000_000))
            }
        }
        // 594 W19: a page left open by the last doz ui reconnects by itself (same port, same session)
        // within a second or two — then no new tab: it is told this UI restarted. Otherwise one tab.
        // 605: after `doz ui restart` never a tab or a printed link — the open pages come back by themselves.
        if o.restarted, let remembered, remembered != server.origin.port {
            // The pages of the old port were told where doz ui went; a browser rule keeps them from
            // following by themselves — so open the dashboard here (as doz ui does with no page open).
            if mode == "never" {
                if !g.json { Out.stdout("restarted on another port — the open pages cannot follow it: doz ui link opens one here\n") }
            } else {
                try delivery.deliver(server.launchURL, g)
                if !g.json { Out.stdout("restarted on another port — opened the dashboard there (the old pages say where it went)\n") }
            }
        } else if o.restarted {
            if await server.waitForPage(seconds: 6) {
                server.tellPages("doz ui restarted — \(DozableCommand.version)")
                if !g.json { Out.stdout("restarted — the open pages reconnected\n") }
            }
        } else if delivery.printURL {
            try delivery.deliver(server.launchURL, g)
        } else if mode == "always" {
            try delivery.deliver(server.launchURL, g)
        } else if mode == "never" {
            if !g.json { Out.stdout("Not opening a browser (ui.open_browser = never, or --no-open): doz ui link opens a page.\n") }
        } else if await server.hasSessions(), await server.waitForPage(seconds: 2.5) {
            server.tellPages("doz ui restarted — \(DozableCommand.version)")
            if !g.json { Out.stdout("reconnected to the open page — no new tab (doz ui --open opens one)\n") }
        } else {
            try delivery.deliver(server.launchURL, g)
        }
        do { try await serving.value } catch {
            if !fds.restarting {
                lanSide?.cleanUp()
                WebControl.cleanUp(store, listenFD: listenFD, lockFD: lockFD)
                throw fail(HostError(.failed, "the UI server stopped: \(error)"), g)
            }
        }
        // 605: the listener closed for `doz ui restart` — the restart replaces this process (exec); never
        // return (that would exit before it does). Nor while a stop is under way (it exits by itself).
        while fds.restarting || stopping.started { try? await Task.sleep(for: .seconds(1)) }
        withExtendedLifetime((sources, lanSide, redirect, unused, appWatch)) {}
    }

    /// 714: how often a running dashboard looks at its program (60 s; a guarded test run may set
    /// `DOZ_TEST_UI_PROGRAM_CHECK` to 1–600 seconds).
    static func programCheckInterval(_ env: [String: String]) -> Double {
        if TestSafety.guarded(env), let s = env["DOZ_TEST_UI_PROGRAM_CHECK"].flatMap(Double.init), (1...600).contains(s) { return s }
        return 60
    }

    /// 714: this dashboard's program was replaced by a NEW FILE that is there now — renamed over its path, or the stable
    /// path (`opt`) names another file (also once `brew cleanup` deleted the old keg). Never for a file overwritten in
    /// place (it may be half written), nor when nothing is at the stable path.
    static func programReplaced(_ identity: ExecutableIdentity, stable: String) -> Bool {
        let stableNow = stable == identity.path ? nil : ExecutableIdentity.of(path: stable)
        switch identity.change(now: ExecutableIdentity.of(path: identity.path), stableNow: stableNow) {
        case .replaced?: return ExecutableIdentity.of(path: stable) != nil
        case .removed?: return stableNow != nil
        default: return false
        }
    }

    /// 645: the dashboard's port as these settings decide it (`ui.port`, `ui.lan`, `serve.port`).
    static func portChoice(_ settings: WebSettingsStore) -> WebDashboardPort {
        WebDashboardPort.resolve(uiPort: settings.int(SettingKey.uiPort), lan: settings.bool(SettingKey.uiLAN),
                                 servePort: settings.int(SettingKey.servePort))
    }

    /// The dashboard's data source (shared by doz ui and doz serve).
    static func webData(_ store: DozableStore, _ env: [String: String]) -> HostWebData {
        // 594: a TEST seam (the headless-browser probes): the UI then never looks at the Mac's Claude
        // Code login (no keychain read, no `claude --version`) — the wizard shows "not signed in".
        let probeClaude = env["DOZ_TEST_NO_MAC_LOGIN"] != "1"
        let data = HostWebData(store: store, version: DozableCommand.version, macLogin: {
            // 594: the onboarding wizard's account step — is Claude Code signed in on this Mac (read-only).
            probeClaude && ClaudeLoginStatus.check(configDir: nil, keychain: SystemKeychain(), probeBinary: false).state == .signedIn
        }, installed: {
            // 714: the doz installed now. Not in a process stamped as another build (DOZ_TEST_VERSION): it would compare a
            // pretend version with a real file.
            DozableCommand.testVersion(env["DOZ_TEST_VERSION"]) == nil ? StableExecutable.installedVersion() : nil
        }) {
            Doctor.checks(store: store, claude: probeClaude).map { WebDoctorCheck(check: $0.check, status: $0.status.rawValue, detail: $0.detail) }
        }
        // 599f: the New Sandbox wizard reads project files with the CLI's own parser (Yams stays here).
        WebProjectFiles.install { text, file in try DozableProject.parse(text, file: file) }
        // The space view's plan: the space file read with the CLI's own resolver (Yams stays here), then `workspace-up-plan`.
        // The workspace drawn: a space file in the renderer's words (Dozable's places and feeds translated), read here.
        WebSpace.installPictureReader { text in SpaceDashboardPlan.picture(text) }
        data.spacePlanner = { store, workspace, text, send in try await SpaceDashboardPlan.plan(store: store, workspace: workspace, text: text, send: send) }
        // 782: a workspace from a template — its files written and planned here (the CLI's resolver), then up.
        WebTemplates.installMaker { q, send in
            try JSONValue(encoding: try await WorkspaceTemplateMaker.make(id: q.template, name: q.workspace, manager: q.manager, folder: q.folder,
                                                                          confirmed: q.actsAsYou, store: store, send: send))
        }
        return data
    }

    /// The control socket's and the lock's descriptors, for the restart (the socket's is known only
    /// once it listens).
    final class ControlFDs: @unchecked Sendable {
        var listen: Int32 = -1
        /// `doz ui restart` is under way: the server's end is not the command's.
        var restarting = false
        let lock: Int32
        private let mutex = NSLock()
        init(lock: Int32) { self.lock = lock }
        /// Marks the restart under way; false when one already is.
        func takeRestart() -> Bool { mutex.withLock { defer { restarting = true }; return !restarting } }
    }

    /// 605: become `doz ui start` again — the same arguments (but never a tab, a printed link or a new
    /// link), through the PATH when started by name, so an upgrade's new `doz` is the one that runs.
    /// The same process (pid, terminal); every descriptor but stdin/stdout/stderr is closed by the exec.
    static func reexec(forApp: Int32? = nil) -> Never {
        let args = restartArguments(CommandLine.arguments, executable: HostLauncher.executablePath, forApp: forApp)
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { signal(sig, SIG_DFL) }
        fflush(stdout)
        fflush(stderr)
        for fd in 3..<max(3, Int32(getdtablesize())) { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var cargs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        execvp(args[0], &cargs)
        Out.stderr("doz ui could not restart itself (\(String(cString: strerror(errno)))) — start it again: doz ui\n")
        Darwin.exit(1)
    }

    /// The argv `reexec` runs (pure, for the tests). 714: the program is the doz INSTALLED NOW — a doz ui started by a
    /// path (a detached one always is) runs `StableExecutable.path(for: executable)` again: for a Homebrew keg the
    /// formula's `opt` link, so a restart after `brew upgrade` runs the new keg, not the one this process came from (the
    /// owner's dashboard stayed 0.51.8 through two upgrades); a `make install-cli` or tarball install keeps its own path
    /// (its folder is swapped in place). Started by name (`doz`), it is looked up through the PATH as before.
    /// 791 (W-F2): `forApp` — the app it watches NOW (an adoption may have moved it): any `--for-app` of the argv is
    /// replaced by it, or dropped when it has none.
    static func restartArguments(_ argv: [String], executable: String, forApp: Int32? = nil) -> [String] {
        var args = argv
        if let p = args.first, p.contains("/") { args[0] = StableExecutable.path(for: executable) }
        args.removeAll { ["--open", "--print-url", "--new-link", "--restarted"].contains($0) }
        while let i = args.firstIndex(of: "--for-app") { args.removeSubrange(i..<min(i + 2, args.count)) }
        args.removeAll { $0.hasPrefix("--for-app=") }
        if let forApp { args += ["--for-app", String(forApp)] }
        if let i = args.firstIndex(of: "ui") {
            if i + 1 < args.count, args[i + 1] == "start" || args[i + 1] == "serve" { args[i + 1] = "start" } else { args.insert("start", at: i + 1) }
        } else if let i = args.firstIndex(of: "serve") {
            // 645: the `doz serve` alias = `doz ui start --lan`.
            args[i] = "ui"
            if i + 1 < args.count, args[i + 1] == "start" { } else { args.insert("start", at: i + 1) }
            if !args.contains("--lan") { args.append("--lan") }
        }
        args.append("--restarted")
        return args
    }
}

/// 605: which program listens on a loopback port (for "it is taken by …") — `lsof`, read-only.
enum PortHolder {
    static func describe(_ port: Int) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var pid: String?, name: String?
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("p"), pid == nil { pid = String(line.dropFirst()) }
            if line.hasPrefix("c"), name == nil { name = String(line.dropFirst()) }
        }
        guard let pid else { return nil }
        return "\(name ?? "a program") (pid \(pid))"
    }
}

struct UILink: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "link",
        abstract: "A new one-use link to the running UI of this store (opened, or printed with --print-url).")
    @OptionGroup var g: GlobalOptions
    @OptionGroup var delivery: LinkDelivery
    @Flag(name: .long, help: "First end every signed-in page's session (each is told to use the new link).") var rotate = false
    /// 791 (DASH-WINDOW): the menu bar app's own window signs in with this — the link written into a PIPE only (never a
    /// terminal, a file or --json): the app's, which loads it in its window and never logs, keeps or shows it.
    @Flag(name: .customLong("to-app"), help: .hidden) var toApp = false

    func validate() throws {
        if toApp {
            if delivery.open || delivery.noOpen || delivery.printURL || rotate || g.json { throw ValidationError("--to-app goes alone") }
            if !Self.stdoutIsPipe() { throw ValidationError("--to-app writes only into a pipe (the menu bar app's) — the link is a key to the UI") }
            return
        }
        try delivery.validate(json: g.json)
        if delivery.noOpen && !delivery.printURL { throw ValidationError("doz ui link hands a link over: --no-open would drop it (--print-url prints it)") }
    }

    /// stdout is a pipe (a FIFO) — never a terminal or a file.
    static func stdoutIsPipe() -> Bool {
        var st = stat()
        guard fstat(STDOUT_FILENO, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFIFO
    }

    func run() async throws {
        guard let url = rotate ? WebControl.requestRotate(g.dozableStore) : WebControl.requestLink(g.dozableStore) else {
            throw fail(HostError(.unavailable, WebControl.holderNote(g.dozableStore) ?? "no doz ui is running for \(g.dozableStore.root.path) — start one: doz ui"), g)
        }
        if toApp {
            Out.stdout(url.absoluteString + "\n")
            return
        }
        try delivery.deliver(url, g)
    }
}
#endif
