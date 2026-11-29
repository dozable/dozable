import Darwin
import Foundation

/// 790b — "up means working": what the daemon probes to say an agent on this Mac can work, and what it does about each
/// answer. The decision is pure (`decide` — `AgentHealthTests`); the probes are below, each through a seam.
///
///   (1) the process is alive (`kill(pid, 0)` of its program);
///   (2) it is in a live login (`LoginGeneration`: `managername` + the user lookup, in the daemon's context; and the agent's
///       own login generation — its record's asid — is the daemon's);
///   (3) DNS answers (`getaddrinfo` of the model API's host, 3 s, on its own thread);
///   (4) the model API answers: one HEAD with no credential — ANY HTTP status is up (the bare address answers 404 from a
///       healthy login: 790.03 #1); only a transport failure (DNS, refused, a timeout) is down.
///
/// A dead login is a SURVIVOR: replaced by the login item (`LoginStart.replaceSurvivor`). DNS or the API failing in a live
/// login is NETWORK TROUBLE: said, nothing restarted. An agent whose record is from an older login is "left in the old
/// login" (restarted only by you, or by the login start when it is kept). Nothing here ever restarts an agent for silence.
public enum AgentHealth {
    public enum Probe: String, Codable, Sendable {
        case ok
        case failed
        /// Not looked at (a guarded run without its seam; not due yet).
        case unknown
    }

    public struct Facts: Equatable, Sendable {
        /// (1): nil = not looked at (no program).
        public var processAlive: Bool?
        /// (2): the daemon's login, and whether the agent's record is from the daemon's login (nil: not known).
        public var login: LoginGeneration.State
        public var agentInDaemonLogin: Bool?
        /// (3), (4).
        public var dns: Probe
        public var api: Probe
        public init(processAlive: Bool? = true, login: LoginGeneration.State = .live, agentInDaemonLogin: Bool? = true,
                    dns: Probe = .ok, api: Probe = .ok) {
            self.processAlive = processAlive; self.login = login; self.agentInDaemonLogin = agentInDaemonLogin; self.dns = dns; self.api = api
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// Up and working.
        case working
        /// Its program does not run (the keeper's business, never the probes').
        case notRunning
        /// The daemon's login has ended: replace the daemon (the login item does; this daemon restarts nothing).
        case survivor
        /// Not a desktop login (ssh): kept agents wait for a daemon from your login.
        case noDesktopLogin
        /// It runs in an older login than the daemon's: left there — restart it.
        case oldLogin
        /// The login is live but DNS or the model API does not answer: said, nothing restarted.
        case networkTrouble(String)

        /// Whether this verdict may restart anything (only the keeper on a death, and the login start, ever do).
        public var restarts: Bool { false }

        public var words: String {
            switch self {
            case .working: return "working"
            case .notRunning: return "not running"
            case .survivor: return "its login has ended — the login item replaces the daemon"
            case .noDesktopLogin: return "not in your desktop login — waiting for a daemon from your login"
            case .oldLogin: return "left in the old login — restart it"
            case .networkTrouble(let w): return "network trouble: \(w) — nothing is restarted"
            }
        }
    }

    /// The decision (pure). Order: a dead login first (nothing else can be trusted in it), then the process, then the login
    /// generation, then the network.
    public static func decide(_ f: Facts) -> Verdict {
        switch f.login {
        case .dead: return .survivor
        case .background: return f.processAlive == false ? .notRunning : .noDesktopLogin
        case .live: break
        }
        if f.processAlive == false { return .notRunning }
        if f.agentInDaemonLogin == false { return .oldLogin }
        if f.dns == .failed { return .networkTrouble("DNS does not answer") }
        if f.api == .failed { return .networkTrouble("the model's API does not answer") }
        return .working
    }

    /// The daemon's own look (no agent): its login and the network.
    public static func decideDaemon(login: LoginGeneration.State, dns: Probe, api: Probe) -> Verdict {
        decide(Facts(processAlive: nil, login: login, agentInDaemonLogin: nil, dns: dns, api: api))
    }

    // MARK: the probes

