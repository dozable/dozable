import AppKit
import WebKit
import DozableMenuBarCore

/// 791 (DASH-WINDOW): the dashboard in the menu bar app's own window — ONE window, reused and brought forward, never a
/// new browser tab per click. It signs in once with a one-use link doz hands this app over a pipe (`doz ui link
/// --to-app`); the page trades it for its cookie and takes it out of the address and the history itself (bootstrap's
/// `history.replaceState`), and the cookie stays in this flavour's own persistent website data store — the dev app never
/// shares the release app's. Later opens just load the page; a page that answers "signed out" gets one new link, once.
/// Links that leave the dashboard's origin open in the default browser. The decisions are DozableMenuBarCore's
/// (`DashboardRouting`, `DashboardSignIn`); this file only drives WebKit.
@MainActor
final class DashboardWindowController: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    private let flavour: MenuBarFlavour
    private var window: NSWindow?
    private var webView: WKWebView?
    /// Pages the dashboard opened as windows of their own (the chat window): kept while open.
    private var popups: [NSWindow] = []
    /// The dashboard's origin the window shows (nil: none yet).
    private(set) var origin: String?
    /// The window's page is the dashboard's, signed in.
    private var signedIn = false
    private var pendingLoad: CheckedContinuation<String?, Never>?
    /// 791 (W-F4): the navigation `loadOnly` started — only it (or, once it was replaced, the next to end) answers
    /// `pendingLoad` (`DashboardLoadOutcome`).
    private var awaitedNavigation: WKNavigation?
    private var followingNext = false
    /// Counts the loads (the deadline of one never answers a later one).
    private var loadNumber = 0
    /// The longest a load is waited for, whatever navigations replace it.
    static let loadDeadline: TimeInterval = 25

    /// Each flavour's own persistent store (cookies, the page's storage): never one shared by the release and dev apps.
    static let releaseStore = UUID(uuidString: "6F115DE0-6AC7-4955-985A-6B952AAE0B2B")!
    static let devStore = UUID(uuidString: "94C1B5A4-B0CC-4E22-9F1A-5E94A731FC28")!
    static let autosaveName = "DozableDashboardWindow"

    init(flavour: MenuBarFlavour) {
        self.flavour = flavour
        super.init()
    }

    var isOpen: Bool { window?.isVisible == true }

    // MARK: the window

    private func ensureWindow() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: flavour.isDev ? Self.devStore : Self.releaseStore)
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = false
        wv.setValue(false, forKey: "drawsBackground")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = flavour.isDev ? "\(MenuBarFlavour.devName) — Dashboard" : "Dozable Dashboard"
        w.isReleasedWhenClosed = false
        w.contentView = wv
        w.contentMinSize = NSSize(width: 640, height: 420)
        w.delegate = self
        w.tabbingMode = .disallowed
        // Its size and place are remembered (each flavour's own defaults); the first time, centred.
        if !w.setFrameUsingName(Self.autosaveName) { w.center() }
        w.setFrameAutosaveName(Self.autosaveName)
        window = w
        webView = wv
        return wv
    }

    /// Bring the window forward (the app shows in the Dock and the app switcher while it is open).
    private func bringForward() {
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        // A menu bar click comes while the menu is still closing and the app is an accessory: macOS's cooperative
        // activation then leaves the window behind the app in front. So: put it in front regardless, and activate again
        // on the next turn of the run loop, once the Dock has taken the new activation policy.
        window?.orderFrontRegardless()
        NSApp.activate()
        DispatchQueue.main.async { [weak self] in
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if let p = popups.first(where: { $0 === closing }) {
            (p.contentView as? WKWebView)?.load(URLRequest(url: URL(string: "about:blank")!))
            popups.removeAll { $0 === p }
            if popups.isEmpty, !isOpen { NSApp.setActivationPolicy(.accessory) }
            return
        }
        guard closing === window else { return }
        // Its page goes with it — never a hidden page that `doz ui open` would point while nobody sees it.
        leavePage()
        if popups.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }

    /// Unload the page (the dashboard counts one page fewer). The cookie stays: the next open is signed in.
    func leavePage() {
        answerLoad("the window closed")
        webView?.load(URLRequest(url: URL(string: "about:blank")!))
        signedIn = false
    }

    // MARK: opening a page

    /// Show the window at once, in the click's own turn (791: macOS lets an app come to the front only while it answers
    /// the person's click — finding and starting the dashboard takes seconds, after which a window stays behind). A window
    /// with nothing in it yet says it is opening; the page follows in `open`.
    func present() {
        let wv = ensureWindow()
        if wv.url == nil, !wv.isLoading {
            wv.loadHTMLString(Self.openingPage(name: flavour.name), baseURL: nil)
        }
        bringForward()
    }

    static func openingPage(name: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <title>\(name)</title>
        <body style="font: 15px -apple-system, sans-serif; display: grid; place-items: center; height: 90vh; margin: 0;
        color: CanvasText; background: Canvas"><p>Opening the dashboard…</p></body>
        """
    }

    /// Open `page` of the dashboard at `origin`, signing in when it must (`getLink`: one new link, asked at most once).
    /// Answers nil when the page shows, else what went wrong — also said inside the window.
    func open(_ page: DashboardPage, origin: String, getLink: () async -> (link: URL?, error: String?)) async -> String? {
        let wv = ensureWindow()
        bringForward()
        if self.origin == origin, signedIn, let u = wv.url, DashboardRouting.origin(of: u) == origin {
            // Already showing the dashboard, signed in: only its address after # changes (no reload).
            _ = try? await wv.evaluateJavaScript("location.hash = \(Self.jsString(page.hash)); 0")
            return nil
        }
        self.origin = origin
        signedIn = false
        guard let pageURL = DashboardRouting.pageURL(origin: origin, page: page) else { return problem("Not a page of the dashboard.") }
        if let e = await load(pageURL) { return problem("The dashboard did not load: \(e).") }
        var look = await sessionLook()
        var linkUsed = false
        while true {
            switch DashboardSignIn.next(after: look, linkUsed: linkUsed) {
            case .show:
                signedIn = true
                return nil
            case .fail(let words):
                return problem(words)
            case .getLink:
                linkUsed = true
                let (link, error) = await getLink()
                guard let link else { return problem("Could not sign the window in: \(error ?? "no link").") }
                guard let u = DashboardRouting.signInURL(link: link, page: page) else { return problem("Could not sign the window in.") }
                if let e = await load(u) { return problem("The dashboard did not load: \(e).") }
                // The page trades the link for its cookie as it starts: look until it has (or a few seconds pass).
                look = await sessionLook(until: Date().addingTimeInterval(6))
            }
        }
    }

    /// Show why, inside the window (never silence). Answers the words.
    @discardableResult
    func problem(_ words: String) -> String {
        let wv = ensureWindow()
        bringForward()
        signedIn = false
        answerLoad("replaced")
        wv.loadHTMLString(Self.problemPage(words, name: flavour.name), baseURL: nil)
        return words
    }

    /// Load `url` and wait for it to finish (nil) or fail (the words). A load that only changes the address after # would
    /// not load the page again: the blank page goes between.
    private func load(_ url: URL) async -> String? {
        guard let wv = webView else { return "no window" }
        if let now = wv.url, now.scheme != "about", Self.sameDocument(now, url) {
            if let e = await loadOnly(URL(string: "about:blank")!, in: wv) { return e }
        }
        return await loadOnly(url, in: wv)
    }

    private func loadOnly(_ url: URL, in wv: WKWebView) async -> String? {
        pendingLoad?.resume(returning: "replaced")
        pendingLoad = nil
        return await withCheckedContinuation { c in
            pendingLoad = c
            followingNext = false
            loadNumber += 1
            let number = loadNumber
            // This load replaces whatever was loading (the "Opening…" page): its end (-999) is not this one's.
            awaitedNavigation = wv.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadDeadline) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingLoad != nil, self.loadNumber == number else { return }
                    self.answerLoad("it did not load within \(Int(Self.loadDeadline)) seconds")
                }
            }
        }
    }

    private func answerLoad(_ result: String?) {
        let c = pendingLoad
        pendingLoad = nil
        awaitedNavigation = nil
        followingNext = false
        c?.resume(returning: result)
    }

    /// 791 (W-F4): a navigation ended (`error` nil: it finished) — answered only when it is the awaited one.
    private func navigationEnded(_ navigation: WKNavigation?, error: Error?) {
        guard pendingLoad != nil else { return }
        let failure = (error as NSError?).map {
            DashboardLoadOutcome.Failure(domain: $0.domain, code: $0.code, words: $0.localizedDescription)
        }
        let awaited = navigation != nil && navigation === awaitedNavigation
        switch DashboardLoadOutcome.decide(isAwaited: awaited, followingNext: followingNext, failure: failure) {
        case .ignore: break
        case .followNext:
            awaitedNavigation = nil
            followingNext = true
        case .loaded: answerLoad(nil)
        case .failed(let words): answerLoad(words)
        }
    }

    private static func sameDocument(_ a: URL, _ b: URL) -> Bool {
        func strip(_ u: URL) -> String { u.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? u.absoluteString }
        return strip(a) == strip(b)
    }

    /// The page's session: `GET /api/v1/session` from the page itself (its cookie). With `until`: look again until it
    /// is signed in or the time passes.
    private func sessionLook(until: Date? = nil) async -> DashboardSignIn.Look {
        while true {
            let look = await sessionLookOnce()
            if look == .signedIn { return look }
            guard let until, Date() < until else { return look }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func sessionLookOnce() async -> DashboardSignIn.Look {
        guard let wv = webView else { return .problem("no window") }
        let js = "const r = await fetch('/api/v1/session', {credentials: 'same-origin', cache: 'no-store'}); return r.status;"
        do {
            let v = try await wv.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .defaultClient)
            return DashboardSignIn.look(status: (v as? NSNumber)?.intValue)
        } catch {
            return DashboardSignIn.look(status: nil, error: error.localizedDescription)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        navigationEnded(navigation, error: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        navigationEnded(navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        navigationEnded(navigation, error: error)
    }

    /// The page's process ended (memory pressure, a crash): load the page again while the window is open.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        signedIn = false
        if isOpen, let o = origin, let u = DashboardRouting.pageURL(origin: o, page: .home) { webView.load(URLRequest(url: u)) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        let isMain = navigationAction.targetFrame?.isMainFrame ?? true
        if let o = origin, !DashboardRouting.staysInWindow(url, origin: o), isMain || navigationAction.navigationType == .linkActivated {
            // Leaving the dashboard: the default browser, never this window.
            Self.openOutside(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    // MARK: WKUIDelegate

    /// `window.open` / a link with a target: the dashboard's own page (the chat window) gets a window of its own, signed
    /// in by the same store; anything else opens in the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        guard let o = origin, DashboardRouting.staysInWindow(url, origin: o), url.scheme != "about" || url.absoluteString == "about:blank" else {
            Self.openOutside(url)
            return nil
        }
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = flavour.name
        w.isReleasedWhenClosed = false
        w.contentView = wv
        w.delegate = self
        w.tabbingMode = .disallowed
        w.cascadeTopLeft(from: window?.frame.origin ?? .zero)
        popups.append(w)
        w.makeKeyAndOrderFront(nil)
        return wv
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let w = popups.first(where: { $0.contentView === webView }) { w.close() }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        _ = await sheet(a, for: webView)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return await sheet(a, for: webView) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let a = NSAlert()
        a.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return await sheet(a, for: webView) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = parameters.allowsMultipleSelection
        p.canChooseDirectories = parameters.allowsDirectories
        p.canChooseFiles = true
        guard let w = webView.window else { return p.runModal() == .OK ? p.urls : nil }
        let r = await p.beginSheetModal(for: w)
        return r == .OK ? p.urls : nil
    }

    private func sheet(_ a: NSAlert, for webView: WKWebView) async -> NSApplication.ModalResponse {
        guard let w = webView.window else { return a.runModal() }
        return await a.beginSheetModal(for: w)
    }

    // MARK: words

    private static func openOutside(_ url: URL) {
        guard let s = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(s) else { return }
        NSWorkspace.shared.open(url)
    }

    static func jsString(_ s: String) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
    }

    /// The window's own page when the dashboard cannot be shown: what happened, in the system's light or dark.
    static func problemPage(_ words: String, name: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <style>
        :root { color-scheme: light dark; --fg: #1d1d1f; --muted: #6e6e73; --bg: #fbfbfd; }
        @media (prefers-color-scheme: dark) { :root { --fg: #f5f5f7; --muted: #a1a1a6; --bg: #1d1d1f; } }
        body { margin: 0; height: 100vh; display: grid; place-items: center; background: var(--bg); color: var(--fg);
               font: 14px/1.5 -apple-system, system-ui, sans-serif; }
        main { max-width: 34rem; padding: 2rem; }
        h1 { font-size: 17px; margin: 0 0 .5rem; }
        p { margin: .25rem 0; } .muted { color: var(--muted); }
        </style></head><body><main>
        <h1>The dashboard could not be shown</h1>
        <p>\(esc(words))</p>
        <p class="muted">Choose Open Dashboard in the \(esc(name)) menu to try again, or Open in Browser.</p>
        </main></body></html>
        """
    }
}

