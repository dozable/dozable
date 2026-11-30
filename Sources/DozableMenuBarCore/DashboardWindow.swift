import Foundation

// The dashboard in the menu bar app's own window (791, DASH-WINDOW): ONE WebKit window, reused and brought forward,
// signed in once with a one-use link that doz hands this app over a pipe (`doz ui link --to-app`), the cookie kept in the
// app's own persistent website data store. Everything here is pure: what page an item opens, what stays in the window,
// and what to do after a sign-in look. The window itself (WebKit) is DozableMenuBar's `DashboardWindowController`.

/// A page of the dashboard the menu opens.
public enum DashboardPage: Equatable, Sendable {
    /// Home (also where "agents need you" are listed).
    case home
    /// The Workspaces page.
    case workspaces
    /// One workspace's page (a name `WorkspaceName.isValid` accepts).
    case workspace(String)

    /// The page an item opens in the window (nil: the action opens no page there).
    public static func of(_ action: MenuAction, workspace: String?) -> DashboardPage? {
        switch action {
        case .dashboard: return .home
        case .allWorkspaces: return .workspaces
        case .openWorkspace:
            guard let workspace, WorkspaceName.isValid(workspace) else { return nil }
            return .workspace(workspace)
        default: return nil
        }
    }

    /// Its address after the origin (`core/routes.js`): `#/home`, `#/workspaces`, `#/w/NAME`.
    public var hash: String {
        switch self {
        case .home: "#/home"
        case .workspaces: "#/workspaces"
        case .workspace(let n): "#/w/" + n
        }
    }

    /// What a sign-in link may name after `&to=` (the page's bootstrap takes `workspaces` and `w/NAME` only; nil: Home).
    public var linkTo: String? {
        switch self {
        case .home: nil
        case .workspaces: "workspaces"
        case .workspace(let n): "w/" + n
        }
    }
}

