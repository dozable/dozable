import Containerization
import Darwin
import Foundation
import NIOCore
import NIOEmbedded
import NIOSSL
import Security

// Feature 580 — the host half of a proxied sandbox's network. It runs in the host app's process
// and is the ONLY way out of a VM that has no network interface: the guest's `doznet` relays
// every connection and DNS question over vsock to `listen(on:)`. Each connection gets its own
// thread with blocking I/O (a sandbox makes tens of connections, not thousands).
//
//   "DOZ1 P"            the HTTP proxy protocol: CONNECT host:port (a tunnel — passed through by
//                       name, or decrypted when a credential binding or an HTTP rule needs it),
//                       or an absolute-form plain-HTTP request.
//   "DOZ1 T ip port"    any other TCP (the guest firewall's REDIRECT); the host name is recovered
//                       from the DNS answers this proxy gave, so the policy judges names, not IPs.
//   "DOZ1 D"            one DNS question: judged by the policy, answered from the Mac's resolver.
//
// Decryption uses a per-sandbox CA (`SandboxCA`) and NIOSSL (BoringSSL) driven synchronously
// through `EmbeddedChannel`, so no keychain is involved. ALPN offers only http/1.1 on decrypted
// tunnels (HTTP/2 and gRPC to a decrypted host are downgraded or fail); every other host passes
// through untouched — WebSockets, HTTP/2 and gRPC included. A client that pins its server's
// certificate fails loudly on a decrypted host, which is why only bound hosts are decrypted.

/// The host half of a proxied sandbox's network (580): the only way out of a VM with no network
/// interface — every connection and DNS question the guest's `doznet` relays over vsock
/// arrives here, is judged against a `NetworkPolicy`, logged, and (for bound hosts) decrypted.
public final class EgressProxy: @unchecked Sendable {
    /// The vsock port `doznet` dials (host CID 2).
    public static let vsockPort: UInt32 = 5800
    /// The guest's proxy endpoint.
    public static let proxyURL = "http://127.0.0.1:3128"
    public static let guestCAPath = "/etc/doz/ca.pem"
    public static let guestCABundlePath = "/etc/doz/ca-bundle.pem"
    public static let guestShimPath = "/usr/local/bin/doznet"

    public let log: ConnectionLog
    public let vault: CredentialVault
    private let lock = NSLock()
    private var _ca: SandboxCA?
    private var _policy: NetworkPolicy
    private var listener: VsockListener?
    private var acceptTask: Task<Void, Never>?
    private var names: [UInt32: String] = [:]
    private var _ownName: String?
    /// 594 W29: the sandbox's own host name (lower-cased), answered locally as 127.0.1.1.
    public var ownName: String? {
        get { lock.withLock { _ownName } }
        set { lock.withLock { _ownName = newValue?.lowercased() } }
    }
    private var serverContexts: [String: NIOSSLContext] = [:]
    private let clientContext: NIOSSLContext

    public init(policy: NetworkPolicy, ca: SandboxCA?, log: ConnectionLog = ConnectionLog(), vault: CredentialVault = CredentialVault()) throws {
        _policy = policy
        _ca = ca
        self.log = log
        self.vault = vault
        var cfg = TLSConfiguration.makeClientConfiguration()
        cfg.applicationProtocols = ["http/1.1"]
        clientContext = try NIOSSLContext(configuration: cfg)
    }

    /// The sandbox's CA (set at boot; nil: nothing can be decrypted, so bound hosts are denied).
    public var ca: SandboxCA? {
        get { lock.lock(); defer { lock.unlock() }; return _ca }
        set { lock.lock(); _ca = newValue; serverContexts = [:]; lock.unlock() }
    }

    public var policy: NetworkPolicy {
        get { lock.lock(); defer { lock.unlock() }; return _policy }
        set {
            lock.lock(); _policy = newValue; lock.unlock()
            // 617: what this agent is expected to be refused is logged, never counted.
            log.quietHosts = Set(AgentPermissions.quietHosts(newValue.permissions ?? []))
        }
    }

    /// 599d: this sandbox's GitHub login and its mode — read-only is enforced on every request that
    /// carries it (`GitHubAccess`). nil: the login is not this sandbox's.
    public var github: GitHubGate? {
        get { lock.lock(); defer { lock.unlock() }; return _github }
        set { lock.lock(); _github = newValue; lock.unlock() }
    }
    private var _github: GitHubGate?

