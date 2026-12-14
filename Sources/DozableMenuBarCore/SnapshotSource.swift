import Foundation

/// The copy of this app on disk at a bundle's path: its Info.plist read again (an install swaps the bundle by rename, so
/// a running copy's own `Bundle.main` keeps the version it started with).
public enum AppOnDisk {
    public static func version(bundlePath: String) -> String? {
        let plist = (bundlePath as NSString).appendingPathComponent("Contents/Info.plist")
        guard let d = FileManager.default.contents(atPath: plist),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        return p["CFBundleShortVersionString"] as? String
    }
}

/// Gathers a `Snapshot` by running doz, and runs the menu's actions. Used by the menu (on a background queue, one
/// command at a time) and by `--dump-menu` / `--run-action`.
///
/// Per refresh: the locator's `stat`s, then `doz daemon status --json`. `doz --version` and `doz app status --json` run
/// only when the doz file (or the VERSION beside it) is a different file than last time — a refresh after an upgrade sees
/// the new version at once, and the steady state costs one process.
public final class SnapshotSource: @unchecked Sendable {
    public let locator: DozLocator
    public let runner: CommandRunning
    public let appVersion: String?
    /// Start at Login: SMAppService (the recording one in a test run), launchd's look, and whether this copy may hold a
    /// login item where it runs. nil: the menu has no login row and the login actions do nothing.
    public let login: LoginContext?
    /// The version of the copy on disk at this app's own place (`AppOnDisk.version`; nil: not looked at).
    public let installedAppVersion: (@Sendable () -> String?)?
    /// Which app this is: the dev flavour refuses Start at Login and `doz app install`, whatever asks.
    public let flavour: MenuBarFlavour
    /// 791 (W-F2): this app's process id — every dashboard it starts is started `--for-app` it (the dashboard stops once
    /// the app is gone and no page is open), and one started for an earlier run is adopted. nil (`--run-action`, the
    /// tests): no flag, as before.
    public let appPid: Int32?
    private let lock = NSLock()
    private var cache: (path: String, ids: [FileIdentity], version: String?, bundled: String?)?

    public struct LoginContext: Sendable {
        public var service: LoginItemService
        public var look: LaunchdLook
        public var stablePlace: Bool
        public var loadedWait: TimeInterval
        /// 791.B4: where Open Menu at Login's choice is kept (nil: nothing is chosen or registered by itself).
        public var openAtLogin: OpenAtLoginPreference?
        public init(service: LoginItemService, look: LaunchdLook, stablePlace: Bool, loadedWait: TimeInterval = LoginItemFlow.loadedWait,
                    openAtLogin: OpenAtLoginPreference? = nil) {
            self.service = service; self.look = look; self.stablePlace = stablePlace; self.loadedWait = loadedWait
            self.openAtLogin = openAtLogin
        }
    }

    public init(locator: DozLocator, runner: CommandRunning, appVersion: String?, login: LoginContext? = nil,
                installedAppVersion: (@Sendable () -> String?)? = nil, flavour: MenuBarFlavour = .release, appPid: Int32? = nil) {
        self.locator = locator; self.runner = runner; self.appVersion = appVersion; self.login = login
        self.installedAppVersion = installedAppVersion; self.flavour = flavour; self.appPid = appPid
    }

    /// 791 (W-F2): `command`, started for this app when it starts a dashboard and doz knows `--for-app` (`version`).
    func forApp(_ command: DozCommand, version: String?) -> DozCommand {
        guard let appPid, command.startsDashboard, MenuBarApp.supportsAppWatch(version) else { return command }
        return command.forApp(appPid)
    }

    /// What the dev flavour answers an action it never takes.
    public static let devRefusal = "Updating the menu bar app is \(MenuBarFlavour.notInDev)"

    /// The login row's state (SMAppService's status is a local look — no process).
    func loginSnapshot() -> LoginSnapshot? {
        login.map { LoginSnapshot(service: $0.service.state(), stablePlace: $0.stablePlace) }
    }