/// Which addresses the window keeps, and the addresses it loads.
public enum DashboardRouting {
    /// `scheme://host[:port]` of an http(s) address (nil: anything else).
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty else { return nil }
        return "\(scheme)://\(host.lowercased())" + (url.port.map { ":\($0)" } ?? "")
    }

    /// The dashboard's own origin as `doz ui status --json` names it — loopback http only (nil: not one).
    public static func dashboardOrigin(_ s: String) -> String? {
        guard let u = URL(string: s), u.scheme == "http", let o = origin(of: u), o == s.lowercased(),
              let host = u.host, host == "127.0.0.1" || host == "localhost" || host == "[::1]" || host == "::1", u.port != nil else { return nil }
        return o
    }

    /// Whether an address the page goes to stays in the window: the dashboard's own origin (and the blank page the window
    /// uses between loads). Anything else — another site, another Mac's dashboard, a mail link — opens in the browser.
    public static func staysInWindow(_ url: URL, origin: String) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        if url.scheme == "about" || url.scheme == "blob" || url.scheme == "data" { return true }
        return Self.origin(of: url) == origin
    }

    /// The page's address on the dashboard (no key in it).
    public static func pageURL(origin: String, page: DashboardPage) -> URL? {
        URL(string: origin + "/" + page.hash)
    }

    /// The one-use link `doz ui link --to-app` printed: one line, `ORIGIN/#cap=KEY`, on the dashboard's origin
    /// (nil: anything else — never loaded). The link is a key: never logged, never shown.
    public static func link(fromOutput d: Data, origin: String) -> URL? {
        let t = String(decoding: d.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.contains("\n"), t.range(of: #"^[^#]+/#cap=[A-Za-z0-9_-]{16,256}$"#, options: .regularExpression) != nil,
              let u = URL(string: t), Self.origin(of: u) == origin else { return nil }
        return u
    }

    /// The link that signs the window in and lands on `page` (`&to=` only for the pages the bootstrap takes).
    public static func signInURL(link: URL, page: DashboardPage) -> URL? {
        guard let to = page.linkTo else { return link }
        return URL(string: link.absoluteString + "&to=" + to)
    }

    /// What `doz ui status --json` says: running, and where.
    public struct UIStatus: Decodable, Equatable, Sendable {
        public var running: Bool
        public var origin: String?
        public var pages: Int?
        /// 791 (W-F2): the app the dashboard was started for (`doz ui --for-app PID`); nil: started by hand, or an older doz.
        public var startedFor: StartedFor?
        public struct StartedFor: Decodable, Equatable, Sendable {
            public var app: String?
            public var pid: Int32
            public init(app: String? = nil, pid: Int32) { self.app = app; self.pid = pid }
        }
        public init(running: Bool, origin: String?, pages: Int? = nil, startedFor: StartedFor? = nil) {
            self.running = running; self.origin = origin; self.pages = pages; self.startedFor = startedFor
        }
    }

    public static func uiStatus(_ d: Data) -> UIStatus? { try? JSONDecoder().decode(UIStatus.self, from: d) }
}

/// The sign-in: what the window does after it looked at its session (`GET /api/v1/session` from the page).
/// 791 (W-F4): what a navigation's end means for the load the window waits for. The window's "Opening the dashboard…"
/// page, a load the next one replaced, and the one-use link's own redirect all END a navigation — never the page failing:
/// only the navigation `load` started (or, once that one was replaced, the next one to end) answers, and a cancelled
/// navigation (NSURLErrorCancelled -999, WebKit's frame load interrupted 102) is never a failure.
public enum DashboardLoadOutcome: Equatable, Sendable {
    /// Not the awaited load (the opening page, an earlier load): nothing changes.
    case ignore
    /// The awaited load was replaced (cancelled): the next navigation to end answers instead.
    case followNext
    case loaded
    case failed(String)

    public struct Failure: Equatable, Sendable {
        public var domain: String
        public var code: Int
        public var words: String
        public init(domain: String, code: Int, words: String) { self.domain = domain; self.code = code; self.words = words }
        /// Cancelled, or interrupted by another load: never the page failing.
        public var isReplaced: Bool {
            (domain == NSURLErrorDomain && code == NSURLErrorCancelled) || (domain == "WebKitErrorDomain" && code == 102)
        }
    }

    /// `isAwaited`: this navigation is the one `load` started; `followingNext`: that one was replaced, so the next to end
    /// answers. `failure`: nil when it finished.
    public static func decide(isAwaited: Bool, followingNext: Bool, failure: Failure?) -> DashboardLoadOutcome {
        guard isAwaited || followingNext else { return .ignore }
        guard let failure else { return .loaded }
        if failure.isReplaced { return .followNext }
        return .failed(failure.words)
    }
}

public enum DashboardSignIn {
    public enum Look: Equatable, Sendable {
        /// 200: signed in.
        case signedIn
        /// 401: signed out (no cookie, an expired one, or every session ended by a new link).
        case signedOut
        /// Anything else: the dashboard did not answer as it should (the words say what).
        case problem(String)
    }

    public enum Next: Equatable, Sendable {
        /// Show the page (it is signed in).
        case show
        /// Get a new one-use link and load it — once.
        case getLink
        /// Say why in the window.
        case fail(String)
    }

    /// A status as a look.
    public static func look(status: Int?, error: String? = nil) -> Look {
        switch status {
        case 200?: return .signedIn
        case 401?: return .signedOut
        case let s?: return .problem("the dashboard answered \(s)")
        case nil: return .problem(error ?? "the dashboard did not answer")
        }
    }

    /// After a look: signed in → show; signed out → a new link, but only once (`linkUsed`: one was loaded already, and the
    /// page is still signed out — say so, never a loop of links).
    public static func next(after look: Look, linkUsed: Bool) -> Next {
        switch look {
        case .signedIn: return .show
        case .signedOut:
            return linkUsed ? .fail("The dashboard did not accept the sign-in link. Try again from the menu, or use Open in Browser.")
                            : .getLink
        case .problem(let words): return .fail("The dashboard could not be reached: \(words).")
        }
    }
}

/// 791.B3: the menu's one-job-at-a-time guard, made so it can never stick. A job is begun with a deadline; the click that
/// comes while one runs is told so (never silently ignored); the job's end frees it only if it is still the current job;
/// and a job past its deadline is expired — the menu is free again and says what did not finish.
public struct MenuJobGate: Equatable, Sendable {
    public struct Job: Equatable, Sendable {
        public var id: Int
        public var what: String
        public var deadline: Date
        public var seconds: TimeInterval
    }

    public private(set) var current: Job?
    private var nextID = 1

    public init() {}

    public enum Begin: Equatable, Sendable {
        case run(Int)
        /// One runs: what the click is told.
        case busy(String)
    }

    /// Begin `what` (words like "Opening the dashboard"), allowed `seconds`. A job past its deadline is expired first.
    public mutating func begin(_ what: String, seconds: TimeInterval, now: Date = Date()) -> Begin {
        if let c = current {
            if now < c.deadline { return .busy("\(c.what)… — wait for it to finish") }
            current = nil
        }
        let id = nextID
        nextID += 1
        current = Job(id: id, what: what, deadline: now.addingTimeInterval(seconds), seconds: seconds)
        return .run(id)
    }

    /// The job `id` ended: true when it was still the current one (its result is shown); false when it was expired or
    /// replaced (its result is stale — the menu moved on).
    @discardableResult
    public mutating func end(_ id: Int) -> Bool {
        guard current?.id == id else { return false }
        current = nil
        return true
    }

    /// The deadline passed for `id` (and it is still current): freed; the words to show. nil: nothing to do.
    public mutating func expire(_ id: Int, now: Date = Date()) -> String? {
        guard let c = current, c.id == id, now >= c.deadline else { return nil }
        current = nil
        return "\(c.what) did not finish within \(Int(c.seconds)) seconds — the menu is free again"
    }

    public var isBusy: Bool { current != nil }
}

/// 791 (W-F1): one copy of the app at a time. A second launch (`open -n`, a second click) activates the first and exits —
/// two menus would share one dashboard, and one's quit would stop it under the other. "Restart to Update" opens the new
/// copy on purpose with `replacingKey` set to the old copy's pid: the new one waits for the old one to quit, then runs.
public enum SingleInstance {
    /// The environment variable "Restart to Update" gives the copy it opens: the pid of the copy it replaces.
    public static let replacingKey = "DOZ_MENUBAR_REPLACING"
    /// How long a replacing copy waits for the old one to quit before it gives up (and exits, never two).
    public static let replaceWait: TimeInterval = 15

    public enum Step: Equatable, Sendable {
        /// No other copy: run.
        case run
        /// The copy this one replaces still runs: wait for it to quit, then run.
        case waitFor(Int32)
        /// Another copy runs: bring it forward and exit.
        case activateAndExit(Int32)
    }

    /// `others`: the pids of the other running copies of this app (this bundle identifier); `replacing`: `replacingKey`'s.
    public static func decide(others: [Int32], replacing: Int32?) -> Step {
        if let r = replacing, others.contains(r) {
            if let first = others.first(where: { $0 != r }) { return .activateAndExit(first) }
            return .waitFor(r)
        }
        return others.first.map { .activateAndExit($0) } ?? .run
    }

    public static func replacing(_ env: [String: String]) -> Int32? {
        env[replacingKey].flatMap { Int32($0) }.flatMap { $0 > 1 ? $0 : nil }
    }
}