    /// 599d (G4): while the user's SSH agent is forwarded, `github.com:22` is allowed — and only that.
    public var sshToGitHub: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _sshToGitHub }
        set { lock.lock(); _sshToGitHub = newValue; lock.unlock() }
    }
    private var _sshToGitHub = false

    /// 599d TEST SEAM: the GitHub hosts' upstream leg goes to `host:port` instead, verified against
    /// `anchorsPEM` ONLY (the fake upstream's own CA) for the GitHub host name. The host sets it only from
    /// `DOZ_TEST_GITHUB_UPSTREAM` + `DOZ_TEST_GITHUB_CA`; nothing else reaches it.
    public struct UpstreamOverride: Sendable, Equatable {
        public var host: String
        public var port: UInt16
        public var anchorsPEM: String
        public init(host: String, port: UInt16, anchorsPEM: String) { self.host = host; self.port = port; self.anchorsPEM = anchorsPEM }
    }
    public var githubUpstreamForTests: UpstreamOverride? {
        get { lock.lock(); defer { lock.unlock() }; return _githubUpstream }
        set { lock.lock(); _githubUpstream = newValue; lock.unlock() }
    }
    private var _githubUpstream: UpstreamOverride?

    /// The policy's verdict for a connection, with 599d's one addition: `github.com:22` while the SSH
    /// agent is forwarded.
    func connectionVerdict(host: String, port: UInt16) -> NetworkPolicy.ConnectionVerdict {
        if port == 22, host.lowercased() == "github.com", sshToGitHub {
            return NetworkPolicy.ConnectionVerdict(kind: .allow, rule: "SSH agent forwarding (github.com:22)", ruleIndex: nil)
        }
        // 599i: the renewal of this sandbox's ChatGPT sign-in is answered by the proxy itself, so its host is
        // reached (decrypted) even when the policy does not allow it — every OTHER request there is still judged.
        if port == 443, host.lowercased() == OpenAIAccess.authHost, chatgptRenewal != nil,
           policy.evaluateConnection(host: host, port: port).kind == .deny {
            return NetworkPolicy.ConnectionVerdict(kind: .inspect, rule: "ChatGPT sign-in renewal (answered by Dozable on the Mac)", ruleIndex: nil)
        }
        let v = policy.evaluateConnection(host: host, port: port)
        // 617 PROFILING SEAM: every allowed HTTPS connection is decrypted so each request (host, method, path, which
        // credential rode it) is logged — the network profile of an agent (`make profile-agents`). Nothing else changes:
        // the policy still judges every request.
        if inspectEverythingForProfiling, v.kind == .allow, port == 443, IPv4CIDR.parseAddress(host) == nil {
            return NetworkPolicy.ConnectionVerdict(kind: .inspect, rule: v.rule, ruleIndex: v.ruleIndex)
        }
        return v
    }

    /// 617 PROFILING SEAM (`DOZ_TEST_PROFILE_NETWORK=1`, set by the host only from that variable): decrypt and log every
    /// allowed HTTPS request. Used by the network profiler in a scratch store; never on by default.
    public var inspectEverythingForProfiling: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _inspectEverything }
        set { lock.lock(); _inspectEverything = newValue; lock.unlock() }
    }
    private var _inspectEverything = false

    /// 599i TEST SEAM: the OpenAI hosts' upstream leg (chatgpt.com, api.openai.com, auth.openai.com) goes
    /// to a fake OpenAI, trusting ONLY its CA. The host sets it only from `DOZ_TEST_OPENAI_UPSTREAM` +
    /// `DOZ_TEST_OPENAI_CA`.
    public var openaiUpstreamForTests: UpstreamOverride? {
        get { lock.lock(); defer { lock.unlock() }; return _openaiUpstream }
        set { lock.lock(); _openaiUpstream = newValue; lock.unlock() }
    }
    private var _openaiUpstream: UpstreamOverride?

    /// 599i: Codex's refresh of a ChatGPT sign-in (`POST auth.openai.com/oauth/token`) is ANSWERED HERE,
    /// never forwarded: the refresh token in the guest is a placeholder, and the Mac holds (and renews)
    /// the real one. `answer` gets the request body and returns the whole response; nil = the body
    /// carried no placeholder of this sandbox's (then the request is judged by the policy like any other).
    public struct ChatGPTRenewal: Sendable {
        public var answer: @Sendable (_ body: [UInt8]) -> [UInt8]?
        public init(answer: @escaping @Sendable (_ body: [UInt8]) -> [UInt8]?) { self.answer = answer }
    }
    public var chatgptRenewal: ChatGPTRenewal? {
        get { lock.lock(); defer { lock.unlock() }; return _chatgptRenewal }
        set { lock.lock(); _chatgptRenewal = newValue; lock.unlock() }
    }
    private var _chatgptRenewal: ChatGPTRenewal?
    /// The most a renewal request's body may be (it is held whole before it is answered).
    static let maximumRenewalBody = 64 << 10

    /// 599i: whether a request is Codex's renewal of a ChatGPT sign-in (answered by the proxy).
    func isChatGPTRenewal(host: String, method: String, path: String) -> Bool {
        chatgptRenewal != nil && host.lowercased() == OpenAIAccess.authHost && method == "POST" && path == OpenAIAccess.tokenPath
    }

    /// 617 TEST SEAM: the hosts of the key providers new in 617 (api.x.ai, generativelanguage.googleapis.com) go to a
    /// fake provider, trusting ONLY its CA. The host sets it only from `DOZ_TEST_PROVIDER_UPSTREAM` + `DOZ_TEST_PROVIDER_CA`.
    public var providerUpstreamForTests: UpstreamOverride? {
        get { lock.lock(); defer { lock.unlock() }; return _providerUpstream }
        set { lock.lock(); _providerUpstream = newValue; lock.unlock() }
    }
    private var _providerUpstream: UpstreamOverride?
    /// 617 TEST SEAM: more hosts that go to that fake (`DOZ_TEST_PROVIDER_HOSTS` — a custom key's host in a VM proof).
    public var providerSeamHostsForTests: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return _providerSeamHosts }
        set { lock.lock(); _providerSeamHosts = newValue; lock.unlock() }
    }
    private var _providerSeamHosts: Set<String> = []

    /// 617 (models@1): hosts decrypted even with no binding of theirs, so the leak guard sees a placeholder sent there
    /// (a recipe agent's sandbox: every model source's hosts — its key goes to ONE of them, and a placeholder sent to
    /// any other is refused, never tunnelled unseen). A request there that carries none passes as before.
    public var leakGuardHosts: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return _leakGuardHosts }
        set { lock.lock(); _leakGuardHosts = newValue; lock.unlock() }
    }
    private var _leakGuardHosts: Set<String> = []

    /// 660: the ONE port of this Mac this sandbox was made with (the model server it uses), reached by the name
    /// `MacModelServer.hostName` and routed to 127.0.0.1:PORT — nil: none. 691: it is one entry (`.model`) of the route's
    /// list (`hostPorts`); setting it adds or replaces that entry, nil removes it. Not a policy rule: no preset or edit
    /// widens it, and every other way to this Mac's loopback is refused (`Wire.connectTCP`).
    public var macModelPort: UInt16? {
        get { lock.lock(); defer { lock.unlock() }; return _macModelPort }
        set { lock.lock(); _macModelPort = newValue; lock.unlock() }
    }
    private var _macModelPort: UInt16?

    /// 691: the ports of this Mac this sandbox or session may reach, as `host.dozable.internal:PORT` (or the older
    /// `mac.dozable.internal:PORT`) — given at launch (`--host-port`), added live (`doz net allow NAME host:PORT`), and the
    /// model server's (`macModelPort`, origin `.model`, always listed). Setting it replaces the launch and live entries
    /// (a `.model` entry given here is ignored: `macModelPort` owns it). Never a policy rule.
    public var hostPorts: [HostPort] {
        get {
            lock.lock(); defer { lock.unlock() }
            var out = _hostPorts
            if let m = _macModelPort {
                if let i = out.firstIndex(where: { $0.port == m }) { out[i].origin = .model } else { out.append(HostPort(port: m, origin: .model)) }
            }
            return out.sorted { $0.port < $1.port }
        }
        set {
            var seen = Set<UInt16>()
            let kept = newValue.filter { $0.origin != .model && seen.insert($0.port).inserted }
            lock.lock(); _hostPorts = kept; lock.unlock()
        }
    }
    private var _hostPorts: [HostPort] = []

    /// 691: what a tagged port's plain-HTTP requests say in `X-Dozable-Session` — the sandbox's name, or
    /// `@mac/<session>` (nil: nothing is added, even for a tagged port; an incoming copy is still removed).
    public var sessionLabel: String? {
        get { lock.withLock { _sessionLabel } }
        set { lock.withLock { _sessionLabel = newValue } }
    }
    private var _sessionLabel: String?

    /// 691: the route's entry for `port` (nil: not open).
    func hostPort(_ port: UInt16) -> HostPort? { hostPorts.first { $0.port == port } }

    /// 660 → 691: the verdict for a connection to the route's names — `host.dozable.internal` and its alias
    /// `mac.dozable.internal` (nil: `host` is another name). Allowed iff the port is in the list AND is not one of
    /// Dozable's own listeners now (`HostRoute.refusal` — judged at each connection: a dashboard may start later on a
    /// granted port). The proxy then dials 127.0.0.1:PORT only.
    func macRoute(host: String, port: UInt16) -> NetworkPolicy.ConnectionVerdict? {
        guard HostRoute.isHost(host) else { return nil }
        let whom = servesFencedSession ? "this session" : "this sandbox"
        let list = hostPorts
        guard !list.isEmpty else {
            return NetworkPolicy.ConnectionVerdict(kind: .deny, rule: "no port of this Mac is open to \(whom)", ruleIndex: nil)
        }
        guard let entry = list.first(where: { $0.port == port }) else {
            if list.count == 1, let only = list.first {
                return NetworkPolicy.ConnectionVerdict(kind: .deny, rule: "only port \(only.port) of this Mac is open to \(whom)"
                                                       + (only.origin == .model ? " (its model server)" : ""), ruleIndex: nil)
            }
            return NetworkPolicy.ConnectionVerdict(kind: .deny, rule: "only ports \(HostRoute.numbers(list.map(\.port))) of this Mac are open to \(whom)", ruleIndex: nil)
        }
        if let why = HostRoute.refusal(port: Int(port)) {
            return NetworkPolicy.ConnectionVerdict(kind: .deny, rule: why, ruleIndex: nil)
        }
        if entry.origin == .model {
            return NetworkPolicy.ConnectionVerdict(kind: .allow, rule: "this Mac's port \(port) (the model server this sandbox was made with)", ruleIndex: nil)
        }
        return NetworkPolicy.ConnectionVerdict(kind: .allow, rule: "this Mac's port \(port)", ruleIndex: nil)
    }

    /// 599d test seam: where a GitHub host's upstream leg goes instead (nil: the real host). 599i: and the OpenAI hosts'.
    /// 617: and the key providers'.
    func upstreamOverride(for host: String) -> UpstreamOverride? {
        if let o = openaiUpstreamForTests, OpenAIAccess.isOpenAIHost(host) { return o }
        if let o = providerUpstreamForTests, KeyProviders.seamHosts.contains(host.lowercased()) || providerSeamHostsForTests.contains(host.lowercased()) { return o }
        guard let o = githubUpstreamForTests, GitHubAccess.credentialHosts.contains(host.lowercased()) else { return nil }
        return o
    }

    /// DNS: the policy's answer, and github.com while the SSH agent is forwarded.
    func allowsName(_ name: String) -> Bool {
        policy.allowsName(name) || (sshToGitHub && name.lowercased() == "github.com")
    }

    // MARK: listening

    /// Accept the guest's connections on `instance`'s vsock port. Call again after every wake from
    /// disk: a VM stop drops the host's vsock listeners (580.03), and restoring does not bring them back.
    public func listen(on instance: VZVirtualMachineInstance) throws {
        stopListening()
        let l = try instance.listen(Self.vsockPort)
        lock.lock()
        listener = l
        acceptTask = Task.detached { [weak self] in
            for await fh in l {
                let fd = fh.fileDescriptor
                guard let self else { close(fd); continue }
                Thread.detachNewThread { self.handle(fd) }
            }
        }
        lock.unlock()
    }

    public func stopListening() {
        lock.lock()
        let l = listener, t = acceptTask
        listener = nil; acceptTask = nil
        lock.unlock()
        try? l?.finish()
        t?.cancel()
    }

    public var isListening: Bool { lock.lock(); defer { lock.unlock() }; return listener != nil }

    // MARK: the guest's view

    /// What every guest command and session of a proxied sandbox gets: the proxy, and the
    /// sandbox CA for the tools that do not read the system trust store.
    public var guestEnvironment: [String: String] {
        var e: [String: String] = [:]
        for k in ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"] { e[k] = Self.proxyURL }
        for k in ["NO_PROXY", "no_proxy"] { e[k] = "localhost,127.0.0.1,::1" }
        if ca != nil {
            e["NODE_EXTRA_CA_CERTS"] = Self.guestCAPath
            for k in ["SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO"] { e[k] = Self.guestCABundlePath }
        }
        return e
    }

    /// The privileged script a fresh boot runs (after the CA certificate is copied to
    /// `guestCAPath` and the shim to `guestShimPath`): trust the CA system-wide (the bundle every
    /// distro's TLS reads, plus `update-ca-certificates`' source directory so a later run keeps
    /// it), build the combined bundle the environment points at, and start the shim. Idempotent.
    public static func guestSetupScript(withCA: Bool) -> String {
        var s = "set -e; "
        if withCA {
            s += """
            mkdir -p /etc/doz /usr/local/share/ca-certificates; chmod 644 \(guestCAPath); \
            cp \(guestCAPath) /usr/local/share/ca-certificates/doz-ca.crt; \
            sys=; for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem; do \
            if [ -f "$f" ]; then sys=$f; break; fi; done; \
            if [ -n "$sys" ]; then line=$(sed -n 2p \(guestCAPath)); grep -qF "$line" "$sys" || cat \(guestCAPath) >> "$sys"; \
            cat "$sys" > \(guestCABundlePath); else mkdir -p /etc/ssl/certs; cat \(guestCAPath) > /etc/ssl/certs/ca-certificates.crt; \
            cat \(guestCAPath) > \(guestCABundlePath); fi; chmod 644 \(guestCABundlePath);
            """
        }
        s += "\(guestShimPath) up -p \(vsockPort)"
        return s
    }

    // MARK: one connection

    func handle(_ fd: Int32) {
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        guard let header = Wire.readLine(fd) else { return }
        let parts = header.split(separator: " ").map(String.init)
        guard parts.first == "DOZ1", parts.count >= 2 else { return }
        switch parts[1] {
        case "P": handleProxy(fd)
        case "T" where parts.count == 4: handleTransparent(fd, ip: parts[2], port: UInt16(parts[3]) ?? 0)
        case "D": handleDNS(fd)
        default: break
        }
    }

    // MARK: DNS

    func handleDNS(_ fd: Int32) {
        guard let l = Wire.readExact(fd, 2), let q = Wire.readExact(fd, Int(l[0]) << 8 | Int(l[1])) else { return }
        let t0 = ContinuousClock.now
        let reply = answer(q)
        _ = Wire.writeAll(fd, [UInt8(reply.bytes.count >> 8), UInt8(reply.bytes.count & 0xff)] + reply.bytes)
        guard let name = reply.name else { return }
        log.upsert(ConnectionRecord(kind: .dns, host: name, verdict: reply.allowed ? .allowed : .denied,
                                    rule: reply.rule, bytesUp: q.count, bytesDown: reply.bytes.count,
                                    latencyMs: milliseconds(since: t0), detail: reply.summary))
    }

    struct DNSReply { var bytes: [UInt8]; var name: String?; var allowed: Bool; var rule: String; var summary: String }

    /// Judge and answer one DNS query. A denied name gets NXDOMAIN; A records come from the Mac's
    /// resolver (and are remembered, so a redirected TCP connection to that address is judged by
    /// name); AAAA and every other type get an empty answer — the guest has no IPv6 path.
    func answer(_ q: [UInt8]) -> DNSReply {
        guard let question = DNSMessage.question(q) else {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: min(q.count, 12), rcode: 1, answers: []),
                            name: nil, allowed: false, rule: "", summary: "malformed")
        }
        let (name, qtype, qEnd) = question
        // 594 W29: the sandbox's OWN name (its hostname — sudo looks it up) is answered here: 127.0.1.1,
        // never judged by the policy, never logged (the guest's /etc/hosts says the same; this is the
        // belt to that brace, for anything that asks DNS anyway).
        if let own = ownName, name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == own {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: qtype == 1 ? [0x7F00_0101] : []),
                            name: nil, allowed: true, rule: "", summary: "the sandbox's own name")
        }
        // 617: `localhost` (and any name under it — RFC 6761) is the loopback, answered here and never judged or logged:
        // a program that asks DNS for it instead of reading /etc/hosts (Antigravity CLI does, at start-up) is no refusal.
        let bare = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if bare == "localhost" || bare.hasSuffix(".localhost") {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: qtype == 1 ? [0x7F00_0001] : []),
                            name: nil, allowed: true, rule: "", summary: "the loopback")
        }
        // 660 → 691: this Mac, by the route's names (`host.dozable.internal`, `mac.dozable.internal`) — answered here (a
        // synthetic address the proxy recognises) while any port of this Mac is open to it; never the policy's (no preset
        // widens it). No port: NXDOMAIN.
        if HostRoute.isHost(bare) {
            let open = hostPorts.map(\.port)
            guard !open.isEmpty else {
                return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 3, answers: []), name: bare,
                                allowed: false, rule: "no port of this Mac is open to \(servesFencedSession ? "this session" : "this sandbox")",
                                summary: "type \(qtype) → NXDOMAIN")
            }
            let rule = open.count == 1 ? "this Mac's port \(open[0])" : "this Mac's ports \(HostRoute.numbers(open))"
            guard qtype == 1 else {
                return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: []), name: bare,
                                allowed: true, rule: rule, summary: "type \(qtype) → no records (IPv4 only)")
            }
            // The name asked is remembered for the synthetic address (a redirected connection is logged by it).
            lock.lock(); names[MacModelServer.syntheticAddress] = bare; lock.unlock()
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: [MacModelServer.syntheticAddress]), name: bare,
                            allowed: true, rule: rule, summary: "A → this Mac (only " + (open.count == 1 ? "port " : "ports ") + HostRoute.numbers(open) + ")")
        }
        let pol = policy
        guard allowsName(name) else {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 3, answers: []), name: name,
                            allowed: false, rule: pol.evaluate(host: name, port: 443).rule, summary: "type \(qtype) → NXDOMAIN (policy)")
        }
        let rule = pol.evaluate(host: name, port: 443).rule
        guard qtype == 1 else {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: []), name: name,
                            allowed: true, rule: rule, summary: "type \(qtype) → no records (IPv4 only)")
        }
        let addrs = Self.resolveIPv4(name)
        guard !addrs.isEmpty else {
            return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 3, answers: []), name: name,
                            allowed: true, rule: rule, summary: "A → NXDOMAIN")
        }
        lock.lock()
        if names.count > 4096 { names.removeAll() }
        for a in addrs { names[a] = name.lowercased() }
        lock.unlock()
        return DNSReply(bytes: DNSMessage.response(to: q, questionEnd: qEnd, rcode: 0, answers: addrs), name: name,
                        allowed: true, rule: rule, summary: "A → " + addrs.map(Self.dotted).joined(separator: ", "))
    }

    static func resolveIPv4(_ name: String) -> [UInt32] {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(first) }
        var out: [UInt32] = []
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let v = a.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if !out.contains(v) { out.append(v) }
            ai = a.pointee.ai_next
        }
        return out
    }

    static func dotted(_ v: UInt32) -> String { "\(v >> 24).\(v >> 16 & 0xff).\(v >> 8 & 0xff).\(v & 0xff)" }

    /// The name the guest resolved `ip` from (via this proxy's DNS), if any.
    func name(for ip: String) -> String? {
        guard let v = IPv4CIDR.parseAddress(ip) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return names[v]
    }

    // MARK: 683 M4 — a fenced session's door for gh

    /// Requests that arrive IN THE CLEAR on a fenced session's own door (`gh`'s `http_unix_socket`: Go on macOS trusts only
    /// the system's certificates, never a session's CA, so the decrypting tunnel cannot serve it) for one of `hosts` —
    /// served exactly as the inside of a decrypted tunnel to HOST:443: the policy, the placeholder swap, GitHub's
    /// read-only gate, the leak guard, the log. Any other Host is refused (403). The head must arrive within `deadline`.
    public func serveUnwrapped(_ fd: Int32, hosts: Set<String>, deadline: Duration = .seconds(5)) {
        var pending: [UInt8] = []
        guard let head = Wire.readHead(fd, into: &pending, deadline: .now + deadline), let h = HTTPHead(head) else { return }
        let host = (h.value("host") ?? "").split(separator: ":").first.map { $0.lowercased() } ?? ""
        let t0 = ContinuousClock.now
        var rec = ConnectionRecord(kind: .connect, host: host.isEmpty ? "?" : host, port: 443, verdict: .allowed, rule: "this session's door for gh", open: true)
        guard hosts.contains(host) else {
            rec.verdict = .denied
            rec.open = false
            rec.detail = "only \(hosts.sorted().joined(separator: ", ")) through this door"
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.forbidden("this door of a fenced session serves GitHub only (\(host.isEmpty ? "no Host" : host))"))
            return
        }
        let v = connectionVerdict(host: host, port: 443)
        rec.rule = v.rule
        if v.kind == .deny {
            rec.verdict = .denied
            rec.open = false
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.denial(host: "\(host):443", rule: v.rule))
            return
        }
        rec.decrypted = true
        log.upsert(rec)
        intercept(fd, host: host, port: 443, ca: nil, leftover: head + pending, tunnel: &rec, t0: t0)
        rec.open = false
        rec.durationMs = milliseconds(since: t0)
        log.upsert(rec)
    }

    // MARK: the HTTP proxy port

    func handleProxy(_ fd: Int32) {
        var pending: [UInt8] = []
        guard let head = Wire.readHead(fd, into: &pending), let h = HTTPHead(head) else { return }
        serveProxyRequest(fd, head: head, parsed: h, pending: pending)
    }

    /// One proxy request whose head was read: CONNECT (a tunnel) or an absolute-form plain-HTTP request.
    func serveProxyRequest(_ fd: Int32, head: [UInt8], parsed h: HTTPHead, pending: [UInt8]) {
        if h.method == "CONNECT" {
            let (host, port) = Self.splitHostPort(h.target, defaultPort: 443)
            tunnel(fd, host: host, port: port, kind: .connect, leftover: pending, connectReply: true)
        } else {
            plainHTTP(fd, head: head, parsed: h, leftover: pending)
        }
    }

    /// 691: a header value Dozable writes — printable ASCII only, no CR/LF (a name can never inject a field).
    static func isHeaderSafe(_ v: String) -> Bool {
        !v.isEmpty && v.utf8.count <= 200 && v.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    static func splitHostPort(_ s: String, defaultPort: UInt16) -> (String, UInt16) {
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            return (host, rest.hasPrefix(":") ? UInt16(rest.dropFirst()) ?? defaultPort : defaultPort)
        }
        let p = s.split(separator: ":", maxSplits: 1).map(String.init)
        return (p[0].lowercased(), p.count == 2 ? UInt16(p[1]) ?? defaultPort : defaultPort)
    }

    /// 606: what a sandbox is told when it tries to reach one of Dozable's own dashboards on this Mac.
    static let dashboardRefusal = "Dozable's own dashboard on this Mac is never reachable from a sandbox"
    /// 660: what a sandbox is told when it tries to reach this Mac's loopback any other way than its one named port.
    static let loopbackRefusal = "this Mac's own loopback (127.0.0.1, localhost, ::1) is never reachable from a sandbox — a port of this Mac opened to it (--host-port PORT, or its model server's) is reached as \(HostRoute.hostName):PORT (or \(MacModelServer.hostName):PORT)"
    /// 683: the same for a fenced session on this Mac (its own ports are `--local-port`; 691: a service on this Mac is
    /// reached by the route's name, for a port opened with `--host-port`).
    static let fenceLoopbackRefusal = "this Mac's own loopback (127.0.0.1, localhost, ::1) is never reached through the proxy — a service on this Mac is reached as \(HostRoute.hostName):PORT for a port opened with --host-port PORT; a fenced session reaches its own ports directly (doz run @mac --local-port N)"
    var loopbackRefusalText: String { servesFencedSession ? Self.fenceLoopbackRefusal : Self.loopbackRefusal }
    /// 683: an address the strict guard refuses.
    static func addressRefusal(_ why: String) -> String { "\(why) is never reachable through the proxy, whatever the permissions" }
    /// 683 (M2b): the same, as a sandbox is told — with the one way to this Mac it has, when the address was this Mac's.
    func addressRefusalText(_ why: String) -> String {
        let text = Self.addressRefusal(why)
        guard !servesFencedSession, why.contains("this Mac") else { return text }
        return text + " — a port of this Mac opened to it (--host-port PORT, or its model server's) is reached as \(HostRoute.hostName):PORT (or \(MacModelServer.hostName):PORT)"
    }

    /// 683: which resolved addresses are refused, whatever the policy. M2b: `.strict` for EVERY proxy — a sandbox's (its
    /// traffic leaves from this Mac, so the Mac's own addresses, link-local and cloud metadata are as much the Mac's as
    /// its loopback), a bake's and a fenced session's. The deliberate ways to this Mac never meet it: the named port
    /// (`macRoute` → 127.0.0.1, `allowLoopback`) and the guarded test seams. nil: the loopback rule alone (660) — nothing
    /// in the product sets it.
    public var addressGuard: AddressGuard? {
        get { lock.withLock { _addressGuard } }
        set { lock.withLock { _addressGuard = newValue } }
    }
    private var _addressGuard: AddressGuard? = .strict

    /// 683: this proxy serves a fenced session on this Mac (its refusals name the fence's own ways, not a sandbox's).
    public var servesFencedSession: Bool {
        get { lock.withLock { _servesFencedSession } }
        set { lock.withLock { _servesFencedSession = newValue } }
    }
    private var _servesFencedSession = false

    /// 683 TEST SEAM: names a fenced session's proxy dials at a fake upstream on this Mac's loopback instead (the host sets
    /// it only from `DOZ_TEST_FENCE_UPSTREAMS`, in a guarded run): `name → (127.0.0.1, port)`. Nothing else reaches it.
    public var fenceUpstreamsForTests: [String: UpstreamAddress] {
        get { lock.withLock { _fenceUpstreams } }
        set { lock.withLock { _fenceUpstreams = newValue } }
    }
    private var _fenceUpstreams: [String: UpstreamAddress] = [:]
    public struct UpstreamAddress: Sendable, Equatable {
        public var host: String
        public var port: UInt16
        public init(host: String, port: UInt16) { self.host = host; self.port = port }
    }
    /// 692 TEST SEAM: whether this Mac counts as on a Tailscale network (nil: its interfaces decide — the product). The host
    /// sets it only from `DOZ_TEST_TAILSCALE_UP=1` in a guarded run.
    public var tailscaleUpForTests: Bool? {
        get { lock.withLock { _tailscaleUp } }
        set { lock.withLock { _tailscaleUp = newValue } }
    }
    private var _tailscaleUp: Bool?

    /// 692: this Mac has an interface address in 100.64.0.0/10 now (Tailscale is up here).
    var macOnTailscale: Bool { tailscaleUpForTests ?? TailscaleRange.macIsOn(AddressGuard.interfaceAddresses()) }

    func fenceUpstreamForTests(_ host: String) -> UpstreamAddress? {
        let m = fenceUpstreamsForTests
        return m.isEmpty ? nil : m[host.lowercased()]
    }

    /// A tunnel to host:port — through CONNECT (`connectReply`) or a redirected connection.
    func tunnel(_ fd: Int32, host: String, port: UInt16, kind: ConnectionRecord.Kind, leftover: [UInt8], connectReply: Bool,
                connectTo: String? = nil) {
        let t0 = ContinuousClock.now
        // 660: this Mac's one named port is its own verdict (never decrypted: nothing is bound there).
        let mac = macRoute(host: host, port: port)
        let v = mac ?? connectionVerdict(host: host, port: port)
        var rec = ConnectionRecord(kind: kind, host: host, port: port, verdict: .allowed, rule: v.rule, open: true)
        // A credential is only ever inserted into HTTPS; SSH (599d, port 22) is end-to-end and passes as it is.
        let bound = mac == nil && (vault.boundHosts.contains(host) || leakGuardHosts.contains(host.lowercased())) && port != 22
        let decrypt = (bound || v.kind == .inspect) && IPv4CIDR.parseAddress(host) == nil
        if v.kind == .deny || (v.kind == .inspect && (ca == nil || !decrypt)) {
            rec.verdict = .denied
            rec.open = false
            rec.detail = v.kind == .deny ? nil : "needs request inspection, which this tunnel cannot have"
            log.upsert(rec)
            if connectReply {
                let answer = Self.denial(host: "\(host):\(port)", rule: v.rule,
                                         hint: mac == nil ? refusalHint(host: host, byRule: v.ruleIndex != nil) : nil)
                // 775: a refused HTTPS host is answered INSIDE the tunnel, so the program prints the refusal (curl showed only
                // "CONNECT tunnel failed, response 403", and a program's own error read like a network failure).
                if v.kind == .deny, mac == nil, port == 443, let ca, IPv4CIDR.parseAddress(host) == nil {
                    refuseInsideTLS(fd, host: host, ca: ca, leftover: leftover, answer: answer)
                } else {
                    _ = Wire.writeAll(fd, answer)
                }
            }
            return
        }
        if decrypt, let ca {
            if connectReply { _ = Wire.writeAll(fd, Array("HTTP/1.1 200 Connection established\r\n\r\n".utf8)) }
            rec.decrypted = true
            log.upsert(rec)
            intercept(fd, host: host, port: port, ca: ca, leftover: leftover, tunnel: &rec, t0: t0)
            rec.open = false
            rec.durationMs = milliseconds(since: t0)
            log.upsert(rec)
            return
        }
        // 683 TEST SEAM: a fenced session's fake upstream on this Mac's loopback, by name.
        let seam = fenceUpstreamForTests(host)
        let target = seam?.host ?? (mac != nil ? "127.0.0.1" : (connectTo ?? host))
        let dialPort = seam?.port ?? port
        if seam == nil, LocalDashboards.refuses(host: target, port: port) {
            rec.verdict = .denied
            rec.open = false
            rec.detail = Self.dashboardRefusal
            log.upsert(rec)
            if connectReply { _ = Wire.writeAll(fd, Self.forbidden(Self.dashboardRefusal)) }
            return
        }
        if mac == nil, seam == nil, MacModelServer.resolvesToLoopback(target) {
            rec.verdict = .denied
            rec.open = false
            rec.detail = loopbackRefusalText
            log.upsert(rec)
            if connectReply { _ = Wire.writeAll(fd, Self.forbidden(loopbackRefusalText)) }
            return
        }
        let (up, refused) = Wire.connectTCPGuarded(target, dialPort, allowLoopback: mac != nil || seam != nil, guard: addressGuard)
        rec.latencyMs = milliseconds(since: t0)
        if up < 0, let refused, addressGuard != nil {
            rec.verdict = .denied
            rec.open = false
            rec.detail = addressRefusalText(refused)
            log.upsert(rec)
            if connectReply { _ = Wire.writeAll(fd, Self.forbidden(addressRefusalText(refused))) }
            return
        }
        guard up >= 0 else {
            rec.verdict = .failed
            rec.open = false
            rec.detail = "could not connect from the Mac"
            log.upsert(rec)
            if connectReply { _ = Wire.writeAll(fd, Array("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) }
            return
        }
        defer { close(up) }
        log.upsert(rec)
        if connectReply { _ = Wire.writeAll(fd, Array("HTTP/1.1 200 Connection established\r\n\r\n".utf8)) }
        if !leftover.isEmpty { _ = Wire.writeAll(up, leftover); rec.bytesUp += leftover.count }
        let (u, d) = Wire.relay(fd, up)
        rec.bytesUp += u; rec.bytesDown = d
        rec.open = false
        rec.durationMs = milliseconds(since: t0)
        log.upsert(rec)
    }

    /// One absolute-form plain-HTTP request (the proxy port without CONNECT). Judged with its
    /// method and path; sent upstream with `Connection: close`; only that request's body is
    /// forwarded, so a pipelined second request cannot slip past the policy.
    func plainHTTP(_ fd: Int32, head given: [UInt8], parsed parsedGiven: HTTPHead, leftover: [UInt8]) {
        var head = given, h = parsedGiven
        let t0 = ContinuousClock.now
        guard let url = URL(string: h.target), let host = url.host?.lowercased(), url.scheme?.lowercased() == "http" else {
            _ = Wire.writeAll(fd, Array("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }
        let port = UInt16(url.port ?? 80)
        var path = url.path.isEmpty ? "/" : url.path
        let pathOnly = path
        if let q = url.query { path += "?" + q }
        // 660: this Mac's one named port is its own verdict, never the policy's.
        let mac = macRoute(host: host, port: port)
        let v = mac.map { NetworkPolicy.Verdict(action: $0.kind == .allow ? .allow : .deny, rule: $0.rule, ruleIndex: nil) }
            ?? policy.evaluate(host: host, port: port, method: h.method, path: pathOnly)
        var rec = ConnectionRecord(kind: .http, host: host, port: port, method: h.method, path: pathOnly, verdict: .allowed, rule: v.rule, open: true)
        if v.action == .deny {
            rec.verdict = .denied; rec.open = false
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.denial(host: "\(host):\(port) \(h.method) \(pathOnly)", rule: v.rule,
                                              hint: mac == nil ? refusalHint(host: host, byRule: v.ruleIndex != nil) : nil))
            return
        }
        // A placeholder has no business on plain HTTP (secrets are only ever sent over TLS) — 692: but for a launch secret's,
        // to this Mac's route or a Tailscale address (`PlainHTTPSecretRule`), swapped by the vault for exactly its host and
        // port. `tailscaleDial`: every address the dial resolves must then be in 100.64.0.0/10.
        var tailscaleDial = false
        let seamForSecret = fenceUpstreamForTests(host)
        let tokens = CredentialVault.placeholders(inHead: head)
        if !tokens.isEmpty {
            let bindings = tokens.map { t in vault.binding(ofPlaceholder: t).flatMap { vault.binding($0) } }
            func refuse(_ why: String, credential: String? = nil) {
                rec.verdict = .denied; rec.open = false; rec.credential = credential ?? "rejected: \(why)"
                rec.credentialUse = CredentialUse(binding: bindings.compactMap { $0?.id }.first, via: "rejected", ok: false)
                log.upsert(rec)
                _ = Wire.writeAll(fd, Self.forbidden(why))
            }
            let verdict = PlainHTTPSecretRule.judge(bindings: bindings, host: host, port: port, macOnTailscale: macOnTailscale,
                                                    throughSeam: seamForSecret != nil)
            switch verdict {
            case .notSecrets:
                refuse("a credential placeholder may not be sent to \(host) (plain HTTP)", credential: "rejected: a credential placeholder over plain HTTP")
                return
            case .refuse(let why):
                refuse(why)
                return
            case .unknown, .swap:
                // Plain HTTP never injects: only a placeholder the request carries is ever swapped.
                switch vault.rewrite(head: head, host: host, port: port, inject: false) {
                case .swapped(let out, let b) where verdict != .unknown:
                    // Re-read after the swap, before the head is rebuilt (the tag, Connection: close).
                    guard let again = HTTPHead(out) else { refuse("unreadable request"); return }
                    head = out
                    h = again
                    rec.credential = "swapped \(b)"; rec.credentialUse = .swapped(b)
                    if case .swap(let ts) = verdict { tailscaleDial = ts }
                case .reject(let why):
                    refuse(why)
                    return
                case .refuse(let code, let why):
                    rec.verdict = .denied; rec.open = false
                    rec.credential = code == 401 ? "unavailable: \(why)" : "refused: \(why)"
                    rec.credentialUse = code == 401 ? .unavailable : .refused
                    log.upsert(rec)
                    _ = Wire.writeAll(fd, Self.refusal(host: host, code, why))
                    return
                default:
                    refuse("a credential placeholder may not be sent to \(host) (plain HTTP)", credential: "rejected: a credential placeholder over plain HTTP")
                    return
                }
            }
        }
        // Rebuild the head: origin-form target, no proxy fields, Connection: close.
        // 691: a port of this Mac opened with `:tag` — every `X-Dozable-Session` the program sent is removed (any case,
        // every copy, a name padded with spaces included) and ONE is added naming the sandbox or session. Without the tag
        // the route is transparent: the field passes untouched.
        let tagged = mac?.kind == .allow && hostPort(port)?.tag == true
        let sessionField = HostRoute.sessionHeader.lowercased()
        var out = Array("\(h.method) \(path) \(h.version)\r\n".utf8)
        for f in h.fields where !["connection", "proxy-connection", "proxy-authorization", "keep-alive"].contains(f.name) {
            if tagged, f.name.trimmingCharacters(in: .whitespaces) == sessionField { continue }
            out += head[f.nameRange.lowerBound..<f.valueRange.upperBound]
            out += [13, 10]
        }
        if tagged, let label = sessionLabel, Self.isHeaderSafe(label) { out += Array("\(HostRoute.sessionHeader): \(label)\r\n".utf8) }
        out += Array("Connection: close\r\n\r\n".utf8)
        let seam = fenceUpstreamForTests(host)
        let target = seam?.host ?? (mac != nil ? "127.0.0.1" : host)
        if seam == nil, LocalDashboards.refuses(host: target, port: port) {
            rec.verdict = .denied; rec.open = false; rec.detail = Self.dashboardRefusal
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.forbidden(Self.dashboardRefusal))
            return
        }
        if mac == nil, seam == nil, MacModelServer.resolvesToLoopback(target) {
            rec.verdict = .denied; rec.open = false; rec.detail = loopbackRefusalText
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.forbidden(loopbackRefusalText))
            return
        }
        // 692: a launch secret swapped for a Tailscale destination: EVERY address the dial resolves must be in 100.64.0.0/10
        // (judged on the list it dials — a rebinding cannot slip through). The test seam's literal is judged by `judge`.
        let tailscaleWhy = "\(host) resolves to an address outside \(TailscaleRange.cidr)"
        let requireTailscale = tailscaleDial && seam == nil
        let (up, refused) = Wire.connectTCPGuarded(target, seam?.port ?? port, allowLoopback: mac != nil || seam != nil, guard: addressGuard,
                                                   require: requireTailscale ? { TailscaleRange.contains($0) } : nil, requireWhy: tailscaleWhy)
        rec.latencyMs = milliseconds(since: t0)
        if up < 0, requireTailscale, refused == tailscaleWhy {
            let why = PlainHTTPSecretRule.message(host: host, port: port) + " (\(tailscaleWhy))"
            rec.verdict = .denied; rec.open = false; rec.detail = tailscaleWhy; rec.credential = "rejected: \(why)"; rec.credentialUse = .rejected
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.forbidden(why))
            return
        }
        if up < 0, let refused, addressGuard != nil {
            rec.verdict = .denied; rec.open = false; rec.detail = addressRefusalText(refused)
            log.upsert(rec)
            _ = Wire.writeAll(fd, Self.forbidden(addressRefusalText(refused)))
            return
        }
        guard up >= 0 else {
            rec.verdict = .failed; rec.open = false; rec.detail = "could not connect from the Mac"
            log.upsert(rec)
            _ = Wire.writeAll(fd, Array("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }
        defer { close(up) }
        log.upsert(rec)
        _ = Wire.writeAll(up, out)
        rec.bytesUp = out.count
        // Forward exactly this request's body, then only relay the response.
        var reader = HTTPRequestReader()
        _ = reader.feed(head)
        var done = reader.atRequestBoundary
        func forward(_ events: [HTTPRequestReader.Event]) {
            for e in events {
                switch e {
                case .body(let b), .raw(let b): if !done { _ = Wire.writeAll(up, b); rec.bytesUp += b.count }
                case .head, .malformed: done = true
                }
            }
            if reader.atRequestBoundary { done = true }
        }
        if !leftover.isEmpty { forward(reader.feed(leftover)) }
        var buf = [UInt8](repeating: 0, count: 65536)
        var guestOpen = !done
        while true {
            var p = [pollfd(fd: guestOpen ? fd : -1, events: Int16(POLLIN), revents: 0), pollfd(fd: up, events: Int16(POLLIN), revents: 0)]
            if poll(&p, 2, -1) < 0 { if errno == EINTR { continue }; break }
            if guestOpen, p[0].revents != 0 {
                let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n <= 0 { guestOpen = false; shutdown(up, SHUT_WR) } else {
                    forward(reader.feed(Array(buf[0..<n])))
                    if done { guestOpen = false }
                }
            }
            if p[1].revents != 0 {
                let n = buf.withUnsafeMutableBytes { read(up, $0.baseAddress, $0.count) }
                if n <= 0 { break }
                if !Wire.writeAll(fd, Array(buf[0..<n])) { break }
                rec.bytesDown += n
            }
        }
        rec.open = false
        rec.durationMs = milliseconds(since: t0)
        log.upsert(rec)
    }

    // MARK: redirected TCP

    func handleTransparent(_ fd: Int32, ip: String, port: UInt16) {
        // 660: the synthetic address is always the route to this Mac (whatever the name map forgot: the older name). 691:
        // the name it was resolved by when that is remembered.
        let name = IPv4CIDR.parseAddress(ip) == MacModelServer.syntheticAddress ? (name(for: ip) ?? MacModelServer.hostName) : name(for: ip)
        let host = name ?? ip
        if port == 443, name != nil {
            // A TLS client that ignored HTTPS_PROXY: same judgement (and injection) as CONNECT.
            tunnel(fd, host: host, port: port, kind: .tcp, leftover: [], connectReply: false, connectTo: ip)
            return
        }
        let v = macRoute(host: host, port: port) ?? connectionVerdict(host: host, port: port)
        // 599d: SSH is never inspected. 692: a binding with a port (a launch secret) only on that port; this Mac's route by
        // either of its names.
        let bound = vault.isBound(host: HostRoute.isHost(host) ? HostRoute.hostName : host, port: port) && port != 22
        if v.kind != .allow || bound {
            log.upsert(ConnectionRecord(kind: .tcp, host: host, port: port, verdict: .denied, rule: v.rule,
                                        detail: v.kind == .inspect || bound ? "this host needs the HTTP proxy (request inspection)" : (name == nil ? "address not resolved through the sandbox DNS" : nil)))
            return
        }
        tunnel(fd, host: host, port: port, kind: .tcp, leftover: [], connectReply: false, connectTo: ip)
    }

    // MARK: decrypted tunnels

    /// Terminate the guest's TLS with a leaf from the sandbox CA, judge and rewrite every request,
    /// and re-encrypt to the real host (verified against the Mac's trust store).
    func intercept(_ fd: Int32, host: String, port: UInt16, ca: SandboxCA?, leftover: [UInt8], tunnel rec: inout ConnectionRecord,
                   t0: ContinuousClock.Instant) {
        let guest: EmbeddedChannel
        do {
            // 683 M4: no CA — the requests arrived in the clear (`serveUnwrapped`): the same pipeline without TLS.
            if let ca { guest = try makeServerChannel(host: host, ca: ca) } else {
                guest = EmbeddedChannel()
                try guest.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
            }
        } catch {
            rec.verdict = .failed; rec.detail = "could not make a certificate for \(host): \(error)"
            return
        }
        var upstream: TLSUpstream?
        var reader = HTTPRequestReader()
        var buf = [UInt8](repeating: 0, count: 65536)
        var guestOpen = true
        var closing = false
        var current: ConnectionRecord?
        // 588: once this connection carried the guest's own credential, none of its requests gets
        // ours injected (Claude Code's telemetry rides the same connection without auth).
        var foreignOnConnection = false
        // The binding whose secret the last request carried: a 401 answer makes the owner re-read it.
        var awaitingStatus: String?
        defer {
            // Never `finish()`: it waits on close(), and NIOSSL's close waits for the peer's
            // close_notify — a thread blocked forever per tunnel.
            guest.close(promise: nil)
            _ = Wire.drain(guest, to: fd)
            upstream?.close()
            if var c = current { c.open = false; log.upsert(c) }
        }
        func toGuest() -> Bool { Wire.drain(guest, to: fd) }
        func reject(_ status: [UInt8]) {
            guest.writeAndFlush(ByteBuffer(bytes: status), promise: nil)
            _ = toGuest()
            closing = true
        }
        // 599d: a read-only GitHub request whose BODY decides it (GraphQL, LFS) is held here — head and
        // body — until the body is whole; nothing of it goes upstream before.
        var held: (head: [UInt8], record: ConnectionRecord, kind: GitHubAccess.BodyKind, length: Int, body: [UInt8])?
        /// Open the upstream leg (once) and send `out`; false: it could not be opened (the guest was told).
        func sendUpstream(_ out: [UInt8], _ record: ConnectionRecord) -> Bool {
            var r = record
            if upstream == nil {
                let ut0 = ContinuousClock.now
                guard let u = TLSUpstream(host: host, port: port, context: clientContext, override: upstreamOverride(for: host), guard: addressGuard) else {
                    r.verdict = .failed; r.open = false; r.detail = "could not connect from the Mac"
                    log.upsert(r)
                    reject(Array("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8))
                    return false
                }
                upstream = u
                rec.latencyMs = milliseconds(since: ut0)
                r.latencyMs = rec.latencyMs
            }
            upstream?.send(out)
            r.bytesUp = out.count
            rec.bytesUp += out.count
            current = r
            log.upsert(r)
            return true
        }
        func refuseGitHub(_ record: ConnectionRecord, _ why: String) {
            var r = record
            r.verdict = .denied; r.open = false; r.credential = "refused: GitHub is read-only for this sandbox"
            r.credentialUse = CredentialUse(binding: CredentialBinding.github.id, via: "refused", ok: false)
            log.upsert(r)
            current = nil
            reject(Self.response(403, why + "\n", extra: "X-Sandbox-Policy: github\r\n"))
        }
        func releaseHeld() {
            guard let hd = held else { return }
            held = nil
            let gate = github
            switch GitHubAccess.classify(body: hd.body, kind: hd.kind, sandbox: gate?.sandbox ?? "this sandbox") {
            case .allow:
                if sendUpstream(hd.head, hd.record), !hd.body.isEmpty {
                    upstream?.send(hd.body)
                    rec.bytesUp += hd.body.count
                    current?.bytesUp += hd.body.count
                }
            case .refuse(let why):
                refuseGitHub(hd.record, why)
            case .needsBody:
                refuseGitHub(hd.record, GitHubAccess.pushOff(gate?.sandbox ?? "this sandbox", "a request Dozable could not decide was refused"))
            }
        }
        // 599i: Codex's renewal of a ChatGPT sign-in — held whole, then answered here (or, when it carries no
        // placeholder of this sandbox's, judged by the policy and forwarded like any request).
        var renewal: (head: [UInt8], record: ConnectionRecord, length: Int, body: [UInt8])?
        func finishRenewal() {
            guard let rn = renewal else { return }
            renewal = nil
            var r = rn.record
            if let gate = chatgptRenewal, let answer = gate.answer(rn.body) {
                let ok = answer.count >= 12 && Array(answer[9..<12]) == Array("200".utf8)
                r.verdict = ok ? .allowed : .denied
                r.open = false
                r.credential = ok ? "answered chatgpt renewal (the Mac renews the sign-in)" : "refused chatgpt renewal"
                r.credentialUse = .renewal(ok: ok)
                log.upsert(r)
                current = nil
                reject(answer)
                return
            }
            // Not ours: the policy decides, as for any request.
            let v = policy.evaluate(host: host, port: port, method: "POST", path: OpenAIAccess.tokenPath)
            r.rule = v.rule
            if v.action == .deny {
                r.verdict = .denied; r.open = false
                log.upsert(r)
                current = nil
                reject(Self.denial(host: "\(host) POST \(OpenAIAccess.tokenPath)", rule: v.rule))
                return
            }
            if sendUpstream(rn.head, r), !rn.body.isEmpty {
                upstream?.send(rn.body)
                rec.bytesUp += rn.body.count
                current?.bytesUp += rn.body.count
            }
        }
        func process(_ events: [HTTPRequestReader.Event]) {
            for e in events {
                if closing { return }
                switch e {
                case .malformed(let why):
                    reject(Self.forbidden("unreadable request: \(why)"))
                case .head(let raw):
                    guard let h = HTTPHead(raw) else { reject(Self.forbidden("unreadable request")); return }
                    if var c = current { c.open = false; log.upsert(c) }
                    let path = h.pathOnly
                    if isChatGPTRenewal(host: host, method: h.method, path: path) {
                        let r = ConnectionRecord(kind: .http, host: host, port: port, method: h.method, path: path,
                                                 verdict: .allowed, rule: "ChatGPT sign-in renewal (answered by Dozable on the Mac)", decrypted: true, open: true)
                        let length = Int(h.value("content-length") ?? "") ?? -1
                        guard h.value("transfer-encoding") == nil, length >= 0, length <= Self.maximumRenewalBody else {
                            var d = r; d.verdict = .denied; d.open = false; d.credential = "refused: a renewal Dozable could not read"; d.credentialUse = .renewal(ok: false)
                            log.upsert(d)
                            current = nil
                            reject(OpenAIAccess.refreshAnswer(placeholder: "", guestIDToken: nil, problem: "a sign-in renewal Dozable could not read was refused"))
                            return
                        }
                        renewal = (raw, r, length, [])
                        if length == 0 { finishRenewal() }
                        continue
                    }
                    let v = policy.evaluate(host: host, port: port, method: h.method, path: path)
                    var r = ConnectionRecord(kind: .http, host: host, port: port, method: h.method, path: path,
                                             verdict: .allowed, rule: v.rule, decrypted: true, open: true)
                    if v.action == .deny {
                        r.verdict = .denied; r.open = false
                        log.upsert(r)
                        current = nil
                        reject(Self.denial(host: "\(host) \(h.method) \(path)", rule: v.rule))
                        return
                    }
                    let decision = vault.rewrite(head: raw, host: host, port: port, inject: !foreignOnConnection)
                    awaitingStatus = nil
                    switch decision {
                    case .reject(let why):
                        r.verdict = .denied; r.open = false; r.credential = "rejected: \(why)"; r.credentialUse = .rejected
                        log.upsert(r)
                        current = nil
                        reject(Self.forbidden(why))
                        return
                    case .refuse(let code, let why):
                        r.verdict = .denied; r.open = false
                        r.credential = code == 401 ? "unavailable: \(why)" : "refused: \(why)"
                        r.credentialUse = code == 401 ? .unavailable : .refused
                        log.upsert(r)
                        current = nil
                        // 599i: in OpenAI's error shape on OpenAI's hosts (Codex shows its message). 617: and in each key
                        // provider's own shape on its hosts (xAI's is OpenAI's; Google's its own).
                        reject(Self.refusal(host: host, code, why))
                        return
                    case .swapped(_, let b): r.credential = "swapped \(b)"; r.credentialUse = .swapped(b); awaitingStatus = b
                    case .injected(_, let b): r.credential = "injected \(b)"; r.credentialUse = .injected(b); awaitingStatus = b
                    case .foreign(_, let f): r.credential = f.label; r.credentialUse = .foreign; foreignOnConnection = true
                    case .passThrough: break
                    }
                    let out = decision.head ?? raw
                    // 599d: a request carrying the user's GitHub login, judged against the sandbox's mode.
                    let usesGitHubLogin: Bool = {
                        switch decision {
                        case .swapped(_, let b), .injected(_, let b): return b == CredentialBinding.github.id
                        default: return false
                        }
                    }()
                    if usesGitHubLogin {
                        let gate = github ?? GitHubGate(mode: .read, sandbox: "this sandbox")   // no gate: the strictest
                        switch GitHubAccess.classify(mode: gate.mode, method: h.method, host: host, target: h.target, sandbox: gate.sandbox) {
                        case .allow:
                            r.credential = "swapped github (\(gate.mode.rawValue))"
                        case .refuse(let why):
                            refuseGitHub(r, why)
                            return
                        case .needsBody(let kind):
                            r.credential = "swapped github (read — body checked)"
                            if h.value("transfer-encoding") != nil {
                                refuseGitHub(r, GitHubAccess.pushOff(gate.sandbox, "a request Dozable could not check (chunked) was refused"))
                                return
                            }
                            let length = Int(h.value("content-length") ?? "0") ?? -1
                            guard length >= 0, length <= GitHubAccess.maximumBody else {
                                refuseGitHub(r, GitHubAccess.pushOff(gate.sandbox, "a request too large to check was refused"))
                                return
                            }
                            held = (out, r, kind, length, [])
                            if length == 0 { releaseHeld() }
                            continue
                        }
                    }
                    guard sendUpstream(out, r) else { return }
                case .body(let b), .raw(let b):
                    if var rn = renewal {
                        rn.body += b
                        renewal = rn
                        if rn.body.count >= rn.length {
                            if rn.body.count > rn.length { renewal = nil; reject(Self.forbidden("a renewal longer than it said")); return }
                            finishRenewal()
                        }
                        continue
                    }
                    if var hd = held {
                        hd.body += b
                        held = hd
                        if hd.body.count > hd.length {
                            held = nil
                            refuseGitHub(hd.record, GitHubAccess.pushOff(github?.sandbox ?? "this sandbox", "a request longer than it said was refused"))
                            return
                        }
                        if hd.body.count == hd.length { releaseHeld() }
                        continue
                    }
                    upstream?.send(b)
                    rec.bytesUp += b.count
                    current?.bytesUp += b.count
                }
            }
        }
        func fromGuest(_ bytes: [UInt8]) -> Bool {
            do { try guest.writeInbound(ByteBuffer(bytes: bytes)) } catch {
                rec.verdict = .failed
                rec.detail = "TLS with the guest failed (\(error)) — does the tool trust the sandbox CA, or pin its certificate?"
                _ = toGuest()
                return false
            }
            guard toGuest() else { return false }
            var plain: [UInt8] = []
            while let b = try? guest.readInbound(as: ByteBuffer.self) { plain += b.readableBytesView }
            if !plain.isEmpty { process(reader.feed(plain)) }
            return true
        }
        if !leftover.isEmpty, !fromGuest(leftover) { return }
        while !closing {
            var p = [pollfd(fd: guestOpen ? fd : -1, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: upstream?.fd ?? -1, events: Int16(POLLIN), revents: 0)]
            if !guestOpen && upstream == nil { break }
            if poll(&p, 2, -1) < 0 { if errno == EINTR { continue }; break }
            if guestOpen, p[0].revents != 0 {
                let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n <= 0 {
                    guestOpen = false
                    upstream?.closeWrite()
                    if upstream == nil { break }
                } else if !fromGuest(Array(buf[0..<n])) { break }
            }
            if let u = upstream, p[1].revents != 0 {
                switch u.receive() {
                case .data(let plain):
                    if let b = awaitingStatus, !plain.isEmpty {
                        awaitingStatus = nil
                        // "HTTP/1.1 401 " — our secret was refused upstream: re-read it before the
                        // guest sees the answer, so its retry carries the renewed one.
                        if plain.count >= 12, Array(plain[9..<12]) == Array("401".utf8) {
                            vault.upstreamRejected(b)
                            current?.detail = "upstream 401 — the credential was re-read"
                        }
                    }
                    if !plain.isEmpty {
                        rec.bytesDown += plain.count
                        current?.bytesDown += plain.count
                        guest.writeAndFlush(ByteBuffer(bytes: plain), promise: nil)
                        if !toGuest() { closing = true }
                    }
                case .closed:
                    guest.close(promise: nil)
                    _ = toGuest()
                    shutdown(fd, SHUT_WR)
                    closing = true
                case .failed(let why):
                    rec.verdict = .failed
                    rec.detail = why
                    if var c = current { c.verdict = .failed; c.detail = why; log.upsert(c) }
                    reject(Array("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8))
                }
            }
        }
    }

    func makeServerChannel(host: String, ca: SandboxCA) throws -> EmbeddedChannel {
        let ctx: NIOSSLContext
        lock.lock()
        let cached = serverContexts[host]
        lock.unlock()
        if let cached { ctx = cached } else {
            let leaf = try ca.leaf(for: host)
            let chain = [try NIOSSLCertificate(bytes: Array(leaf.certificatePEM.utf8), format: .pem),
                         try NIOSSLCertificate(bytes: Array(ca.certificatePEM.utf8), format: .pem)]
            var cfg = TLSConfiguration.makeServerConfiguration(
                certificateChain: chain.map { .certificate($0) },
                privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(leaf.keyPEM.utf8), format: .pem)))
            cfg.applicationProtocols = ["http/1.1"]
            ctx = try NIOSSLContext(configuration: cfg)
            // 775: bounded — a refused name is answered with a leaf too, so a guest could otherwise grow it name by name.
            lock.lock()
            if serverContexts.count >= Self.maximumServerContexts { serverContexts.removeAll() }
            serverContexts[host] = ctx
            lock.unlock()
        }
        let ch = EmbeddedChannel()
        try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: ctx))
        try ch.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
        return ch
    }

    // MARK: 775 — a refusal a program prints

    /// What the person does about a refused host, on the Mac: `doz net` shows it, `doz net allow … site:HOST` allows it —
    /// this sandbox's name, or a fenced session's `@mac --session S`.
    /// `byRule`: a rule of the policy denies the host (allowing the site would not change it), not the default.
    func refusalHint(host: String, byRule: Bool = false) -> String {
        let label = sessionLabel ?? ""
        let target = label.hasPrefix("@mac/") ? "@mac --session " + label.dropFirst(5) : (label.isEmpty ? "SANDBOX" : label)
        let shown = label.hasPrefix("@mac/") ? "doz net @mac" : "doz net " + target
        if byRule { return "refused by Dozable's network policy (a rule denies it), not a network failure — on the Mac, \(shown) shows the rule" }
        return "refused by Dozable's network policy, not a network failure — on the Mac, \(shown) shows it and "
            + "doz net allow \(target) site:\(host.lowercased()) allows it"
    }

    /// The longest a refusal inside a tunnel waits for the request, and the most it reads of it.
    static let refusalSeconds: TimeInterval = 10
    /// This proxy's wait: `refusalSeconds`; 838: a test sets a shorter one (it changes no rule, only how long a silent
    /// client is held before it is closed).
    var refusalWait: TimeInterval {
        get { lock.withLock { _refusalWait } }
        set { lock.withLock { _refusalWait = newValue } }
    }
    private var _refusalWait: TimeInterval = EgressProxy.refusalSeconds
    static let refusalBytes = 65_536
    /// The most TLS server contexts (one per host name) kept; past it, the cache starts again.
    static let maximumServerContexts = 512

    /// 775: a CONNECT the policy refused, answered inside the tunnel: 200, the guest's TLS terminated with a leaf from this
    /// sandbox's CA (as a decrypted tunnel's is), the first request read and answered with `answer` (403, the reason and
    /// what to do), closed. Nothing is dialled — the refusal is the same one, only said where the program reads it. A client
    /// that does not trust the CA fails its handshake instead; no request comes in `refusalSeconds`: closed.
    func refuseInsideTLS(_ fd: Int32, host: String, ca: SandboxCA, leftover: [UInt8], answer: [UInt8]) {
        guard let guest = try? makeServerChannel(host: host, ca: ca) else {
            _ = Wire.writeAll(fd, answer)
            return
        }
        defer {
            guest.close(promise: nil)
            _ = Wire.drain(guest, to: fd)
        }
        guard Wire.writeAll(fd, Array("HTTP/1.1 200 Connection established\r\n\r\n".utf8)) else { return }
        var reader = HTTPRequestReader()
        var read = 0
        /// Bytes from the guest; true once a request's head (or an unreadable one) is in.
        func take(_ bytes: [UInt8]) -> Bool? {
            read += bytes.count
            do { try guest.writeInbound(ByteBuffer(bytes: bytes)) } catch { return nil }
            guard Wire.drain(guest, to: fd) else { return nil }
            var plain: [UInt8] = []
            while let b = try? guest.readInbound(as: ByteBuffer.self) { plain += b.readableBytesView }
            return reader.feed(plain).contains { if case .body = $0 { return false }; if case .raw = $0 { return false }; return true }
        }
        var asked = false
        if !leftover.isEmpty {
            guard let a = take(leftover) else { return }
            asked = a
        }
        let deadline = Date().addingTimeInterval(refusalWait)
        var buf = [UInt8](repeating: 0, count: 16_384)
        while !asked, read < Self.refusalBytes {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return }
            var p = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0)]
            let r = poll(&p, 1, Int32(min(left, 1) * 1000))
            if r < 0 { if errno == EINTR { continue }; return }
            if r == 0 { continue }
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n <= 0 { return }
            guard let a = take(Array(buf[0..<n])) else { return }
            asked = a
        }
        guard asked else { return }
        guest.writeAndFlush(ByteBuffer(bytes: answer), promise: nil)
        _ = Wire.drain(guest, to: fd)
    }

    // MARK: canned responses

    static func denial(host: String, rule: String, hint: String? = nil) -> [UInt8] {
        response(403, "blocked by the sandbox network policy: \(host) (\(rule))\n" + (hint.map { $0 + "\n" } ?? ""),
                 extra: "X-Sandbox-Policy: denied\r\n")
    }

    static func forbidden(_ why: String) -> [UInt8] {
        response(403, "refused by the sandbox proxy: \(why)\n", extra: "X-Sandbox-Policy: credential\r\n")
    }

    /// 617: the proxy's own answer in the error shape of the API on `host` — OpenAI's on OpenAI's hosts (and xAI's,
    /// which is OpenAI-compatible), Google's on the Gemini API's, Anthropic's everywhere else (as before 617).
    static func refusal(host: String, _ code: Int, _ message: String) -> [UInt8] {
        if OpenAIAccess.isOpenAIHost(host) { return OpenAIAccess.refusal(code, message) }
        switch KeyProviders.owning(host: host)?.errorShape {
        case "openai"?: return OpenAIAccess.refusal(code, message)
        case "google"?: return googleRefusal(code, message)
        default: return refusal(code, message)
        }
    }

    /// 617: Google's API error shape (`{"error":{"code":401,"message":…,"status":"UNAUTHENTICATED"}}`), which Gemini
    /// CLI shows.
    static func googleRefusal(_ code: Int, _ message: String) -> [UInt8] {
        let obj: [String: Any] = ["error": ["code": code, "message": "doz: " + message, "status": code == 401 ? "UNAUTHENTICATED" : "PERMISSION_DENIED"]]
        let b = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])).map(Array.init) ?? []
        let reason = code == 401 ? "Unauthorized" : "Forbidden"
        return Array("HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nX-Sandbox-Policy: credential\r\nConnection: close\r\nContent-Length: \(b.count)\r\n\r\n".utf8) + b
    }

    /// The proxy's own answer in the shape of an Anthropic API error, so a client shows its message
    /// (588: an unavailable or expired credential → 401; a strict refusal → 403).
    static func refusal(_ code: Int, _ message: String) -> [UInt8] {
        let type = code == 401 ? "authentication_error" : "permission_error"
        let obj: [String: Any] = ["type": "error", "error": ["type": type, "message": "doz: " + message]]
        let b = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])).map(Array.init) ?? []
        let reason = code == 401 ? "Unauthorized" : "Forbidden"
        return Array("HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nX-Sandbox-Policy: credential\r\nConnection: close\r\nContent-Length: \(b.count)\r\n\r\n".utf8) + b
    }

    static func response(_ code: Int, _ body: String, extra: String = "") -> [UInt8] {
        let b = Array(body.utf8)
        return Array("HTTP/1.1 \(code) \(code == 403 ? "Forbidden" : "Error")\r\nContent-Type: text/plain\r\n\(extra)Connection: close\r\nContent-Length: \(b.count)\r\n\r\n".utf8) + b
    }
}