    /// The menu's state now. `busy` and `lastError` are the caller's to fill. `workspaces`: also run
    /// `doz workspace ls --json` (a doz new enough for the section only) — the menu asks while it is open, not every
    /// closed-menu refresh (nothing shows the list then).
    public func snapshot(workspaces: Bool = true) -> Snapshot {
        let onDisk = installedAppVersion?()
        guard let doz = locator.locate() else {
            return Snapshot(doz: .missing, appVersion: appVersion, login: loginSnapshot(), installedAppVersion: onDisk, flavour: flavour)
        }
        let ids = FileIdentity.ofDoz(doz)
        let cached: (version: String?, bundled: String?)? = lock.withLock {
            guard let c = cache, c.path == doz, c.ids == ids, !ids.isEmpty else { return nil }
            return (c.version, c.bundled)
        }
        var version = cached?.version
        var bundled = cached?.bundled
        if cached == nil {
            let r = runner.run(.version, doz: doz)
            version = r.ok ? Self.parseVersion(r.stdout) : nil
            let a = runner.run(.appStatus, doz: doz)
            bundled = a.ok ? DozAppStatus.decode(a.stdout)?.bundled?.version : nil
            lock.withLock { cache = (doz, ids, version, bundled) }
        }
        var s = Snapshot(doz: .found(path: doz, version: version), appVersion: appVersion, bundledAppVersion: bundled, login: loginSnapshot(),
                         installedAppVersion: onDisk, flavour: flavour)
        let r = runner.run(.status, doz: doz)
        if r.timedOut { s.statusProblem = "doz did not answer within \(Int(DozCommand.status.timeout)) seconds" }
        else if r.exit != 0 { s.statusProblem = "doz daemon status failed (\(Self.failure(r)))" }
        else if let st = DozStatus.decode(r.stdout) { s.status = st }
        else { s.statusProblem = "doz's answer could not be read" }
        if workspaces, MenuBarApp.supportsWorkspaces(version) {
            let w = runner.run(.workspaces, doz: doz)
            s.workspaces = w.ok ? DozWorkspaceListing.decode(w.stdout) : nil
        }
        // 879: the sessions — read with the workspaces (while the menu is open), by a doz with the session picker.
        if workspaces, MenuBarApp.supportsSessions(version) {
            let r = runner.run(.sessions, doz: doz)
            s.sessions = r.ok ? DozSessionListing.decode(r.stdout) : nil
        }
        return s
    }

    /// 879: the script a terminal runs for Open in Terminal (`session`) or Sessions… (nil: the picker), written into
    /// `directory` — this app's doz, with the dev flavour's settings and store. The AppKit layer opens it.
    public func terminalScript(session: SessionRef?, directory: URL = FileManager.default.temporaryDirectory,
                               env: [String: String] = ProcessInfo.processInfo.environment) -> (url: URL?, error: String?) {
        if let session, !SessionRef.isValid(place: session.place, name: session.name) { return (nil, "Not a session's name") }
        guard let doz = locator.locate() else { return (nil, "doz is not installed") }
        guard let text = TerminalLaunch.script(doz: doz, arguments: TerminalLaunch.attachArguments(session),
                                               environment: flavour.childEnvironment(env: env)) else {
            return (nil, "Could not open a terminal: doz's path cannot be used")
        }
        do { return (try TerminalLaunch.write(text, in: directory), nil) } catch {
            return (nil, "Could not open a terminal: \(error.localizedDescription)")
        }
    }

    /// Forget the cached version (the next snapshot asks doz again).
    public func invalidate() { lock.withLock { cache = nil } }

    /// Run `action`'s doz command (`workspace`: the one a workspace's action is for). nil: done; else what to show (one line).
    public func perform(_ action: MenuAction, workspace: String? = nil) -> String? {
        switch action {
        case .loginOn, .loginOff, .loginSettings, .appLoginOn, .appLoginOff: return performLogin(action).error
        default: break
        }
        if action.needsWorkspace, action.command(workspace: workspace) == nil { return "Not a workspace's name" }
        guard let command = action.command(workspace: workspace) else { return nil }
        // `doz app install` puts an app in Applications: never from the dev build, even if something asks.
        if flavour.isDev, action == .updateApp { return Self.devRefusal }
        guard let doz = locator.locate() else { return "doz is not installed" }
        // 791 (W-F2): Open in Browser and a workspace's Open start a dashboard too: for this app (the version doz said).
        var version: String? = nil
        if appPid != nil, command.startsDashboard {
            version = lock.withLock { cache?.version } ?? { let v = runner.run(.version, doz: doz); return v.ok ? Self.parseVersion(v.stdout) : nil }()
        }
        let r = runner.run(forApp(command, version: version), doz: doz)
        if r.ok { return nil }
        let what: String
        switch action {
        case .start: what = "Start failed"
        case .stop: what = "Stop failed"
        case .restart: what = "Restart failed"
        case .dashboard, .openInBrowser: what = "Could not open the dashboard"
        case .updateApp: what = "Could not update the menu bar app"
        case .openWorkspace, .allWorkspaces: what = "Could not open the dashboard"
        case .sleepWorkspace: what = "Sleep failed"
        case .wakeWorkspace: what = "Wake failed"
        case .installHelp, .quit, .loginOn, .loginOff, .loginSettings, .appLoginOn, .appLoginOff, .restartApp, .openSession, .sessionPicker:
            what = "Failed"
        }
        if r.timedOut { return "\(what): doz did not finish within \(Int(command.timeout)) seconds" }
        // The dashboard's output is never read: only its exit status is known.
        if command.output == .capture, let m = Self.errorMessage(r.stdout) { return "\(what): \(m)" }
        return "\(what) (\(Self.failure(r)))"
    }