    /// The model API's host (Claude's, the only one Dozable keeps running today).
    public static let apiHost = "api.anthropic.com"
    /// 791m: a test seam's value — as given, or (`file:/abs`) the first word of that file, read at each look (guarded runs).
    static func seam(_ v: String?) -> String? {
        guard let v else { return nil }
        guard v.hasPrefix("file:/") else { return v }
        return (try? String(contentsOfFile: String(v.dropFirst(5)), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The probes' interval.
    public static let interval: TimeInterval = 300

    /// (3) `getaddrinfo(host)`, at most `timeout` seconds, on a thread of its own (a dead login answers in microseconds; a
    /// broken resolver can hang). Guarded: `DOZ_TEST_HEALTH_DNS` (`ok` | `fail`), else not looked at.
    public static func dns(_ host: String = apiHost, timeout: Double = 3,
                           environment env: [String: String] = ProcessInfo.processInfo.environment) async -> Probe {
        if TestSafety.guarded(env) {
            switch seam(env["DOZ_TEST_HEALTH_DNS"]) { case "ok": return .ok; case "fail": return .failed; default: return .unknown }
        }
        return await withCheckedContinuation { (c: CheckedContinuation<Probe, Never>) in
            let once = ProbeOnce(c)
            Thread.detachNewThread {
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var res: UnsafeMutablePointer<addrinfo>?
                let rc = getaddrinfo(host, "443", &hints, &res)
                if res != nil { freeaddrinfo(res) }
                once.resume(rc == 0 ? .ok : .failed)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(.failed) }
        }
    }

    /// (4) one HEAD of `https://<host>/` with no credential, `timeout` seconds: ANY HTTP status is up. Guarded:
    /// `DOZ_TEST_HEALTH_API` (a local URL — its answer, whatever the status, is up; nothing listening is down), else not
    /// looked at.
    public static func api(_ host: String = apiHost, timeout: Double = 8,
                           environment env: [String: String] = ProcessInfo.processInfo.environment) async -> Probe {
        let url: URL
        if TestSafety.guarded(env) {
            // 791m: `file:PATH` holding ok | fail flips it while the daemon runs (a row turns the network off and on).
            switch seam(env["DOZ_TEST_HEALTH_API"]) { case "ok": return .ok; case "fail": return .failed; default: break }
            guard let s = env["DOZ_TEST_HEALTH_API"], let u = URL(string: s), u.host == "127.0.0.1" || u.host == "localhost" else { return .unknown }
            url = u
        } else {
            guard let u = URL(string: "https://\(host)/") else { return .unknown }
            url = u
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = "HEAD"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        do {
            let (_, resp) = try await session.data(for: req)
            return resp is HTTPURLResponse ? .ok : .failed
        } catch {
            return .failed
        }
    }
}

/// A continuation resumed once (the probe's answer or its deadline, whichever comes first).
final class ProbeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var c: CheckedContinuation<AgentHealth.Probe, Never>?
    init(_ c: CheckedContinuation<AgentHealth.Probe, Never>) { self.c = c }
    func resume(_ p: AgentHealth.Probe) {
        let k: CheckedContinuation<AgentHealth.Probe, Never>? = lock.withLock { let k = c; c = nil; return k }
        k?.resume(returning: p)
    }
}

/// 790b: the daemon's last look (`HostStatus.health`): its login, the network, the verdict in words, and when.
public struct HealthReport: Codable, Equatable, Sendable {
    /// `live` | `dead` | `background`.
    public var login: String
    public var dns: String
    public var api: String
    /// `working` | `survivor` | `no-desktop-login` | `network-trouble`.
    public var verdict: String
    public var words: String
    public var at: Date
    /// 791m: since when the network has been in trouble (nil: it is not). Additive.
    public var since: Date?
    /// 791m: "network trouble since HH:MM: DNS does not answer — nothing is restarted" (nil: none).
    public var troubleLine: String? {
        guard verdict == "network-trouble" else { return nil }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return "network trouble since \(f.string(from: since ?? at)): " + words.replacingOccurrences(of: "network trouble: ", with: "")
    }
    public init(login: LoginGeneration.State, dns: AgentHealth.Probe, api: AgentHealth.Probe, verdict: AgentHealth.Verdict, at: Date) {
        self.login = login.rawValue; self.dns = dns.rawValue; self.api = api.rawValue
        switch verdict {
        case .working, .notRunning, .oldLogin: self.verdict = "working"
        case .survivor: self.verdict = "survivor"
        case .noDesktopLogin: self.verdict = "no-desktop-login"
        case .networkTrouble: self.verdict = "network-trouble"
        }
        words = verdict.words
        self.at = at
    }
}