/// The re-encrypted leg to the real host: a TCP socket and NIOSSL's client, verified against the
/// Mac's trust store (Security.framework) for exactly `host`.
final class TLSUpstream {
    enum Received { case data([UInt8]), closed, failed(String) }

    let fd: Int32
    let channel: EmbeddedChannel
    private var buf = [UInt8](repeating: 0, count: 65536)
    private var failure: String?

    init?(host: String, port: UInt16, context: NIOSSLContext, override: EgressProxy.UpstreamOverride? = nil, guard level: AddressGuard? = nil) {
        // 599d test seam: another address, and ONLY the given anchors trusted (for `host`'s name).
        // 660: a guarded test seam's fake upstream may be on this Mac's loopback; a real host never is.
        // 683: the strict guard applies here too (every proxy since M2b).
        let fd = Wire.connectTCPGuarded(override?.host ?? host, override?.port ?? port, allowLoopback: override != nil, guard: level).fd
        guard fd >= 0 else { return nil }
        self.fd = fd
        channel = EmbeddedChannel()
        let failureBox = FailureBox()
        let anchors = override.map { TLSUpstream.certificates(pem: $0.anchorsPEM) }
        do {
            let handler = try NIOSSLClientHandler(context: context, serverHostname: host) { certs, promise in
                if TLSUpstream.trusted(certs, host: host, anchors: anchors) { promise.succeed(.certificateVerified) } else {
                    failureBox.value = "the certificate of \(host) is not trusted by this Mac"
                    promise.succeed(.failed)
                }
            }
            try channel.pipeline.syncOperations.addHandler(handler)
            try channel.connect(to: SocketAddress(ipAddress: "127.0.0.1", port: 1)).wait()
        } catch {
            Darwin.close(fd)
            return nil
        }
        self.failureBox = failureBox
        _ = Wire.drain(channel, to: fd)
    }