    // MARK: 791 (DASH-WINDOW) — the app's own window

    /// Where the dashboard runs, for the window: `doz ui status --json`; when none runs, `doz ui --detach --no-open` and
    /// a look again (up to `wait` seconds). `started`: the app's own — this call started it, or (W-F2) it was started for
    /// an app and this app adopted it (`--for-app` against the running one). One started by hand is never the app's.
    /// Called only with a doz of `minimumDozForWindow`, which knows `--for-app` (`minimumDozForAppWatch`).
    public func dashboardForWindow(wait: TimeInterval = 20, poll: TimeInterval = 0.25) -> (origin: String?, started: Bool, error: String?) {
        guard let doz = locator.locate() else { return (nil, false, "doz is not installed") }
        func look() -> (DashboardRouting.UIStatus?, String?) {
            let r = runner.run(.uiStatus, doz: doz)
            if r.timedOut { return (nil, "doz did not answer within \(Int(DozCommand.uiStatus.timeout)) seconds") }
            guard r.ok else { return (nil, "doz ui status failed (\(Self.failure(r)))") }
            guard let st = DashboardRouting.uiStatus(r.stdout) else { return (nil, "doz's answer could not be read") }
            return (st, nil)
        }
        let (first, problem) = look()
        if let problem { return (nil, false, problem) }
        if let st = first, st.running {
            guard let o = st.origin.flatMap(DashboardRouting.dashboardOrigin) else { return (nil, false, "doz ui runs at an address this window does not open") }
            return (o, adoptIfStartedForAnApp(st, doz: doz), nil)
        }
        let r = runner.run(appPid.map { DozCommand.uiStartQuiet.forApp($0) } ?? .uiStartQuiet, doz: doz)
        if r.timedOut { return (nil, false, "the dashboard did not start within \(Int(DozCommand.uiStartQuiet.timeout)) seconds") }
        guard r.ok else { return (nil, false, "the dashboard did not start (\(Self.failure(r)))") }
        let end = Date().addingTimeInterval(wait)
        repeat {
            if let st = look().0, st.running, let o = st.origin.flatMap(DashboardRouting.dashboardOrigin) { return (o, true, nil) }
            Thread.sleep(forTimeInterval: poll)
        } while Date() < end
        return (nil, true, "the dashboard started but did not answer within \(Int(wait)) seconds")
    }

    /// A one-use link for the window (`doz ui link --to-app`, into this process's pipe). Never logged, never shown.
    public func dashboardLink(origin: String) -> (link: URL?, error: String?) {
        guard let doz = locator.locate() else { return (nil, "doz is not installed") }
        let r = runner.run(.uiLinkToApp, doz: doz)
        if r.timedOut { return (nil, "doz did not give a sign-in link within \(Int(DozCommand.uiLinkToApp.timeout)) seconds") }
        guard r.ok else { return (nil, "doz gave no sign-in link (\(Self.failure(r)))") }
        guard let u = DashboardRouting.link(fromOutput: r.stdout, origin: origin) else { return (nil, "doz's sign-in link was not for this dashboard") }
        return (u, nil)
    }

    /// 791 (W-F2): a running dashboard started for an app (`startedFor` — only a doz that knows `--for-app` says it) is
    /// this app's: one started for an earlier run is adopted (`doz ui --detach --no-open --for-app PID` against the running
    /// one moves its watch here). Answers whether it is this app's now. Started by hand (no `startedFor`): never.
    func adoptIfStartedForAnApp(_ st: DashboardRouting.UIStatus, doz: String) -> Bool {
        guard let appPid, let owner = st.startedFor else { return false }
        if owner.pid == appPid { return true }
        return runner.run(DozCommand.uiStartQuiet.forApp(appPid), doz: doz).ok
    }

    /// 791 (W-F2): at the app's launch — a dashboard an earlier run started (for it) is adopted, so its watch follows this
    /// process and this app stops it at quit. Answers whether one was. Nothing runs for a dashboard started by hand.
    @discardableResult
    public func adoptDashboardAtLaunch() -> Bool {
        guard appPid != nil, let doz = locator.locate() else { return false }
        let r = runner.run(.uiStatus, doz: doz)
        guard r.ok, let st = DashboardRouting.uiStatus(r.stdout), st.running, st.startedFor != nil else { return false }
        return adoptIfStartedForAnApp(st, doz: doz)
    }