/// The app's main menu while a window is open: Close (⌘W), Quit Dashboard (⌘Q: closes the dashboard's windows, the menu
/// bar app stays — 848), Quit the menu app (no key), the Edit commands a page's fields need (⌘C, ⌘V, …), Reload (⌘R) and
/// Minimize (⌘M).
@MainActor
enum DashboardMainMenu {
    static func install(name: String, reload: Selector, quitDashboard: Selector, target: AnyObject) {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            main.addItem(item)
        }
        func i(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let x = NSMenuItem(title: t, action: a, keyEquivalent: k)
            x.keyEquivalentModifierMask = mods
            return x
        }
        let quit = i("Quit Dashboard", quitDashboard, "q")
        quit.target = target
        sub(name, [i("Hide \(name)", #selector(NSApplication.hide(_:)), "h"), .separator(),
                   quit, i("Quit \(name) Menu", #selector(NSApplication.terminate(_:)), "")])
        sub("File", [i("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        sub("Edit", [i("Undo", Selector(("undo:")), "z"), i("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                     i("Cut", #selector(NSText.cut(_:)), "x"), i("Copy", #selector(NSText.copy(_:)), "c"),
                     i("Paste", #selector(NSText.paste(_:)), "v"), i("Select All", #selector(NSText.selectAll(_:)), "a")])
        let r = i("Reload Page", reload, "r")
        r.target = target
        sub("View", [r])
        sub("Window", [i("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }
}

extension DashboardWindowController {
    /// 848: ⌘Q in the dashboard closes its windows — the chat windows it opened, then its own (which unloads the page
    /// and hides the app from the Dock again) — and leaves the menu bar app running.
    func closeAll() {
        for p in popups { p.close() }
        window?.close()
    }

    @objc func reloadPage(_ sender: Any?) {
        guard let wv = webView, wv.url?.scheme != "about" else { return }
        wv.reload()
    }
}