    private var failureBox = FailureBox()
    final class FailureBox: @unchecked Sendable { var value: String? }

    func send(_ bytes: [UInt8]) {
        channel.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
        _ = Wire.drain(channel, to: fd)
    }

    func receive() -> Received {
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n <= 0 {
            channel.close(promise: nil)
            return .closed
        }
        do { try channel.writeInbound(ByteBuffer(bytes: buf[0..<n])) } catch {
            return .failed(failureBox.value ?? "TLS to the upstream failed: \(error)")
        }
        (channel.eventLoop as? EmbeddedEventLoop)?.run()
        _ = Wire.drain(channel, to: fd)
        var plain: [UInt8] = []
        while let b = try? channel.readInbound(as: ByteBuffer.self) { plain += b.readableBytesView }
        return .data(plain)
    }

    func closeWrite() {
        channel.close(promise: nil)
        _ = Wire.drain(channel, to: fd)
        shutdown(fd, SHUT_WR)
    }

    func close() {
        channel.close(promise: nil)                  // not finish(): see intercept
        _ = Wire.drain(channel, to: fd)
        Darwin.close(fd)
    }

    static func trusted(_ certs: [NIOSSLCertificate], host: String, anchors: [SecCertificate]? = nil) -> Bool {
        let sec = certs.compactMap { c -> SecCertificate? in
            guard let der = try? c.toDERBytes() else { return nil }
            return SecCertificateCreateWithData(nil, Data(der) as CFData)
        }
        guard !sec.isEmpty else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(sec as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust else { return false }
        if let anchors {
            // 599d test seam: these anchors and nothing else (never the Mac's store as well).
            guard !anchors.isEmpty, SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
        }
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// The certificates in a PEM text.
    static func certificates(pem: String) -> [SecCertificate] {
        var out: [SecCertificate] = []
        var rest = Substring(pem)
        while let b = rest.range(of: "-----BEGIN CERTIFICATE-----"), let e = rest[b.upperBound...].range(of: "-----END CERTIFICATE-----") {
            let body = rest[b.upperBound..<e.lowerBound].filter { !$0.isWhitespace }
            if let der = Data(base64Encoded: String(body)), let c = SecCertificateCreateWithData(nil, der as CFData) { out.append(c) }
            rest = rest[e.upperBound...]
        }
        return out
    }
}

// MARK: - blocking socket plumbing

enum Wire {
    static func writeAll(_ fd: Int32, _ data: [UInt8]) -> Bool {
        var off = 0
        while off < data.count {
            let w = data[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if w < 0 { if errno == EINTR { continue }; return false }
            off += w
        }
        return true
    }

    static func readExact(_ fd: Int32, _ n: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: n), off = 0
        while off < n {
            let r = out[off...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return nil }
            off += r
        }
        return out
    }

    static func readLine(_ fd: Int32, max: Int = 256) -> String? {
        var bytes: [UInt8] = []
        var b: UInt8 = 0
        while bytes.count < max {
            let r = read(fd, &b, 1)
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return nil }
            if b == 10 { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(b)
        }
        return nil
    }

    /// Read until the end of an HTTP head; what came after it is left in `rest`. 683: `deadline` — the whole head must
    /// arrive by then (nil when it does not: a connection that sends nothing, or a byte at a time, is not held).
    static func readHead(_ fd: Int32, into rest: inout [UInt8], deadline: ContinuousClock.Instant? = nil) -> [UInt8]? {
        var acc: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 8192)
        while acc.count < HTTPRequestReader.maxHead {
            if let e = HTTPRequestReader.find(acc, [13, 10, 13, 10]) {
                rest = Array(acc[(e + 4)...])
                return Array(acc[0..<(e + 4)])
            }
            if let deadline {
                let left = deadline - ContinuousClock.now
                let ms = Int32(clamping: left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000)
                if ms <= 0 { return nil }
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let n = poll(&p, 1, ms)
                if n < 0 { if errno == EINTR { continue }; return nil }
                if n == 0 { return nil }
            }
            let r = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return nil }
            acc += buf[0..<r]
        }
        return nil
    }

