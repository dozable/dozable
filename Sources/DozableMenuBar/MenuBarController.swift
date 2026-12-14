import AppKit
import DozableMenuBarCore
import os

/// Start the menu: an accessory app (no Dock icon, no main window) with one status item. Never returns.
@MainActor
func runMenuBarApp(source: SnapshotSource, flavour: MenuBarFlavour) -> Never {
    let app = NSApplication.shared
    ensureSingleInstance()
    app.setActivationPolicy(.accessory)
    let controller = MenuBarController(source: source, flavour: flavour)
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
    exit(0)
}

/// 791 (W-F1): one copy at a time — a second launch brings the first forward and exits; the copy "Restart to Update"
/// opened waits for the one it replaces to quit (`SingleInstance`).
@MainActor
func ensureSingleInstance() {
    let me = ProcessInfo.processInfo.processIdentifier
    let id = Bundle.main.bundleIdentifier ?? MenuBarApp.bundleIdentifier
    func others() -> [Int32] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me && !$0.isTerminated }
            .map(\.processIdentifier)
    }
    switch SingleInstance.decide(others: others(), replacing: SingleInstance.replacing(ProcessInfo.processInfo.environment)) {
    case .run:
        return
    case .activateAndExit(let pid):
        NSRunningApplication(processIdentifier: pid)?.activate()
        exit(0)
    case .waitFor(let pid):
        let end = Date().addingTimeInterval(SingleInstance.replaceWait)
        while Date() < end, others().contains(pid) { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        if !others().isEmpty { exit(0) }
    }
}