    /// At quit: the app's own dashboard is handed to its own idle stop (`doz ui stop --when-unused`) — it stops once no
    /// page of it is open, at once when none is (the app's window has closed first). The app's own: started for THIS
    /// process (`startedFor`, W-F2 — whichever way the app started it: its window, Open in Browser, a workspace's Open),
    /// or the one at `origin` this run started (a doz that does not say `startedFor`). One someone started by hand is
    /// never stopped. Answers whether it was handed over. (The dashboard watches the app as well: a kill or a crash, which
    /// never reaches this, stops it the same way.)
    @discardableResult
    public func stopDashboardIfOurs(origin: String?) -> Bool {
        guard let doz = locator.locate() else { return false }
        let r = runner.run(.uiStatus, doz: doz)
        guard r.ok, let st = DashboardRouting.uiStatus(r.stdout), st.running else { return false }
        let forThisApp = appPid != nil && st.startedFor?.pid == appPid
        let startedHere = origin != nil && st.startedFor == nil && st.origin.flatMap(DashboardRouting.dashboardOrigin) == origin
        guard forThisApp || startedHere else { return false }
        return runner.run(.uiStopWhenUnused, doz: doz).ok
    }

    /// Start at Login's clicks, step by step (`--run-action login-on|login-off` prints the steps).
    public func performLogin(_ action: MenuAction) -> LoginOutcome {
        // The dev flavour registers nothing with the system — refused before any step, any doz command.
        if flavour.isDev { return LoginOutcome(steps: [], error: RefusingLoginItemService.refusal, needsApproval: false) }
        guard let login else { return LoginOutcome(steps: [], error: "Start at Login is not available here", needsApproval: false) }
        switch action {
        case .loginOn:
            let o = LoginItemFlow.turnOn(service: login.service, look: login.look, runner: runner, doz: locator.locate(), wait: login.loadedWait)
            // It registered the app too: the menu comes back at login, and that is now the choice.
            if login.service.state().mainApp.registered { login.openAtLogin?.set(.on) }
            return o
        case .loginOff:
            var o = LoginItemFlow.turnOff(service: login.service, runner: runner, doz: locator.locate())
            // 791.B4: Start at Login is the daemon's; the menu still comes back at login while that is the choice.
            if OpenAtLogin.afterStartAtLoginOff(choice: login.openAtLogin?.choice()), login.stablePlace {
                o.steps += login.service.registerApp().lines
            }
            return o
        case .appLoginOn, .appLoginOff:
            guard login.stablePlace else { return LoginOutcome(steps: [], error: "Open Menu at Login needs the copy in Applications (doz app install)", needsApproval: false) }
            let r = action == .appLoginOn ? login.service.registerApp() : login.service.unregisterApp()
            if r.error == nil { login.openAtLogin?.set(action == .appLoginOn ? .on : .off) }
            let st = login.service.state()
            let wait = action == .appLoginOn && st.mainApp == .requiresApproval
            return LoginOutcome(steps: r.lines, error: r.error.map { "Could not change Open Menu at Login: \($0)" }
                                ?? (wait ? "Open Menu at Login needs your approval in System Settings › Login Items" : nil), needsApproval: wait)
        case .loginSettings:
            return LoginOutcome(steps: login.service.openSystemSettings(), error: nil, needsApproval: true)
        default:
            return LoginOutcome(steps: [], error: nil, needsApproval: false)
        }
    }

    /// 791.B4: at the app's launch — the menu comes back at login by default (`OpenAtLogin.atLaunch`). The steps taken.
    @discardableResult
    public func openAtLoginAtLaunch() -> [String] {
        guard let login, let pref = login.openAtLogin else { return [] }
        switch OpenAtLogin.atLaunch(choice: pref.choice(), mainApp: login.service.state().mainApp, stablePlace: login.stablePlace, isDev: flavour.isDev) {
        case .none: return []
        case .remember(let c):
            pref.set(c)
            return ["remembered Open Menu at Login \(c.rawValue)"]
        case .register:
            let r = login.service.registerApp()
            if r.error == nil { pref.set(.on) }
            return r.lines
        }
    }

    static func failure(_ r: CommandResult) -> String {
        if let e = r.launchError { return "could not run doz: \(e)" }
        return "exit \(r.exit.map(String.init) ?? "?")"
    }

    /// doz's `--version`: one version line.
    static func parseVersion(_ d: Data) -> String? {
        let t = String(decoding: d.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return DozVersion(t) != nil ? t : nil
    }

    /// doz's `--json` failure, `{"error": {"code", "message"}}`: its message, one line, at most 200 characters.
    static func errorMessage(_ d: Data) -> String? {
        struct E: Decodable { struct Inner: Decodable { var message: String? }; var error: Inner? }
        guard let m = (try? JSONDecoder().decode(E.self, from: d))?.error?.message else { return nil }
        let line = m.split(whereSeparator: \.isNewline).first.map(String.init) ?? m
        return line.count > 200 ? String(line.prefix(199)) + "…" : line
    }
}