    /// Copy both ways until both directions close. Returns (a→b, b→a) bytes.
    static func relay(_ a: Int32, _ b: Int32) -> (Int, Int) {
        var buf = [UInt8](repeating: 0, count: 65536)
        var aOpen = true, bOpen = true, ab = 0, ba = 0
        while aOpen || bOpen {
            var p = [pollfd(fd: aOpen ? a : -1, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: bOpen ? b : -1, events: Int16(POLLIN), revents: 0)]
            if poll(&p, 2, -1) < 0 { if errno == EINTR { continue }; break }
            for i in 0..<2 where p[i].revents != 0 {
                let from = i == 0 ? a : b, to = i == 0 ? b : a
                let r = buf.withUnsafeMutableBytes { read(from, $0.baseAddress, $0.count) }
                if r < 0 && errno == EINTR { continue }
                if r <= 0 {
                    shutdown(to, SHUT_WR)
                    if i == 0 { aOpen = false } else { bOpen = false }
                    if r < 0 { return (ab, ba) }
                    continue
                }
                if !writeAll(to, Array(buf[0..<r])) { return (ab, ba) }
                if i == 0 { ab += r } else { ba += r }
            }
        }
        return (ab, ba)
    }

    /// Write whatever `channel` has produced (ciphertext) to `fd`.
    static func drain(_ channel: EmbeddedChannel, to fd: Int32) -> Bool {
        (channel.eventLoop as? EmbeddedEventLoop)?.run()
        while let b = try? channel.readOutbound(as: ByteBuffer.self) {
            if !writeAll(fd, Array(b.readableBytesView)) { return false }
        }
        return true
    }