/// The status item and its menu — AppKit's `NSStatusItem` + `NSMenu`, drawn from `MenuModel.items(for:)` (pure, in
/// DozableMenuBarCore). This layer only draws the model and runs the chosen action.
///
/// Refresh: with the menu closed, every 60 s, at wake, and after every action; while it is open, at once and then every
/// 2 s (a timer in the common run-loop modes, so it ticks while the menu tracks). A refresh runs on its own serial
/// queue (a tick that comes while one runs is skipped); a person's action on another (791.B3: a click is never lost
/// behind a refresh), one at a time through `MenuJobGate` — a click while one runs is told so, and a job past its
/// deadline frees the menu and says what did not finish.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate, NSApplicationDelegate {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let source: SnapshotSource
    private let flavour: MenuBarFlavour
    private let queue = DispatchQueue(label: "com.dozable.app.doz")
    /// 791.B3: a person's actions run here, never behind a refresh.
    private let actionQueue = DispatchQueue(label: "com.dozable.app.doz.action")
    private var refreshing = false
    private var gate = MenuJobGate()
    /// 791 (DASH-WINDOW): the dashboard's own window, and the dashboard this app started for it (stopped at quit when
    /// no other page is open; one started by hand is never stopped).
    private lazy var dashboard = DashboardWindowController(flavour: flavour)
    private var startedDashboard: String?
    /// The longest a window open may take (a start of the dashboard, a sign-in) before the menu is free again.
    static let windowJobSeconds: TimeInterval = 90
    private var snapshot: Snapshot
    private var busy: Snapshot.Busy?
    private var busyWorkspace: String?
    private var menuOpen = false
    private var lastError: String?
    private var closedTimer: Timer?
    private var openTimer: Timer?
    private var appearanceWatch: NSKeyValueObservation?
    /// 804 (D-F21): what the button shows now — the icon is set only when this changes. Setting the image (or title) lays
    /// the status item out again, which posts `effectiveAppearance` to the observer above even when nothing changed: a
    /// redraw on every notice was a loop that held a core at ~99% in Auto Layout.
    private var shownIcon: String?

    static let closedInterval: TimeInterval = 60
    static let openInterval: TimeInterval = 2

    init(source: SnapshotSource, flavour: MenuBarFlavour) {
        self.source = source
        self.flavour = flavour
        // 802: the icon is wider than it is tall (its width is the file's), and the dev flavour's "DEV" badge sits beside it.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        snapshot = Snapshot(doz: .missing, appVersion: source.appVersion, flavour: flavour)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        // 802: the coloured icon is drawn for the menu bar's appearance — redrawn when it changes (a dark/light switch,
        // a wallpaper that turns the menu bar dark).
        appearanceWatch = statusItem.button?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.drawIcon() } }
        }
        draw()
        refresh()
        let t = Timer(timeInterval: Self.closedInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        closedTimer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: refresh

    /// `workspaces`: also `doz workspace ls` — while the menu is open (and after an action); a closed-menu refresh keeps
    /// the last list (nothing shows it then).
    private func refresh(workspaces: Bool? = nil) {
        guard !refreshing else { return }
        refreshing = true
        let source = self.source
        let want = workspaces ?? menuOpen
        queue.async {
            let s = source.snapshot(workspaces: want)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.refreshing = false
                    self.adopt(s, workspaces: want)
                    self.draw()
                }
            }
        }
    }

    private func adopt(_ new: Snapshot, workspaces: Bool) {
        var s = new
        if !workspaces, MenuBarApp.supportsWorkspaces(s.dozVersion) { s.workspaces = snapshot.workspaces }
        if !workspaces, MenuBarApp.supportsSessions(s.dozVersion) { s.sessions = snapshot.sessions }
        snapshot = s
    }

    func menuWillOpen(_ menu: NSMenu) {
        // A workspace's submenu opening is not the menu opening.
        guard menu === self.menu else { return }
        menuOpen = true
        refresh(workspaces: true)
        openTimer?.invalidate()
        let t = Timer(timeInterval: Self.openInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        openTimer = t
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        menuOpen = false
        openTimer?.invalidate()
        openTimer = nil
    }

    // MARK: drawing

    private var current: Snapshot {
        var s = snapshot
        s.busy = busy
        s.busyWorkspace = busyWorkspace
        s.lastError = lastError
        return s
    }

    private func draw() {
        drawIcon()
        fill(menu, MenuModel.items(for: current))
    }

    /// 802: the state's coloured image for the menu bar's appearance (`StatusIconImages`); without the bundle's files (the
    /// bare executable) the one-colour template, else an SF Symbol as before.
    private func drawIcon() {
        let s = current
        let state = MenuModel.icon(for: s)
        let words = flavour.name + ": " + state.accessibilityWords
        let button = statusItem.button
        let dark = button.map { StatusIconImages.isDark($0.effectiveAppearance) } ?? false
        let tip = flavour.badge == nil ? MenuModel.header(for: s) : flavour.name + " — " + MenuModel.header(for: s)
        if button?.toolTip != tip { button?.toolTip = tip }
        let key = "\(state.rawValue)|\(dark ? "dark" : "light")"
        guard key != shownIcon else { return }
        shownIcon = key
        let image = StatusIconImages.image(state, dark: dark) ?? StatusIconImages.template() ?? Self.symbol(state)
        image?.accessibilityDescription = words
        button?.image = image
        button?.appearsDisabled = false
        button?.setAccessibilityLabel(words)
        if let badge = flavour.badge {
            // A title beside the icon: the status bar draws it in its own label colour, so the badge reads
            // in a light and a dark menu bar alike (and when the item is highlighted).
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.attributedTitle = NSAttributedString(string: image == nil ? "D " + badge : badge, attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .heavy), .kern: 0.5, .baselineOffset: 0.5])
        } else {
            statusItem.button?.title = image == nil ? "D" : ""
        }
    }

    /// The SF Symbol an icon state was drawn with before 802 — only when the bundle carries no icon file.
    private static func symbol(_ state: MenuIcon) -> NSImage? {
        let name = switch state {
        case .running: "cube.fill"
        case .stopped, .normal: "cube"
        case .needsYou: "exclamationmark.bubble"
        case .problem: "exclamationmark.triangle"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    /// Same shape: the same separators, and a submenu where the model has one, of the same shape.
    private static func sameShape(_ items: [NSMenuItem], _ model: [MenuItem]) -> Bool {
        items.count == model.count && zip(items, model).allSatisfy { item, m in
            guard item.isSeparatorItem == (m.kind == .separator) else { return false }
            switch (item.submenu, m.submenu) {
            case (nil, nil): return true
            case let (sub?, under?): return sameShape(sub.items, under)
            default: return false
            }
        }
    }

    /// Draw `model` into `menu` — in place when the shape is the same (an open menu updates without flicker); rebuilt otherwise.
    private func fill(_ menu: NSMenu, _ model: [MenuItem]) {
        if !Self.sameShape(menu.items, model) {
            menu.removeAllItems()
            for m in model {
                let item = m.kind == .separator ? NSMenuItem.separator() : NSMenuItem()
                if m.submenu != nil {
                    let sub = NSMenu()
                    sub.autoenablesItems = false
                    item.submenu = sub
                }
                menu.addItem(item)
            }
        }
        for (item, m) in zip(menu.items, model) where m.kind != .separator {
            item.title = m.title
            item.isEnabled = m.enabled
            item.state = m.checked ? .on : .off
            item.representedObject = m.action.map { [$0.rawValue, m.workspace ?? "", m.session?.place ?? "", m.session?.name ?? ""] as [String] }
            item.target = m.action == nil ? nil : self
            item.action = m.action == nil ? nil : #selector(choose(_:))
            if let sub = item.submenu, let under = m.submenu { fill(sub, under) }
        }
    }

    // MARK: actions

    @objc private func choose(_ sender: NSMenuItem) {
        guard let chosen = sender.representedObject as? [String], chosen.count == 4, let action = MenuAction(rawValue: chosen[0]) else { return }
        let workspace = chosen[1].isEmpty ? nil : chosen[1]
        switch action {
        case .openSession:
            guard !chosen[2].isEmpty, !chosen[3].isEmpty else { return }
            openTerminal(SessionRef(place: chosen[2], name: chosen[3]))
        case .sessionPicker:
            openTerminal(nil)
        case .quit:
            // This app only — the daemon keeps running.
            NSApp.terminate(nil)
        case .installHelp:
            if let url = URL(string: MenuBarApp.installHelpURL(appVersion: source.appVersion)) { NSWorkspace.shared.open(url) }
        case .restartApp:
            // The copy on disk is newer: open it as a new instance, then quit this one (the daemon keeps running).
            let c = NSWorkspace.OpenConfiguration()
            c.createsNewApplicationInstance = true
            // W-F1: the new copy waits for this one to quit (it is the one copy that may start beside another).
            c.environment = [SingleInstance.replacingKey: String(ProcessInfo.processInfo.processIdentifier)]
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, error in
            // W-F1: the new copy waits for this one to quit (it is the one copy that may start beside another).
            c.environment = [SingleInstance.replacingKey: String(ProcessInfo.processInfo.processIdentifier)]
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let error {
                            self.lastError = "Could not restart the menu bar app: \(error.localizedDescription)"
                            self.draw()
                        } else {
                            NSApp.terminate(nil)
                        }
                    }
                }
            }
        case .loginSettings:
            // macOS waits for the person: System Settings › Login Items, where they switch Dozable on.
            _ = source.performLogin(.loginSettings)
            refresh()
        default:
            if let c = MenuModel.items(for: current).first(where: { $0.action == action })?.confirm, !ask(c) { return }
            // 791: the dashboard's pages open in the app's own window (a doz that can sign it in); Open in Browser and an
            // older doz go the browser's way.
            if action.opensWindow, MenuBarApp.supportsWindow(snapshot.dozVersion), let page = DashboardPage.of(action, workspace: workspace) {
                openWindow(page)
                return
            }
            run(action, workspace: workspace)
        }
    }

    // MARK: 879 — a terminal on a session, or on the picker

    /// Write the script (`SnapshotSource.terminalScript`) and open it with the app that opens `.command` files — Terminal
    /// unless the person chose another. Not a menu job: nothing waits on the terminal.
    private func openTerminal(_ session: SessionRef?) {
        let r = source.terminalScript(session: session)
        guard let url = r.url else {
            lastError = r.error
            draw()
            return
        }
        if !NSWorkspace.shared.open(url) {
            try? FileManager.default.removeItem(at: url)
            lastError = "Could not open a terminal for \(session.map { "\($0.name)" } ?? "the sessions")"
            draw()
        }
    }

    // MARK: 791.B3 — one job at a time, never stuck

    /// Begin a job (`busy` shown while it runs), or say why not. nil: refused (the click was told so).
    private func beginJob(_ busy: Snapshot.Busy?, workspace: String?, seconds: TimeInterval) -> Int? {
        let words = busy.map { MenuModel.busyWords($0) } ?? "Working"
        switch gate.begin(words, seconds: seconds) {
        case .busy(let message):
            NSSound.beep()
            lastError = message
            draw()
            return nil
        case .run(let id):
            self.busy = busy
            busyWorkspace = workspace
            lastError = nil
            draw()
            // The whole job's deadline: past it the menu is free again and says what did not finish — whatever the job
            // is still waiting for.
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let words = self.gate.expire(id) else { return }
                    self.busy = nil
                    self.busyWorkspace = nil
                    self.lastError = words
                    self.draw()
                }
            }
            return id
        }
    }

    /// The job `id` ended with `error`: shown only if it is still the current job (an expired one's result is stale).
    private func endJob(_ id: Int, error: String?, snapshot s: Snapshot?) {
        if let s { adopt(s, workspaces: true) }
        guard gate.end(id) else { draw(); return }
        busy = nil
        busyWorkspace = nil
        lastError = error
        draw()
    }

    /// Run `work` on the action queue and come back with its answer.
    private func onActionQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in actionQueue.async { c.resume(returning: work()) } }
    }

    // MARK: 791 — the dashboard's own window

    private func openWindow(_ page: DashboardPage) {
        guard let id = beginJob(.openingDashboard, workspace: nil, seconds: Self.windowJobSeconds) else { return }
        // In the click's own turn: the window comes forward now, while macOS still counts it as the answer to the click.
        dashboard.present()
        let source = self.source
        Task { @MainActor in
            let r = await onActionQueue { source.dashboardForWindow() }
            if r.started, let o = r.origin { startedDashboard = o }
            var error = r.error
            if let o = r.origin {
                error = await dashboard.open(page, origin: o, getLink: { await self.onActionQueue { source.dashboardLink(origin: o) } })
            } else {
                dashboard.problem(error.map { "Could not open the dashboard: \($0)." } ?? "Could not open the dashboard.")
            }
            endJob(id, error: error.map { "Could not open the dashboard: " + $0 }, snapshot: nil)
        }
    }

    @objc func reloadDashboard(_ sender: Any?) { dashboard.reloadPage(sender) }
    @objc func quitDashboard(_ sender: Any?) { dashboard.closeAll() }

    // MARK: quitting

    func applicationDidFinishLaunching(_ notification: Notification) {
        DashboardMainMenu.install(name: flavour.name, reload: #selector(reloadDashboard(_:)),
                                 quitDashboard: #selector(quitDashboard(_:)), target: self)
        // 791.B4: the menu comes back at login by default (once, unless the person chose; never the dev app).
        let source = self.source
        actionQueue.async {
            let steps = source.openAtLoginAtLaunch()
            if !steps.isEmpty { CommandRunner.logger.notice("open at login: \(steps.joined(separator: "; "), privacy: .public)") }
            // 791 (W-F2): a dashboard an earlier run started for the app is adopted (its watch follows this process).
            if source.adoptDashboardAtLaunch() { CommandRunner.logger.notice("adopted the dashboard an earlier run started") }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
        }
    }

    /// The app's own dashboard is stopped at quit — its window closed first — once no other page of it is open: the one
    /// started for this process (W-F2: its window, Open in Browser, a workspace's Open — or adopted from an earlier run),
    /// or with an older doz the one this run started for its window. Never longer than a few seconds. A belt: the
    /// dashboard watches the app itself, so a kill or a crash stops it the same way.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let origin = startedDashboard
        guard origin != nil || MenuBarApp.supportsAppWatch(snapshot.dozVersion) else { return .terminateNow }
        dashboard.leavePage()
        let source = self.source
        var replied = false
        let reply = { @MainActor in
            guard !replied else { return }
            replied = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        actionQueue.async {
            source.stopDashboardIfOurs(origin: origin)
            DispatchQueue.main.async { MainActor.assumeIsolated { reply() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { reply() } }
        return .terminateLater
    }

    private func ask(_ c: Confirmation) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = c.title
        alert.informativeText = c.message
        alert.addButton(withTitle: c.button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func run(_ action: MenuAction, workspace: String? = nil) {
        // The job's deadline: its command's own timeout (each kills doz past it), the snapshot after it, and a margin.
        let seconds = (action.command(workspace: workspace)?.timeout ?? 60) + 4 * DozCommand.status.timeout + 15
        guard let id = beginJob(action.busy, workspace: workspace, seconds: seconds) else { return }
        let source = self.source
        actionQueue.async {
            let error = source.perform(action, workspace: workspace)
            if action == .updateApp { source.invalidate() }
            let s = source.snapshot(workspaces: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.endJob(id, error: error, snapshot: s) }
            }
        }
    }
}