    /// TCP connect by name (the Mac's resolver) or address, with a timeout.
    /// 660: `allowLoopback` — only the proxy's route to the ONE port of this Mac a sandbox was made with
    /// (`EgressProxy.macModelPort`) and its guarded test seams (a fake upstream on 127.0.0.1); every other connection a
    /// sandbox makes never reaches this Mac's loopback, whatever its policy.
    static func connectTCP(_ host: String, _ port: UInt16, timeoutMS: Int32 = 10_000, allowLoopback: Bool = false) -> Int32 {
        connectTCPGuarded(host, port, timeoutMS: timeoutMS, allowLoopback: allowLoopback, guard: nil).fd
    }

    /// The same, and (683) with `guard`: every resolved address it refuses is skipped, and when nothing was left to
    /// dial, `refused` says why (the proxy answers 403 with it, not 502). `allowLoopback` (a guarded test seam's fake
    /// upstream) skips the guard too.
    /// 692: `require` — EVERY address the name resolves to must satisfy it, or nothing is dialled and `refused` says why
    /// (`requireWhy`). It is judged on the very list this call then dials (one resolution, no second look), so a name
    /// that answers differently later cannot slip through; with it the name is resolved for IPv4 only (the one family
    /// the predicate judges). The guard and the loopback rule still apply to each address as ever.
    static func connectTCPGuarded(_ host: String, _ port: UInt16, timeoutMS: Int32 = 10_000, allowLoopback: Bool = false,
                                  guard level: AddressGuard?, require: (([UInt8]) -> Bool)? = nil,
                                  requireWhy: String = "an address outside the range it must be in") -> (fd: Int32, refused: String?) {
        var hints = addrinfo(ai_flags: 0, ai_family: require == nil ? AF_UNSPEC : AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { return (-1, require == nil ? nil : requireWhy) }
        defer { freeaddrinfo(first) }
        if let require {
            var all: [[UInt8]?] = []
            var p: UnsafeMutablePointer<addrinfo>? = first
            while let a = p { all.append(a.pointee.ai_addr.flatMap { AddressGuard.bytes(UnsafePointer($0)) }); p = a.pointee.ai_next }
            if let why = requireRefusal(all, require: require, why: requireWhy) { return (-1, why) }
        }
        var ai: UnsafeMutablePointer<addrinfo>? = first
        var refused: String?
        var tried = false
        while let a = ai {
            // 606: never one of Dozable's own dashboards on this Mac, whatever the policy says.
            if let sa = a.pointee.ai_addr, LocalDashboards.refuses(UnsafePointer(sa), port: port) {
                refused = refused ?? "one of Dozable's own dashboards on this Mac"
                ai = a.pointee.ai_next; continue
            }
            // 660: never this Mac's loopback (another sandbox's forwarded port, a local server), whatever the policy says.
            if !allowLoopback, let sa = a.pointee.ai_addr, let b = LocalDashboards.bytes(UnsafePointer(sa)), MacModelServer.isLoopbackOrUnspecified(b) {
                refused = refused ?? "this Mac's own loopback"
                ai = a.pointee.ai_next; continue
            }
            // 683: the strict guard (every proxy since M2b) — link-local, metadata, this Mac's own addresses, mapped forms.
            if !allowLoopback, let level, let sa = a.pointee.ai_addr, let b = AddressGuard.bytes(UnsafePointer(sa)), let why = level.refusal(b) {
                refused = refused ?? why
                ai = a.pointee.ai_next; continue
            }
            tried = true
            let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if fd >= 0 {
                var one: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
                setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, 4)
                let fl = fcntl(fd, F_GETFL)
                _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)
                var ok = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0
                if !ok && errno == EINPROGRESS {
                    var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&p, 1, timeoutMS) == 1 {
                        var err: Int32 = 0
                        var len = socklen_t(4)
                        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                        ok = err == 0
                    }
                }
                if ok { _ = fcntl(fd, F_SETFL, fl); return (fd, nil) }
                close(fd)
            }
            ai = a.pointee.ai_next
        }
        return (-1, tried ? nil : refused)
    }

    /// 692: the `require` rule over a resolution's addresses (nil: an address that could not be read) — pure, for tests.
    /// Nil when every one satisfies it; an empty answer, an unreadable address or any one outside → `why`.
    static func requireRefusal(_ addresses: [[UInt8]?], require: ([UInt8]) -> Bool, why: String) -> String? {
        guard !addresses.isEmpty else { return why }
        for a in addresses {
            guard let a, require(a) else { return why }
        }
        return nil
    }
}

// MARK: - DNS wire format (just what the proxy needs)

enum DNSMessage {
    /// (name, qtype, index just past the question) of a standard one-question query.
    static func question(_ q: [UInt8]) -> (String, Int, Int)? {
        guard q.count >= 12, q[4] == 0, q[5] >= 1 else { return nil }
        var i = 12
        var labels: [String] = []
        while i < q.count, q[i] != 0 {
            let n = Int(q[i])
            guard n < 64 else { return nil }
            i += 1
            guard i + n <= q.count else { return nil }
            labels.append(String(decoding: q[i..<i + n], as: UTF8.self))
            i += n
        }
        i += 1
        guard i + 4 <= q.count, !labels.isEmpty else { return nil }
        return (labels.joined(separator: ".").lowercased(), Int(q[i]) << 8 | Int(q[i + 1]), i + 4)
    }

    /// A response to `q` echoing its question, with `answers` as A records (TTL 60).
    static func response(to q: [UInt8], questionEnd: Int, rcode: UInt8, answers: [UInt32]) -> [UInt8] {
        guard q.count >= 12 else { return [] }
        var r: [UInt8] = [q[0], q[1], 0x81 | (q[2] & 0x01), 0x80 | rcode, 0, questionEnd > 12 ? 1 : 0,
                          UInt8(answers.count >> 8), UInt8(answers.count & 0xff), 0, 0, 0, 0]
        r += q[12..<questionEnd]
        for a in answers {
            r += [0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, UInt8(a >> 24), UInt8(a >> 16 & 0xff), UInt8(a >> 8 & 0xff), UInt8(a & 0xff)]
        }
        return r
    }
}
