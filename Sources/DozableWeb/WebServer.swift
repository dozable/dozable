import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import DozableHost

/// `doz ui`'s HTTP server (590): swift-nio's own HTTP/1.1 codec (`NIOHTTP1`, an apple/* module
/// the package already resolves) on 127.0.0.1 and an OS-assigned port — nothing else is
/// representable. Every request goes: Host check → closed route table → session → typed read.
///
/// Serving is structured concurrency over `NIOAsyncChannel`: one child task per connection
/// (bounded by `WebLimits.maximumConnections`), requests on a connection one at a time.
///
/// 591: a connection's FIRST request may upgrade to a WebSocket — only the terminal socket, only
/// with a one-use ticket (`admitTerminal`). NIOWebSocket is part of swift-nio (no new package).
///
/// 645: ONE server for the Mac's browser and (the LAN option, `bindServe`) the other browsers of the network, on one
/// port — who asks is decided per request (`requestContext`).
public final class DozableWebServer: @unchecked Sendable {
    public let origin: WebOrigin
    public let serverRun = UUID().uuidString.lowercased()
    public let version: String
    let limits: WebLimits
    let sessions: WebSessionStore
    let assets: WebAssets
    let data: DozableWebData
    let hub: SSEHub
    /// 643: the file-watch streams — a hub of their own (a ninth of one session replaces that session's oldest watch,
    /// never the page's live-update stream), ended with the others (sign-out, rotate, shutdown, restart).
    let filesHub: SSEHub
    /// Chat's live streams (WebChat.swift) — a hub of their own: one upstream per browser stream, at most four, ended with
    /// the others. Never the page's main stream: an open dashboard must not keep the person "here" in chat.
    let chatHub: SSEHub
    let chat: WebChatProxy
    let monitor: WebMonitor
    let operations: WebOperations
    let tickets: WebTerminalTicketStore
    let terminals: WebTerminalHub
    /// 591: doz.toml as this process sees it.
    public let settings: WebSettingsStore
    /// 594: the Mac's folder picker (one at a time; DOZ_TEST_FOLDER_PICKER in tests).
    public let folderPicker: WebFolderPicker
    /// 596: the Mac's file picker for a Dockerfile (one at a time; DOZ_TEST_FILE_PICKER in tests).
    public let dockerfilePicker: WebDockerfilePicker
    private let gate: UpgradeGate
    private let capability: WebBootstrapCapability
    private let listeners: [NIOAsyncChannel<Accepted, Never>]
    /// 645: how a request signs in — the Mac's browser by the link (`sessions`), another browser as a device (the LAN).
    let auth: WebAuth
    /// 606/645: the LAN option's state (nil: loopback only — 590). With it, each request's principal is decided on its
    /// own (`requestContext`): the Mac's browser, or a remote device.
    public let serveState: WebServeState?
    private let lock = NSLock()
    private var children: [ObjectIdentifier: Channel] = [:]
    private var closing = false
    /// 606: doz serve's connections answered with a refusal instead of served (never a silent drop but a sandbox's).
    private var refusedConnections: [ObjectIdentifier: WebRejection] = [:]
    func connectionRefusal(_ id: ObjectIdentifier) -> WebRejection? { lock.withLock { refusedConnections[id] } }
    private var _restarter: WebControl.Restarter?
    /// 714: how this UI restarts itself (`doz ui restart`'s — set with its control socket, `WebControl.serve`): the page's
    /// Restart dashboard does the same. nil: this server cannot (a test's), and the route says so.
    public var restarter: WebControl.Restarter? {
        get { lock.withLock { _restarter } }
        set { lock.withLock { _restarter = newValue } }
    }
    private var restartTaken = false
    /// 714: the first Restart dashboard asked of this process (a second click while it restarts does nothing more).
    func takeRestart() -> Bool { lock.withLock { defer { restartTaken = true }; return !restartTaken } }
    private var _advertised: String?
    /// 606: doz serve's Bonjour name once registered (said by `GET /api/v1/serve`).
    public var advertised: String? {
        get { lock.withLock { _advertised } }
        set { lock.withLock { _advertised = newValue } }
    }

    public typealias Connection = NIOAsyncChannel<HTTPServerRequestPart, HTTPServerResponsePart>
    typealias Socket = NIOAsyncChannel<WebSocketFrame, WebSocketFrame>

    /// What a new connection became: plain HTTP, or (first request only) a terminal socket.
    enum Upgrade: Sendable {
        case http(Connection)
        case websocket(Socket, WebTerminalGrant)
    }

    struct Accepted: Sendable {
        let channel: Channel
        let upgrade: EventLoopFuture<Upgrade>
    }

    /// Carries the upgrade decision from NIO's `shouldUpgrade` (which runs the checks) to the
    /// pipeline handler (the grant) or to the HTTP path (the refusal, answered with its status).
    final class UpgradeGate: @unchecked Sendable {
        weak var server: DozableWebServer?
        private let lock = NSLock()
        private var grants: [ObjectIdentifier: WebTerminalGrant] = [:]
        private var refusals: [ObjectIdentifier: WebRejection] = [:]

        func shouldUpgrade(_ channel: Channel, _ head: HTTPRequestHead) -> EventLoopFuture<HTTPHeaders?> {
            let id = ObjectIdentifier(channel)
            let promise = channel.eventLoop.makePromise(of: HTTPHeaders?.self)
            promise.completeWithTask { [self] in
                guard let server else { return nil }
                do {
                    if let r = server.connectionRefusal(id) { throw r }      // 606: a refused doz serve connection
                    let grant = try await server.admitTerminal(head, peer: channel.remoteAddress, local: channel.localAddress)
                    lock.withLock { grants[id] = grant }
                    var h = HTTPHeaders()
                    for (k, v) in WebSecurity.responseHeaders { h.add(name: k, value: v) }
                    h.add(name: "Sec-WebSocket-Protocol", value: WebSecurity.terminalProtocol)
                    return h
                } catch {
                    lock.withLock { refusals[id] = (error as? WebRejection) ?? .notFound }
                    return nil
                }
            }
            return promise.futureResult
        }

        func takeGrant(_ id: ObjectIdentifier) -> WebTerminalGrant? { lock.withLock { grants.removeValue(forKey: id) } }
        func takeRefusal(_ id: ObjectIdentifier) -> WebRejection? { lock.withLock { refusals.removeValue(forKey: id) } }
        func forget(_ id: ObjectIdentifier) { lock.withLock { grants[id] = nil; refusals[id] = nil } }
    }

    private init(origin: WebOrigin, version: String, limits: WebLimits, assets: WebAssets, data: DozableWebData,
                 capability: WebBootstrapCapability, pollInterval: Duration, gate: UpgradeGate,
                 listeners: [NIOAsyncChannel<Accepted, Never>], settings: WebSettingsStore, sessionsFile: URL?,
                 revokedFile: URL?, operationsFile: URL?, serveState: WebServeState? = nil) {
        self.origin = origin
        self.settings = settings
        folderPicker = WebFolderPicker(environment: settings.environment)
        dockerfilePicker = WebDockerfilePicker(environment: settings.environment)
        self.version = version
        self.limits = limits
        self.assets = assets
        self.data = data
        self.capability = capability
        self.listeners = listeners
        self.gate = gate
        self.serveState = serveState
        sessions = WebSessionStore(bootstrap: capability, limits: limits, persist: sessionsFile, port: origin.port, revoked: revokedFile)
        auth = WebAuth(browser: sessions, devices: serveState?.devices)
        hub = SSEHub(maxClients: limits.maximumSSEClients, capacity: limits.maximumBufferedSSEEvents)
        filesHub = SSEHub(maxClients: limits.maximumSSEClients, capacity: limits.maximumBufferedSSEEvents)
        chatHub = SSEHub(maxClients: limits.maximumChatStreams, capacity: limits.maximumBufferedSSEEvents)
        chat = WebChatProxy(storePath: data.storePath, enabled: { [settings] in settings.bool(SettingKey.chatEnabled) })
        tickets = WebTerminalTicketStore()
        terminals = WebTerminalHub()
        monitor = WebMonitor(data: data, hub: hub, terminals: terminals, pollInterval: pollInterval)
        // 650: the lifecycle lane's width — `ui.batch_concurrency`, read whenever a place may free (applies at once).
        operations = WebOperations(data: data, hub: hub, monitor: monitor, file: operationsFile,
                                   laneWidth: { [settings] in settings.int(SettingKey.batchConcurrency) })
        let ops = operations
        monitor.overviewHook.set { ops.reconcile($0) }
        let (terminals, monitor) = (self.terminals, self.monitor)
        terminals.operations = operations
        terminals.onOpen = { Task { await monitor.streamOpened() } }
        operations.onChange = { ops in terminals.operationsChanged(ops) }
    }

    /// Bind the listener (loopback; the OS's port, or `address`'s reused one — 594 W18 — falling
    /// back to the OS's when it is taken, unless `fixedPort`: 605's `ui.port` set to a port, which never
    /// moves silently). `run()` then serves. `settings`: the settings file this UI reads and writes
    /// (591) — `doz ui` passes its own environment; the default reads no file (every setting at its
    /// default: tests that do not test settings never see a real one). 605: `revokedFile` keeps why a
    /// cookie no longer signs in; `operationsFile` the operations ring across a restart.
    public static func bind(data: DozableWebData, assets: WebAssets, version: String, limits: WebLimits = .standard,
                            settings: WebSettingsStore = WebSettingsStore(environment: [:]),
                            capability: WebBootstrapCapability = .make(), pollInterval: Duration = .seconds(3),
                            address: WebLoopbackAddress = WebLoopbackAddress(), fixedPort: Bool = false, sessionsFile: URL? = nil,
                            revokedFile: URL? = nil, operationsFile: URL? = nil,
                            group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> DozableWebServer {
        let gate = UpgradeGate()
        let listener: NIOAsyncChannel<Accepted, Never>
        do {
            listener = try await listen(host: address.host, port: address.port, gate: gate, group: group)
        } catch where address.port != 0 && !fixedPort {
            // 594 W18: the last port is taken after all (a race with its check): the OS picks.
            listener = try await listen(host: WebLoopbackAddress.host, port: 0, gate: gate, group: group)
        }
        guard let port = listener.channel.localAddress?.port else {
            try? await listener.channel.close()
            throw WebConfigurationError.invalidOrigin
        }
        let server = DozableWebServer(origin: try WebOrigin(port: port), version: version, limits: limits, assets: assets, data: data,
                                     capability: capability, pollInterval: pollInterval, gate: gate, listeners: [listener],
                                     settings: settings, sessionsFile: sessionsFile, revokedFile: revokedFile, operationsFile: operationsFile)
        gate.server = server
        return server
    }

    /// 606/645: `doz ui` with the LAN option — the same server on ONE port for the Mac's browser (127.0.0.1, signed in
    /// by the link: `sessionsFile`/`revokedFile`, as `bind`) and the LAN (`serve.bind`: the wildcard, each connection's
    /// local address checked; loopback; or the Mac's own addresses — 127.0.0.1 is bound in every case), the other
    /// browsers signed in as devices (`WebDeviceStore`), every request judged by `WebServeRules` and `WebExposure`.
    /// `serve.port` 0 is a test's ephemeral port.
    public static func bindServe(data: DozableWebData, assets: WebAssets, version: String, limits: WebLimits, settings: WebSettingsStore,
                                 serve: WebServeState, capability: WebBootstrapCapability = .make(), pollInterval: Duration = .seconds(3),
                                 sessionsFile: URL? = nil, revokedFile: URL? = nil, operationsFile: URL? = nil,
                                 group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) async throws -> DozableWebServer {
        let gate = UpgradeGate()
        let hosts: [String] = switch serve.config.bind {
        case .lan: ["::"]                                                   // dual-stack: 127.0.0.1 included
        case .loopback: ["127.0.0.1", "::1"]
        case .addresses(let ips): ["127.0.0.1"] + ips.map(\.description).filter { $0 != "127.0.0.1" }
        }
        var listeners: [NIOAsyncChannel<Accepted, Never>] = []
        var port = serve.config.port
        do {
            for h in hosts {
                let l: NIOAsyncChannel<Accepted, Never>
                do {
                    l = try await listen(host: h, port: port, gate: gate, group: group)
                } catch where h == "::1" && !listeners.isEmpty {
                    continue                                   // no IPv6 loopback on this Mac: 127.0.0.1 serves
                }
                listeners.append(l)
                if port == 0 { port = l.channel.localAddress?.port ?? 0 }
            }
        } catch {
            for l in listeners { try? await l.channel.close() }
            throw error
        }
        serve.port = port
        let server = DozableWebServer(origin: try WebOrigin(port: port), version: version, limits: limits, assets: assets, data: data,
                                     capability: capability, pollInterval: pollInterval, gate: gate, listeners: listeners,
                                     settings: settings, sessionsFile: sessionsFile, revokedFile: revokedFile, operationsFile: operationsFile,
                                     serveState: serve)
        gate.server = server
        return server
    }

    private static func listen(host: String, port: Int, gate: UpgradeGate, group: EventLoopGroup) async throws -> NIOAsyncChannel<Accepted, Never> {
        try await ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: false)
            .bind(host: host, port: port) { child in
                child.eventLoop.makeCompletedFuture {
                    let upgrader = NIOTypedWebSocketServerUpgrader<Upgrade>(
                        maxFrameSize: WebTerminalWire.maximumFrameBytes,
                        shouldUpgrade: { ch, head in gate.shouldUpgrade(ch, head) },
                        upgradePipelineHandler: { ch, _ in
                            ch.eventLoop.makeCompletedFuture {
                                guard let grant = gate.takeGrant(ObjectIdentifier(ch)) else { throw WebRejection.ticketMissing }
                                // A fragmented message is reassembled, up to the same cap as one frame.
                                try ch.pipeline.syncOperations.addHandler(NIOWebSocketFrameAggregator(
                                    minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 256,
                                    maxAccumulatedFrameSize: WebTerminalWire.maximumFrameBytes))
                                return .websocket(try Socket(wrappingChannelSynchronously: ch), grant)
                            }
                        })
                    let upgrades = NIOTypedHTTPServerUpgradeConfiguration<Upgrade>(upgraders: [upgrader]) { ch in
                        ch.eventLoop.makeCompletedFuture { .http(try Connection(wrappingChannelSynchronously: ch)) }
                    }
                    let result = try child.pipeline.syncOperations.configureUpgradableHTTPServerPipeline(
                        configuration: NIOUpgradableHTTPServerPipelineConfiguration(upgradeConfiguration: upgrades))
                    return Accepted(channel: child, upgrade: result)
                }
            }
    }

    /// 591 — the terminal socket's upgrade, in order (591.01-DESIGN.md §4.2): exact Host, Origin
    /// required and exact, Fetch Metadata, the route, the one cookie → a live session, the ticket
    /// in the subprotocol → consumed against that session and this sandbox, then room for one more.
    func admitTerminal(_ head: HTTPRequestHead, peer: SocketAddress? = nil, local: SocketAddress? = nil) async throws -> WebTerminalGrant {
        guard let method = WebHTTPMethod(rawValue: head.method.rawValue) else { throw WebRejection.methodNotAllowed }
        let md = metadata(head, method: method, bodyBytes: 0)
        let ctx = requestContext(head, md, peer: peer, local: local)
        let remote = ctx.principal.isRemote
        do {
            try WebSecurity.checkListener(md, ctx.view, originRequired: true)
            if head.headers["origin"].count > 1 { throw WebRejection.originRejected }
            // A sandbox's terminal, or one on a session on this Mac (its ticket was minted for `@mac` only).
            let route = WebRoute.parse(method: method, target: head.uri)
            let name: String
            switch route {
            case .terminalSocket(let n)?: name = n
            case .macTerminalSocket?: name = MacPlace.name
            default: throw WebRejection.notFound
            }
            let (cookie, ticket) = try WebSecurity.validateTerminalUpgrade(md, ctx.view, subprotocols: head.headers["sec-websocket-protocol"])
            let (_, dev) = try await auth.authenticate(cookie, remote: remote)
            if let r = WebExposure.decide(route!, ctx.principal, macSessions: settings.macSessions) { throw r }
            let grant = try await tickets.consume(ticket, cookie: cookie, sandbox: name)
            // On this Mac, the mode is decided again at the socket (the setting may have changed since the ticket).
            if MacPlace.isPlace(name), let r = WebExposure.decideMacTerminal(grant.mode, ctx.principal, settings.macSessions) { throw r }
            guard terminals.hasRoom() else { throw WebRejection.tooManyTerminals }
            if let s = serveState, let dev {
                s.audit.record(WebAuditEntry(kind: "terminal-open", device: dev.id, deviceName: dev.name, address: ctx.client,
                                             sandbox: name, outcome: grant.mode.rawValue))
            }
            return grant
        } catch let r as WebRejection {
            if remote { serveState?.audit.record(WebAuditEntry(kind: "refused", address: ctx.client, route: "terminal-socket", outcome: r.code)) }
            throw r
        }
    }

    /// The start-up link (its capability works once, for `limits.bootstrapLifetime`). Hand it to a
    /// browser or a TTY — never to a log, a file or a process argument.
    public var launchURL: URL { capability.launchURL(origin: origin) }

    /// A fresh one-use link for this running server (`doz ui link`).
    public func newLink() async -> URL { await sessions.issue().launchURL(origin: origin) }

    /// 594 W19: pages connected now (their event streams).
    public var openPages: Int { hub.count }

    /// 791 (W-F2): stop once nothing is open (`doz ui stop --when-unused` — the menu bar app's dashboard at its quit
    /// with a page still open elsewhere): `doz ui`'s idle loop stops it after `isIdle` has held a few seconds.
    private let unusedLock = NSLock()
    private var _stopWhenUnused = false
    public var stopWhenUnused: Bool {
        get { unusedLock.withLock { _stopWhenUnused } }
        set { unusedLock.withLock { _stopWhenUnused = newValue } }
    }

    /// 791 (W-F2): the app this dashboard was started for (`doz ui --for-app PID`); nil: started by hand.
    private var _startedFor: WebStartedFor?
    /// The owner the watch last found gone (so it asks to stop once, and a relaunch's adoption starts it over).
    private var goneNoted: WebStartedFor?
    public var startedFor: WebStartedFor? {
        get { unusedLock.withLock { _startedFor } }
        set { unusedLock.withLock { _startedFor = newValue; goneNoted = nil } }
    }

    /// 791 (W-F2): a relaunched app takes over a dashboard started for an app (`adopt-app PID`): the watch moves to it
    /// and an earlier "stop when unused" — the old app's quit, or the watch finding it gone — is lifted (the app is back).
    /// One started by hand is never adopted.
    public func adoptApp(_ pid: Int32, identify: (Int32) -> WebStartedFor? = WebAppOwner.identify) -> WebAppOwner.Adoption {
        unusedLock.withLock {
            let a = WebAppOwner.adopt(current: _startedFor, new: identify(pid))
            if case .adopted(let s) = a {
                _startedFor = s
                goneNoted = nil
                _stopWhenUnused = false
            }
            return a
        }
    }

    /// 791 (W-F2): one look at the app: gone → `stopWhenUnused` is set (once per owner). Answers the decision.
    @discardableResult
    public func checkApp(isRunning: (WebStartedFor) -> Bool = WebAppOwner.isRunning) -> WebAppOwner.Decision {
        let owner = startedFor
        let d = WebAppOwner.decide(owner, isRunning: isRunning)
        guard d == .stopWhenUnused, let owner else { return d }
        unusedLock.withLock {
            guard _startedFor == owner, goneNoted != owner else { return }
            goneNoted = owner
            _stopWhenUnused = true
            onAppGone?(owner)
        }
        return d
    }

    /// Told once when the app is found gone (`doz ui` logs it).
    public var onAppGone: (@Sendable (WebStartedFor) -> Void)?

    /// 791 (W-F2): look at the app every `tick` seconds (`checkApp`) until `cancelled` says so.
    public func watchApp(tick: Double = 2, cancelled: @escaping @Sendable () -> Bool,
                         isRunning: @escaping @Sendable (WebStartedFor) -> Bool = WebAppOwner.isRunning) -> Task<Void, Never> {
        Task.detached { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(tick * 1000)))
                if cancelled() { return }
                checkApp(isRunning: isRunning)
            }
        }
    }

    /// 714: nothing is open or under way — no page, file-watch or chat stream, no terminal, no operation running or
    /// waiting. Only then may a dashboard whose program was replaced restart itself unasked.
    public var isIdle: Bool { inUse.isIdle }

    /// 791 (W-F2): what is open or under way now — what `isIdle` reads, and what `doz ui status` says keeps a dashboard
    /// that was asked to stop when unused.
    public var inUse: WebInUse {
        WebInUse(pages: hub.count, fileWatches: filesHub.count, chatStreams: chatHub.count, terminals: terminals.attachedCount,
                 operations: operations.busy)
    }

    /// 791 (W-F2): every open stream is pinged now. A browser that went away is noticed only when a write to it fails
    /// (the event stream's own heartbeat is 15 s, so a closed tab could count as open for half a minute); while the
    /// dashboard waits to stop when unused, each tick pings, so a stream whose browser is gone ends within a few seconds.
    func pingStreams() {
        for c in hub.all + filesHub.all + chatHub.all { c.send(SSEFrame(comment: "ping")) }
    }

    /// 791 (W-F2): `doz ui stop --when-unused`'s wait — every `tick` seconds, while `stopWhenUnused` is set, the open
    /// streams are pinged and, once nothing has been in use (`inUse.isIdle`) for `grace` seconds, `onUnused` runs once.
    /// A page that reloads or reconnects within the grace starts it again. Ends when `cancelled` says so.
    public func watchUnused(tick: Double = 2, grace: Double, cancelled: @escaping @Sendable () -> Bool,
                            onUnused: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task.detached { [self] in
            var idleFor = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(tick * 1000)))
                if cancelled() { return }
                guard stopWhenUnused else { idleFor = 0; continue }
                pingStreams()
                guard isIdle else { idleFor = 0; continue }
                idleFor += tick
                if idleFor >= grace {
                    onUnused()
                    return
                }
            }
        }
    }

    /// 594 W19: a live session was kept from the last UI (a page of it may be open, retrying).
    public func hasSessions() async -> Bool { await sessions.liveSessionCount > 0 }

    /// 594 W19: wait up to `seconds` for a page to (re)connect its event stream; whether one did.
    public func waitForPage(seconds: Double) async -> Bool {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while ContinuousClock.now < end {
            if hub.count > 0 { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return hub.count > 0
    }

    /// 594 W19: a line every open page shows as a toast ("doz ui restarted — 0.12.0-rc.4").
    public func tellPages(_ text: String) { hub.broadcast("notice", ["text": text]) }
    /// 617: the open pages go to `hash` (only the Quick try's — `WebControl.showPage` checked it; the page checks again).
    public func showPages(_ hash: String) { hub.broadcast("show", ["hash": hash]) }

    /// 594 W19: `doz ui link --rotate` / `doz ui --new-link` on a running UI — every session ends (each
    /// open page is told to use the new link), then a fresh one-use link.
    public func rotate() async -> URL {
        await sessions.revokeAll()
        // 645: only the Mac's pages are signed out — a LAN device's cookie is another store's and stays valid.
        for c in hub.all + filesHub.all + chatHub.all where await !auth.isValid(c.cookie) { c.finish(.rotated) }
        // 605: the page keeps its terminals and reattaches them after it signs in again.
        if serveState == nil {
            await terminals.closeAll(reason: "session-ended")
        } else {
            for b in terminals.all where await !auth.isValid(b.grant.cookie) { await b.end(.policyViolation, "session-ended") }
        }
        return await newLink()
    }

    /// 605: how this server stops.
    public enum Stop: Sendable, Equatable {
        /// doz ui stops (Ctrl-C, a signal): pages say doz ui stopped.
        case shutdown
        /// `doz ui restart` on the same port: pages stay calm and reconnect (sessions kept).
        case restarting
        /// `doz ui restart` onto another port: each open page is told where it went.
        case moving(WebOrigin)
    }

    /// Serve until `close()`.
    public func run() async throws {
        try await withThrowingDiscardingTaskGroup { outer in
            for l in listeners { outer.addTask { try await self.accept(l) } }
        }
    }

    private func accept(_ listener: NIOAsyncChannel<Accepted, Never>) async throws {
        try await withThrowingDiscardingTaskGroup { group in
            try await listener.executeThenClose { inbound in
                for try await accepted in inbound {
                    let channel = accepted.channel
                    // 606: doz serve drops a sandbox's connection (and one that reached an address it does not
                    // serve) before a byte is read, and caps each address's connections.
                    var address: String?
                    var refusal: WebRejection?
                    if let s = serveState {
                        let peer = channel.remoteAddress?.ipAddress.flatMap(WebIP.init)?.description ?? "?"
                        switch s.admit(peer: channel.remoteAddress, local: channel.localAddress) {
                        case .sandbox?:
                            // A sandbox (Dozable's untrusted party) gets nothing at all: dropped before a byte is read.
                            s.audit.record(WebAuditEntry(kind: "dropped", address: peer, outcome: WebServeRules.Drop.sandbox.rawValue))
                            channel.close(promise: nil)
                            continue
                        case .notServed?:
                            // Anyone else is TOLD why (rc.1: a silent drop looked like "no response" in the browser).
                            s.audit.record(WebAuditEntry(kind: "refused", address: peer, outcome: WebServeRules.Drop.notServed.rawValue))
                            refusal = .notServedAddress
                        case nil:
                            if s.open(peer) { address = peer } else {
                                s.audit.record(WebAuditEntry(kind: "refused", address: peer, outcome: WebRejection.tooManyConnections.rawValue))
                                refusal = .tooManyConnections
                            }
                        }
                    }
                    let admitted: Bool = lock.withLock {
                        guard !closing else { return false }
                        if let refusal {
                            // Answered once, then closed — not counted against the server's cap.
                            refusedConnections[ObjectIdentifier(channel)] = refusal
                            return true
                        }
                        guard children.count < limits.maximumConnections else {
                            if serveState != nil {
                                refusedConnections[ObjectIdentifier(channel)] = .tooManyConnections
                                return true
                            }
                            return false
                        }
                        children[ObjectIdentifier(channel)] = channel
                        return true
                    }
                    guard admitted else {
                        if let address { serveState?.closed(address) }
                        channel.close(promise: nil)
                        continue
                    }
                    group.addTask {
                        await self.serve(accepted)
                        _ = self.lock.withLock {
                            self.children.removeValue(forKey: ObjectIdentifier(channel))
                            self.refusedConnections.removeValue(forKey: ObjectIdentifier(channel))
                        }
                        if let address { self.serveState?.closed(address) }
                    }
                }
            }
        }
    }

    /// Stop: no new connections, every stream told `shutdown`, every terminal closed (1001), every
    /// connection closed. Links die with the process; sessions too, unless kept for the next UI on
    /// the same port (594 W19, `WebSessionStore`'s `persist`).
    public func close(_ how: Stop = .shutdown) async {
        let open: [Channel] = lock.withLock {
            closing = true
            return Array(children.values)
        }
        switch how {
        case .shutdown:
            hub.finishAll(.shutdown)
            filesHub.finishAll(.shutdown)
            chatHub.finishAll(.shutdown)
            await terminals.closeAll()
        case .restarting:
            hub.finishAll(.restarting)
            filesHub.finishAll(.restarting)
            chatHub.finishAll(.restarting)
            await terminals.closeAll(reason: "restarting")
        case .moving(let to):
            hub.finishAll(.moved(to.value))
            filesHub.finishAll(.moved(to.value))
            chatHub.finishAll(.moved(to.value))
            await terminals.closeAll(reason: "restarting")
        }
        await monitor.stop()
        await auth.devices?.flush()
        try? await Task.sleep(for: .milliseconds(100))           // let the streams write their last frame
        for l in listeners { try? await l.channel.close() }
        for c in open { c.close(promise: nil) }
    }

    var openConnections: Int { lock.withLock { children.count } }

    // MARK: connections

    enum Reply {
        case response(Int, [(String, String)], Data)
        case stream(SSEClient)
        /// 643: a file-watch stream — its client (in `filesHub`) and the watch it relays.
        case fileStream(SSEClient, WebFileWatch)
        /// Chat's relayed stream — its client (in `chatHub`) and the upstream's cancel handle.
        case chatStream(SSEClient, ChatOwnerClient.StreamHandle)
    }

    /// The most a request's body may be, from its head: the chat post's 80 KiB, else the one standard limit.
    static func bodyLimit(_ head: HTTPRequestHead, _ limits: WebLimits) -> Int {
        guard let m = WebHTTPMethod(rawValue: head.method.rawValue), let r = WebRoute.parse(method: m, target: head.uri) else {
            return limits.maximumRequestBodyBytes
        }
        return bodyLimit(r, limits)
    }

    static func bodyLimit(_ route: WebRoute, _ limits: WebLimits) -> Int {
        switch route {
        case .chat(.post), .chat(.edit): return max(limits.maximumRequestBodyBytes, WebChatProxy.maximumPostBody)
        // The chat server's file limit and one byte more (so one byte over is told from the limit itself) — never more.
        case .chat(.upload): return WebChatProxy.maximumUpload + 1
        // The space view's plan carries a whole space file (at most 256 KiB, as JSON text).
        case .workspaceSpacePlan: return max(limits.maximumRequestBodyBytes, WebSpace.maximumPlanBody)
        default: return limits.maximumRequestBodyBytes
        }
    }

    /// Whether a request's body is an attachment's bytes (chat's upload): checked from its head before it is read.
    static func isUpload(_ head: HTTPRequestHead) -> Bool {
        guard let m = WebHTTPMethod(rawValue: head.method.rawValue), case .chat(.upload)? = WebRoute.parse(method: m, target: head.uri) else { return false }
        return true
    }

    /// Chat's upload, from the request's HEAD alone, BEFORE a byte of its body is read: the exact Host and Origin, the
    /// session and its CSRF token, Fetch Metadata, who may (`serve.chat = write` for another computer), the type and the
    /// declared size. nil: read the body (`respond` checks all of it again with the body).
    func uploadPreflight(_ head: HTTPRequestHead, peer: SocketAddress?, local: SocketAddress?) async -> WebRejection? {
        guard let method = WebHTTPMethod(rawValue: head.method.rawValue), let route = WebRoute.parse(method: method, target: head.uri),
              case .chat(.upload) = route else { return nil }
        let declared = head.headers["content-length"].count == 1 ? Int(head.headers["content-length"][0]) : nil
        // Checked as a body of one byte (so its type is), its size after the session; an unknown size (chunked) is cut by
        // the read itself, one byte past the limit.
        let md = metadata(head, method: method, bodyBytes: 1)
        let ctx = requestContext(head, md, peer: peer, local: local)
        do {
            try WebSecurity.checkListener(md, ctx.view, originRequired: true)
            if head.headers["origin"].count > 1 { throw WebRejection.originRejected }
            if ctx.principal.isRemote, settings.chatServe == .off { throw WebRejection.chatRemote }
            let cookie = try WebSecurity.validateAuthenticated(md, ctx.view, limit: Self.bodyLimit(route, limits), binary: true)
            _ = try await auth.authenticateMutation(cookie, csrf: md.csrfToken, remote: ctx.principal.isRemote)
            if let r = WebExposure.decide(route, ctx.principal, macSessions: settings.macSessions, chat: settings.chatServe) { throw r }
            if let n = declared, n > WebChatProxy.maximumUpload { throw WebRejection.chatFileTooLarge }
            return nil
        } catch let r as WebRejection {
            if let s = serveState, ctx.principal.isRemote {
                s.audit.record(WebAuditEntry(kind: "refused", address: ctx.client, route: Self.routeLabel(route), outcome: r.code))
            }
            return r
        } catch {
            return .unauthenticated
        }
    }

    /// A new connection: plain HTTP, or a terminal socket its first request upgraded to.
    private func serve(_ accepted: Accepted) async {
        let id = ObjectIdentifier(accepted.channel)
        defer { gate.forget(id) }
        do {
            switch try await accepted.upgrade.get() {
            case .http(let conn):
                // A refused upgrade: NIO's typed upgrader does not pass the refused request's head on
                // (only what followed it), so the refusal is answered here, from the decision itself,
                // and the connection closed (its decoder has stopped parsing after an upgrade request).
                if let r = gate.takeRefusal(id) ?? connectionRefusal(id) { await refuse(conn, r) } else {
                    await serve(conn, peer: accepted.channel.remoteAddress, local: accepted.channel.localAddress)
                }
            case .websocket(let socket, let grant):
                await terminal(socket, grant)
            }
        } catch {
            try? await accepted.channel.close()
        }
    }

    private func refuse(_ conn: Connection, _ r: WebRejection) async {
        try? await conn.executeThenClose { _, outbound in
            try await write(outbound, HTTPRequestHead(version: .http1_1, method: .GET, uri: "/"), error(r), isHead: false, keepAlive: false)
        }
    }

    /// 591 — one browser terminal, for as long as the socket lives.
    private func terminal(_ socket: Socket, _ grant: WebTerminalGrant) async {
        try? await socket.executeThenClose { inbound, outbound in
            // 593: the boot view's progress as this UI's settings say (ui.progress; $DOZ_PROGRESS in its environment).
            let bridge = WebTerminalBridge(grant: grant, data: data, hub: terminals, sessions: auth, channel: socket.channel, outbound: outbound,
                                           progressMode: settings.current.progressMode())
            guard terminals.add(bridge) else {
                await bridge.end(.policyViolation, "too-many-terminals")
                return
            }
            defer { terminals.remove(bridge) }
            // 645: a device's terminal is in the audit log; the Mac's own browser's never was.
            let remote = await serveState?.devices.isValid(grant.cookie) ?? false
            await bridge.run(inbound)
            if let s = serveState, remote {
                s.audit.record(WebAuditEntry(kind: "terminal-close", address: socket.channel.remoteAddress?.ipAddress.flatMap(WebIP.init)?.description,
                                             sandbox: grant.sandbox))
            }
        }
    }

    private func serve(_ conn: Connection, peer: SocketAddress? = nil, local: SocketAddress? = nil) async {
        do {
            try await conn.executeThenClose { inbound, outbound in
                var it = inbound.makeAsyncIterator()
                while let part = try await it.next() {
                    guard case .head(let head) = part else { continue }
                    var body = ByteBuffer()
                    let limit = Self.bodyLimit(head, limits)
                    // An attachment: refused from its head when it may not be sent at all — its body is never read then.
                    let upload = Self.isUpload(head)
                    if upload, let r = await uploadPreflight(head, peer: peer, local: local) {
                        try await write(outbound, head, error(r), isHead: false, keepAlive: false)
                        return
                    }
                    var tooLarge = head.headers["content-length"].contains { (Int($0) ?? Int.max) > limit }
                    if !tooLarge {
                        reading: while let p = try await it.next() {
                            switch p {
                            case .body(var b):
                                if body.readableBytes + b.readableBytes > limit { tooLarge = true; break reading }
                                body.writeBuffer(&b)
                            case .end, .head:
                                break reading
                            }
                        }
                    }
                    let isHead = head.method == .HEAD
                    if tooLarge {
                        try await write(outbound, head, error(upload ? .chatFileTooLarge : .bodyTooLarge), isHead: isHead, keepAlive: false)
                        return
                    }
                    switch await respond(head, body: Data(body.readableBytesView), connection: ObjectIdentifier(conn.channel), peer: peer, local: local) {
                    case .stream(let client):
                        try await stream(client, conn: conn, outbound: outbound, head: head)
                        return
                    case .fileStream(let client, let watch):
                        defer { watch.cancel() }
                        try await fileStream(client, watch, conn: conn, outbound: outbound, head: head)
                        return
                    case .chatStream(let client, let handle):
                        // The browser gone, signed out, or too slow: the upstream is shut at once (the server then marks
                        // the person away).
                        defer { handle.cancel() }
                        try await sse(client, hub: chatHub, first: SSEFrame(comment: "chat"), conn: conn, outbound: outbound, head: head,
                                      beat: min(limits.heartbeatInterval, 2))
                        return
                    case .response(let status, let headers, let data):
                        try await write(outbound, head, (status, headers, data), isHead: isHead, keepAlive: head.isKeepAlive)
                        if !head.isKeepAlive { return }
                    }
                }
            }
        } catch {
            // A peer that went away mid-response: nothing to tell anyone.
        }
    }

    private func write(_ out: NIOAsyncChannelOutboundWriter<HTTPServerResponsePart>, _ req: HTTPRequestHead,
                       _ r: (Int, [(String, String)], Data), isHead: Bool, keepAlive: Bool) async throws {
        var h = HTTPHeaders()
        for (k, v) in WebSecurity.responseHeaders { h.add(name: k, value: v) }
        // A response's own header REPLACES a default of that name (591: the frame's CSP and XFO,
        // the frame assets' CORP) — never a second, conflicting copy.
        for (k, v) in r.1 { h.replaceOrAdd(name: k, value: v) }
        if !h.contains(name: "cache-control") { h.add(name: "Cache-Control", value: "no-store") }
        h.add(name: "Content-Length", value: String(r.2.count))
        if !keepAlive { h.add(name: "Connection", value: "close") }
        try await out.write(.head(HTTPResponseHead(version: req.version, status: HTTPResponseStatus(statusCode: r.0), headers: h)))
        if !isHead && !r.2.isEmpty { try await out.write(.body(.byteBuffer(ByteBuffer(bytes: r.2)))) }
        try await out.write(.end(nil))
    }

    // MARK: routing

    static func header(_ h: HTTPHeaders, _ name: String) -> String? {
        let v = h[name]
        return v.count == 1 ? v[0] : nil
    }

    func error(_ r: WebRejection) -> (Int, [(String, String)], Data) {
        (r.status, [("Content-Type", "application/json; charset=utf-8")], Self.errorBody(r.code, r.message))
    }

    static func errorBody(_ code: String, _ message: String) -> Data {
        (try? WebJSON.encoder.encode(["error": ["code": code, "message": message]])) ?? Data()
    }

    func json<T: Encodable>(_ v: T, status: Int = 200, extra: [(String, String)] = []) -> Reply {
        guard let d = try? WebJSON.encoder.encode(v) else { return .response(500, [], Self.errorBody("failed", "encoding")) }
        return .response(status, [("Content-Type", "application/json; charset=utf-8")] + extra, d)
    }

    func metadata(_ head: HTTPRequestHead, method: WebHTTPMethod, bodyBytes: Int) -> WebRequestMetadata {
        let h = head.headers
        // Several Cookie headers are legal (HTTP/2 → 1 proxies split them); join them so a duplicate
        // session cookie is still seen as a duplicate.
        let cookie = h["cookie"].isEmpty ? nil : h["cookie"].joined(separator: "; ")
        var md = WebRequestMetadata(method: method, host: Self.header(h, "host"), origin: Self.header(h, "origin"),
                                    secFetchSite: Self.header(h, "sec-fetch-site"), authorization: Self.header(h, "authorization"),
                                    cookie: cookie, csrfToken: Self.header(h, WebSecurity.csrfHeader),
                                    contentType: Self.header(h, "content-type"), bodyByteCount: bodyBytes,
                                    probeToken: Self.header(h, "x-doz-probe"))
        md.displayMode = Self.header(h, "x-doz-display")
        md.chatActionID = Self.header(h, "x-chat-id")
        return md
    }

    /// 645: the request's view of this server, decided per REQUEST — the Mac's own browser (590's exact loopback
    /// origin, the link's sessions) or, with the LAN option, a remote device (`WebServeRules`). Without the LAN option
    /// every request is the Mac's (the listener is 127.0.0.1 only).
    func requestContext(_ head: HTTPRequestHead, _ md: WebRequestMetadata, peer: SocketAddress?, local: SocketAddress? = nil) -> WebRequestContext {
        let mac = WebRequestContext(view: .loopback(md, origin), principal: .mac, client: WebLoopbackAddress.host, userAgent: nil)
        guard let s = serveState else { return mac }
        if WebServeRules.isMacRequest(peer: peer?.ipAddress.flatMap(WebIP.init), local: local?.ipAddress.flatMap(WebIP.init),
                                      host: md.host, port: origin.port, headerNames: head.headers.map(\.name)) {
            return mac
        }
        return s.context(HTTPHeadersView(pairs: head.headers.map { ($0.name, $0.value) }), peer: peer)
    }

    func respond(_ head: HTTPRequestHead, body: Data, connection: ObjectIdentifier? = nil, peer: SocketAddress? = nil,
                 local: SocketAddress? = nil) async -> Reply {
        guard let method = WebHTTPMethod(rawValue: head.method.rawValue) else {
            let e = error(.methodNotAllowed)
            return .response(e.0, e.1, e.2)
        }
        let md = metadata(head, method: method, bodyBytes: body.count)
        var ctx = requestContext(head, md, peer: peer, local: local)
        var route: WebRoute?
        var device: WebDeviceView?
        let reply: Reply
        do {
            // 591: the sandboxed terminal frame (an opaque origin) loads its script, style and the
            // engine: exact Host, GET/HEAD, no body — the Origin and Fetch-Metadata checks cannot apply
            // to an opaque origin, and these files are public and static.
            if ctx.view.ownOrigin != nil, case .asset(let p)? = WebRoute.parse(method: method, target: head.uri), WebAssets.isFrameAsset(p) {
                guard md.bodyByteCount == 0 else { throw WebRejection.bodyTooLarge }
                guard let a = assets.assets[p] else { throw WebRejection.notFound }
                return .response(200, [("Content-Type", a.mimeType), ("Cache-Control", a.cachePolicy)] + WebSecurity.frameAssetHeaders, a.data)
            }
            // A duplicated Host or Origin header is not "the" header: `header()` gives nil, refused here.
            try WebSecurity.checkListener(md, ctx.view, originRequired: false)
            if head.headers["origin"].count > 1 { throw WebRejection.originRejected }
            guard let r = WebRoute.parse(method: method, target: head.uri) else { throw WebRejection.notFound }
            route = r
            // 591: the terminal socket over plain HTTP (no upgrade, or not the connection's first
            // request) is not a terminal. (A refused upgrade is answered in serve(_: Accepted).)
            if case .terminalSocket = r {
                throw connection.flatMap { gate.takeRefusal($0) } ?? WebRejection.upgradeRequired
            }
            reply = try await dispatch(r, md, body: body, ctx: &ctx, device: &device)
        } catch let r as WebRejection {
            if serveState != nil, ctx.principal.isRemote, r != .notAdmitted || !md.method.isSafe, route != .sessionBootstrap || r == .hostRejected || r == .originRejected {
                serveState?.audit.record(WebAuditEntry(kind: "refused", device: device?.id, deviceName: device?.name, address: ctx.client,
                                                       route: route.map(Self.routeLabel), outcome: r.code))
            }
            let e = error(r)
            return .response(e.0, e.1, e.2)
        } catch let e as WebAction.Invalid {
            return .response(400, [("Content-Type", "application/json; charset=utf-8")], Self.errorBody("invalid", e.message))
        } catch let e as TerminalHandoff.Failure {
            return .response(502, [("Content-Type", "application/json; charset=utf-8")], Self.errorBody("terminal", e.message))
        } catch let e as HostError {
            let status = switch e.code {
            case .notFound: 404
            case .invalidPhase, .conflict, .planChanged, .fileChanged, .alreadyAnswered, .notOwned, .requestIDReused, .runOpen, .proposalDecided, .runClosed, .noOpenRun, .ambiguous, .limited: 409
            case .invalid, .invalidDocument, .invalidValue, .secretValueInDocument, .usage, .unclearRequest, .needsConfirmation: 400
            case .unavailable, .version, .needsDaemon, .noDaemon: 503
            case .exists, .alreadyExists: 409
            case .failed, .notImplemented, .partial: 500
            case .timedOut: 504
            case .notPermitted: 403      // never the owner's: no web action is ever made as an agent
            }
            auditChange(route, md, body, ctx, device, outcome: e.code.rawValue)
            return .response(status, [("Content-Type", "application/json; charset=utf-8")], Self.errorBody(e.code.rawValue, e.message))
        } catch {
            return .response(500, [("Content-Type", "application/json; charset=utf-8")], Self.errorBody("failed", "the request failed"))
        }
        if case .response(let status, _, _) = reply { auditChange(route, md, body, ctx, device, outcome: status < 400 ? "ok" : String(status)) }
        return reply
    }

    /// 606: a route as the audit log names it (no value from the request but the route's own words).
    static func routeLabel(_ r: WebRoute) -> String {
        if case .chat(let c) = r { return "chat-" + c.label }     // which chat call, never what it carried
        let m = Mirror(reflecting: r)
        return m.children.first?.label ?? String(describing: r)
    }

    /// 606: every change a remote browser asked for, in the audit log — the route, the action and its sandbox
    /// (decoded by the closed action types already), the outcome. Never a body.
    private func auditChange(_ route: WebRoute?, _ md: WebRequestMetadata, _ body: Data, _ ctx: WebRequestContext, _ device: WebDeviceView?, outcome: String) {
        guard let s = serveState, ctx.principal.isRemote, let route, !md.method.isSafe else { return }
        if case .sessionRenew = route { return }
        if case .sessionBootstrap = route { return }                     // admissions are their own lines
        if case .sessionLooked = route { return }                        // 859: a look changes nothing anyone keeps
        var action: String?, sandbox: String?
        if case .actions = route, let d = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            action = (d["action"] as? String).flatMap { WebRoute.isActionWord($0) ? $0 : nil }
            sandbox = (d["sandbox"] as? String).flatMap { WebRoute.isSandboxName($0) ? $0 : nil }
        }
        switch route {
        case .policyPreview(let n), .terminalTicket(let n), .sandboxKey(let n), .terminalLayoutSet(let n), .terminal(let n): sandbox = n
        default: break
        }
        s.audit.record(WebAuditEntry(kind: "change", device: device?.id, deviceName: device?.name, address: ctx.client,
                                     route: Self.routeLabel(route), action: action, sandbox: sandbox, outcome: outcome))
    }

    /// Chat's upload takes the file's bytes: `application/octet-stream`, never empty.
    static func requireUploadBody(_ md: WebRequestMetadata) throws {
        guard md.bodyByteCount > 0 else { throw WebAction.Invalid("the body is the file's bytes") }
        guard md.contentType?.lowercased() == "application/octet-stream" else { throw WebRejection.unsupportedMediaType }
    }

    /// Actions, the preview and the terminal take a JSON object, always — never a form, never empty.
    static func requireJSONBody(_ md: WebRequestMetadata) throws {
        guard md.bodyByteCount > 0 else { throw WebAction.Invalid("a JSON body is required") }
        guard let t = md.contentType?.lowercased(), t == "application/json" || t.hasPrefix("application/json;") else {
            throw WebRejection.unsupportedMediaType
        }
    }

    /// A sub-route's body (only the action's own fields) as the action it is: `action` and `sandbox`
    /// come from the route, never from the body.
    static func withAction(_ action: String, sandbox: String, _ body: Data) throws -> Data {
        guard let obj = try? JSONSerialization.jsonObject(with: body), var d = obj as? [String: Any] else {
            throw WebAction.Invalid("the body must be a JSON object")
        }
        guard d["action"] == nil, d["sandbox"] == nil else { throw WebAction.Invalid("action and sandbox come from the path") }
        d["action"] = action
        d["sandbox"] = sandbox
        return try JSONSerialization.data(withJSONObject: d)
    }

    /// 611: the banner — what the last update check found (read from its state file; no network).
    var updateNotice: WebUpdateNotice? {
        // 714: against the doz installed now, never only this process's own (older) version — a dashboard left running
        // from an old keg offered the very build already installed. That restart is the status card's note instead.
        let ctx = UpdateContext.current(version: WebUpdateNotice.current(own: version, installed: data.installedVersion()),
                                        executable: HostLauncher.executablePath)
        let (available, installed) = UpdateChecker.remembered(ctx)
        if let v = installed {
            return WebUpdateNotice(kind: "installed", version: v, command: "doz daemon restart", notes: nil,
                                   text: UpdateChecker.installedLine(v) + " (this dashboard: doz ui restart)")
        }
        guard let e = available else { return nil }
        let line = UpdateChecker.noticeLine(e, ctx)
        let command = line.components(separatedBy: "upgrade: ").last.map { $0.components(separatedBy: " (notes:").first ?? $0 } ?? "doz upgrade -y"
        return WebUpdateNotice(kind: "available", version: e.version, command: command, notes: e.notes,
                               text: "doz \(e.version) is available")
    }

    /// The setup wizard's Usage statistics step as this doz ui sees it (nil: not an official build).
    var usageStatsStep: UsageStatsStep? {
        UsageStatsStep.make(official: Usage.isOfficial, settings: settings.current, env: settings.environment,
                            flag: settings.flags[SettingKey.sendUsageStats])
    }

    func sessionInfo(_ s: WebSession, _ ctx: WebRequestContext, _ device: WebDeviceView?) -> WebSessionInfo {
        var info = WebSessionInfo(csrf: s.csrfToken, expiresAt: s.expiresAt, serverRun: serverRun, store: data.storePath, version: version)
        info.homes = DisplayPath.homes()
        info.chatgptSignIn = BuildFlavor.current.chatgptSignIn          // 611
        info.sound = !BuildFlavor.current.isPublic && MacAudio.bundledSoundKernel() != nil   // 667
        info.update = updateNotice
        info.signup = Usage.isOfficial
        info.usageStats = usageStatsStep.map(WebUsageStats.init)
        if let st = serveState, let device {
            info.serve = WebServeSessionInfo(exposure: "remote", secure: ctx.secure, secretsAllowed: ctx.secure && settings.secretEntryAllowed,
                                             mac: st.names.localHostName, device: device)
        }
        return info
    }

    /// The session cookie as this request should receive it (a remote device's: `Secure` over https, 400 days).
    func sessionCookieHeader(_ s: WebSession, _ ctx: WebRequestContext) -> (String, String) {
        if ctx.principal.isRemote {
            return ("Set-Cookie", WebSecurity.setCookie(s.cookieValue, name: ctx.view.cookieName, maxAge: WebDeviceStore.cookieMaxAge, secure: ctx.secure))
        }
        return ("Set-Cookie", WebSecurity.setCookie(s.cookieValue, name: ctx.view.cookieName, maxAge: s.expiresAt.timeIntervalSinceNow))
    }

    private func dispatch(_ route: WebRoute, _ md: WebRequestMetadata, body: Data, ctx: inout WebRequestContext,
                          device: inout WebDeviceView?) async throws -> Reply {
        let view = ctx.view
        switch route {
        case .index, .asset, .chatPage:
            try WebSecurity.validateStatic(md, view)
            let path = if case .asset(let p) = route { p } else if route == .chatPage { WebAssets.chatDocument } else { "/" }
            guard let a = assets.assets[path] else { throw WebRejection.notFound }
            return .response(200, [("Content-Type", a.mimeType), ("Cache-Control", a.cachePolicy)], a.data)
        case .terminalFrame:
            try WebSecurity.validateStatic(md, view)
            guard let a = assets.assets[WebAssets.frameDocument] else { throw WebRejection.notFound }
            return .response(200, [("Content-Type", a.mimeType), ("Cache-Control", a.cachePolicy)] + WebSecurity.frameHeaders, a.data)
        case .offline:
            try WebSecurity.validateStatic(md, view)
            guard let a = assets.assets[WebAssets.offlineDocument] else { throw WebRejection.notFound }
            return .response(200, [("Content-Type", a.mimeType), ("Cache-Control", a.cachePolicy)], a.data)
        case .serviceWorker:
            try WebSecurity.validateStatic(md, view)
            guard let a = assets.assets[WebAssets.serviceWorker] else { throw WebRejection.notFound }
            return .response(200, [("Content-Type", a.mimeType), ("Cache-Control", a.cachePolicy)] + WebSecurity.serviceWorkerHeaders, a.data)
        case .sessionBootstrap:
            // 645: a remote browser is admitted by an invite (a device); the Mac's own by the link (a session).
            if let st = serveState, ctx.principal.isRemote { return try await admit(md, body: body, ctx: ctx, serve: st, device: &device) }
            let cap = try WebSecurity.validateBootstrap(md, view, limit: limits.maximumRequestBodyBytes)
            let s = try await sessions.exchange(cap)
            return json(sessionInfo(s, ctx, nil), extra: [sessionCookieHeader(s, ctx)])
        case .serveProbe:
            // 606: `doz doctor`'s round trip — no session; a one-use token doz serve issued over serve.sock. 404
            // otherwise (and always on doz ui). Answers how the request arrived, nothing else.
            guard let st = serveState else { throw WebRejection.notFound }
            try WebSecurity.validateStatic(md, view)
            guard st.consumeProbe(md.probeToken) else { throw WebRejection.notFound }
            return json(["scheme": ctx.secure ? "https" : "http", "viaProxy": ctx.view.ownOrigin.map { o in st.config.publicOrigins.contains { $0.description == o } } == true ? "yes" : "no",
                         "origin": ctx.view.ownOrigin ?? ""])
        default:
            break
        }
        // Chat: never for another computer unless serve.chat (on this Mac) says so — refused before anything else is looked at.
        if case .chat = route, ctx.principal.isRemote, settings.chatServe == .off { throw WebRejection.chatRemote }
        let cookie = try WebSecurity.validateAuthenticated(md, view, limit: Self.bodyLimit(route, limits), binary: { if case .chat(.upload) = route { true } else { false } }())
        // 645: against the store of THIS request's principal only — the Mac's sessions, or the LAN's devices.
        let remote = ctx.principal.isRemote
        let (session, dev) = md.method.isSafe ? try await auth.authenticate(cookie, remote: remote)
                                              : try await auth.authenticateMutation(cookie, csrf: md.csrfToken, remote: remote)
        if let dev, let d = auth.devices {
            device = dev
            await d.touch(cookie, address: ctx.client, userAgent: ctx.userAgent)
        }
        // 606: who may do what (WebExposure — the server is the wall; the page only hides).
        if let r = WebExposure.decide(route, ctx.principal, macSessions: settings.macSessions, chat: settings.chatServe) { throw r }
        switch route {
        case .index, .asset, .sessionBootstrap, .terminalFrame, .offline, .serviceWorker, .chatPage, .serveProbe:
            throw WebRejection.notFound
        case .sessionInfo:
            return json(sessionInfo(session, ctx, device))
        case .sessionRenew:
            // The installed dashboard app was used (a fixed word; recorded only while statistics are on).
            if !remote, md.displayMode == "standalone" { UsageRuntime.recordFeature("app") }
            let s = try await auth.renew(cookie, remote: remote)
            return json(sessionInfo(s, ctx, device), extra: [sessionCookieHeader(s, ctx)])
        case .sessionEnd:
            await auth.signOut(cookie, remote: remote)
            if let st = serveState, let device {
                st.audit.record(WebAuditEntry(kind: "sign-out", device: device.id, deviceName: device.name, address: ctx.client))
            }
            for c in hub.all + filesHub.all + chatHub.all where c.cookie == cookie { c.finish(.sessionEnded) }
            terminals.closeAll(cookie: cookie)
            return .response(204, [("Set-Cookie", WebSecurity.clearCookie(name: view.cookieName, secure: ctx.secure))], Data())
        case .serveStatus:
            return json(try await serveStatus())
        case .serveDevices:
            return json(try await serveDevices(current: remote ? cookie : nil))
        case .serveShare:
            try Self.requireJSONBody(md)
            return json(try await serveShare(by: device?.name ?? "the Mac", origin: remote ? ctx.view.ownOrigin : nil, ctx: ctx, device: device))
        case .serveRevoke(let id):
            try Self.requireJSONBody(md)
            return json(try await serveRevoke(id, by: device?.name ?? "the Mac", ctx: ctx, asker: device))
        case .serveRename(let id):
            try Self.requireJSONBody(md)
            guard let d = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], Set(d.keys) == ["name"], let name = d["name"] as? String,
                  (1...60).contains(name.count) else { throw WebAction.Invalid("the body is {name} (1–60 characters)") }
            return json(try await serveRename(id, to: name, ctx: ctx, asker: device))
        case .overview:
            var o = try await data.overview()
            // 859: another computer hears of this Mac's sessions only as serve.mac_sessions allows.
            if !WebGridsRequest.macAllowed(ctx.principal, settings.macSessions) { o.attention = o.attention?.only { !MacPlace.isPlace($0) } }
            return json(o)
        case .sessionLooked:
            try Self.requireJSONBody(md)
            let l = try WebSessionLooked.decode(body)
            if MacPlace.isPlace(l.place), !WebGridsRequest.macAllowed(ctx.principal, settings.macSessions) { throw WebRejection.macSession }
            try await data.sessionLooked(place: l.place, session: l.session)
            return json(["ok": true])
        case .sandbox(let name):
            return json(try await data.sandbox(name))
        case .sandboxSessions(let name):
            return json(try await data.sessions(name))
        case .sandboxNetwork(let name):
            return json(try await data.network(name))
        case .sandboxTools(let name):
            return json(try await data.tools(name))
        case .images:
            return json(try await data.images())
        case .imageTree:
            return json(try await data.imageTree())
        case .accounts:
            return json(try await data.accounts())
        case .metrics(let q):
            return json(try await data.metrics(q))
        case .metricsCSV(let q):
            return .response(200, [("Content-Type", "text/csv; charset=utf-8"),
                                   ("Content-Disposition", "attachment; filename=\"doz-metrics.csv\"")], try await data.metricsCSV(q))
        case .operations:
            return json(operations.recent)
        case .actions:
            try Self.requireJSONBody(md)
            // 599f: `project-create` {folder} — the sandbox the folder's project file describes, made with
            // the options `doz up` gives it.
            if let d = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], d["action"] as? String == "project-create" {
                guard Set(d.keys) == ["action", "folder"], let folder = d["folder"] as? String, folder.count <= 1024 else {
                    throw WebAction.Invalid("project-create: only folder")
                }
                return json(try operations.start(try WebProject.createAction(folder: folder, settings: settings.current)), status: 202)
            }
            // 650: the page's bulk controls send `batch: true` — such an operation waits behind a person's own.
            let request = try WebAction.decodeRequest(body)
            // The sessions on this Mac: another computer ends or restarts one only with serve.mac_sessions = interactive.
            if request.action.isMacSession, let r = WebExposure.decideMacAction(ctx.principal, settings.macSessions) { throw r }
            // A workspace's brief speaks as you in its room: another computer only with serve.chat = write.
            if request.action.isWorkspace, let r = WebExposure.decideWorkspaceAction(ctx.principal, settings.chatServe) { throw r }
            // Filing an agent into a workspace or out of one: this Mac's own browser only, whatever the serve settings.
            if request.action.isFiling, let r = WebExposure.decideFilingAction(ctx.principal) { throw r }
            // Starting a workspace: this Mac's own browser only, whatever the serve settings (the brief posted as you, a bot's
            // token handed to a program, maybe an unfenced manager acting as you).
            if request.action.isStarting, let r = WebExposure.decideStartAction(ctx.principal) { throw r }
            // A new workspace from its project file: filled on the Mac (a browser never names a project path).
            if case .workspaceNew(var w, true) = request.action {
                try WebWorkspaceNew.fill(&w)
                return json(try operations.start(.workspaceNew(w, fromProject: false), priority: !request.batch), status: 202)
            }
            // A worker added or ended: this Mac's own browser only, whatever the serve settings (a participant and a token
            // made or revoked, a program started — maybe an unfenced one acting as you).
            if request.action.isWorker, let r = WebExposure.decideWorkerAction(ctx.principal) { throw r }
            // A workspace's lifecycle: this Mac's own browser only, whatever the serve settings (what it holds stopped, started
            // or removed; its rooms archived as you; a bot's token handed to a program again).
            if request.action.isLifecycle, let r = WebExposure.decideLifecycleAction(ctx.principal) { throw r }
            // A room archived or removed, a run's archive written again: this Mac's own browser only, whatever the settings.
            if request.action.isRoomLifecycle, let r = WebExposure.decideRoomAction(ctx.principal) { throw r }
            // An ask answered: this Mac's own browser only, whatever serve.chat says (a decision made as you).
            if request.action.isAsk, let r = WebExposure.decideAskAction(ctx.principal) { throw r }
            // Chat turned on, a workspace's room made: this Mac's own browser only (a server that listens; a room as you).
            if request.action.isChatOn, let r = WebExposure.decideChatOnAction(ctx.principal) { throw r }
            if request.action.isMakeRoom, let r = WebExposure.decideMakeRoomAction(ctx.principal) { throw r }
            // A space file saved: this Mac's own browser only, whatever the serve settings (it decides what the next up starts).
            if request.action.isSpace, let r = WebExposure.decideSpaceAction(ctx.principal) { throw r }
            // A fenced session's site allowed: this Mac's own browser only, whatever the serve settings (its network is what
            // holds an agent working as you on this Mac to its folder).
            if request.action.isMacNet, let r = WebExposure.decideMacNetAction(ctx.principal) { throw r }
            // An ended session on this Mac removed: this Mac's own browser only, whatever serve.mac_sessions says (a
            // forgotten session can no longer be restarted).
            if request.action.isMacForget, let r = WebExposure.decideMacForgetAction(ctx.principal) { throw r }
            // 790a: an agent kept running, or no longer: this Mac's own browser only (it is started again with nobody there).
            if request.action.isMacKeep, let r = WebExposure.decideMacKeepAction(ctx.principal) { throw r }
            // 791e: a service started, stopped or paused: this Mac's own browser only (kept running with nobody there).
            if request.action.isService, let r = WebExposure.decideMacKeepAction(ctx.principal) { throw r }
            // 791f: a schedule paused, resumed or sent now: this Mac's own browser only (it types into an agent).
            if request.action.isSchedule, let r = WebExposure.decideMacKeepAction(ctx.principal) { throw r }
            // 790b: a standing consent: this Mac's own browser only (it lets an agent with No fence start by itself, as you).
            if request.action.isMacConsent, let r = WebExposure.decideMacConsentAction(ctx.principal) { throw r }
            // An Agent / Bot changed: this Mac's own browser only, whatever the serve settings (a token made, replaced or revoked).
            if request.action.isBot, let r = WebExposure.decideBotAction(ctx.principal) { throw r }
            return json(try operations.start(request.action, priority: !request.batch), status: 202)
        case .operationsCancel:
            // 650: withdraw operations still queued — nothing was sent to the host for them (so not an action).
            try Self.requireJSONBody(md)
            return json(operations.cancel(try WebOperationsCancel.decode(body).ids))
        case .policyPreview(let name):
            try Self.requireJSONBody(md)
            guard case .netPolicy(_, let edit) = try WebAction.decode(Self.withAction("net-policy", sandbox: name, body)) else {
                throw WebRejection.notFound
            }
            return json(try await data.policyPreview(name, edit))
        case .terminal(let name):
            try Self.requireJSONBody(md)
            guard case .openSession(_, let session, nil) = try WebAction.decode(Self.withAction("open-session", sandbox: name, body)) else {
                throw WebAction.Invalid("terminal: only a session may be given")
            }
            return json(["message": try await data.openTerminal(name, session: session)])
        case .terminalTicket(let name):
            // 591: CSRF-checked (an unsafe method), then a one-use ticket bound to this session.
            try Self.requireJSONBody(md)
            guard settings.terminalsEnabled else { throw WebRejection.terminalsOff }
            let r = try WebTerminalTicketRequest.decode(body)
            let t = try await tickets.mint(cookie: cookie, sandbox: name, session: r.session, mode: r.mode, size: r.size, reattach: r.reattach, quiet: r.quiet)
            return json(WebTerminalTicketInfo(ticket: t, expiresInSeconds: Int(tickets.lifetime), session: r.session, mode: r.mode))
        case .terminalSocket, .macTerminalSocket:
            throw WebRejection.upgradeRequired            // answered in respond(); never dispatched
        case .macSessions:
            // The sessions on this Mac (WebMac.swift) — looking never starts a host. A remote browser here may at least watch.
            let access = remote ? settings.macSessions.rawValue : WebExposure.MacSessions.interactive.rawValue
            var answer = WebMacSessions(sessions: try await data.macSessions(), access: access, plan: !remote)
            if !remote { answer.needsYou = await data.macNeedsYou() }       // 790c (F7)
            return json(answer)
        case .workspaces, .loose:
            // One read-only HostOp each; another computer sees the rows on this Mac only as serve.mac_sessions allows.
            let all = WebWorkspaceListing(try await data.workspaces(loose: route == .loose))
            return json(WebWorkspaceReads.forBrowser(all, macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .groups:
            let macAllowed = WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)
            let l = try await data.groups()
            return json(GroupListing(groups: l.groups.map { WebWorkspaceReads.forBrowser($0, macAllowed: macAllowed) }))
        case .group(let g):
            try WebWorkspaceReads.checkName(g)
            return json(WebWorkspaceReads.forBrowser(try await data.group(g), macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .workspace(let w):
            try WebWorkspaceReads.checkName(w)
            let d = WebWorkspaceDetail(try await data.workspace(w))
            return json(WebWorkspaceReads.forBrowser(d, macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .workspaceBrief(let w):
            // Refused to another computer while serve.chat is off (WebExposure.decide, above).
            try WebWorkspaceReads.checkName(w)
            return json(WebWorkspaceBrief(try await data.workspaceBrief(w)))
        case .workspaceLog(let w, let since):
            try WebWorkspaceReads.checkName(w)
            return json(WebWorkspaceLog(try await data.workspaceLog(w, since: since),
                                        macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .bots, .botsRetired:
            return json(WebBotListing(route == .botsRetired ? try await data.retiredBots() : try await data.bots()))
        case .bot(let n):
            // bot-show with its instructions' text: the name by the chat rule first (400, never echoed); unknown → 404. Another
            // computer reads it too (the text is your prose, never a credential); a session on this Mac follows serve.mac_sessions.
            try WebBotReads.checkName(n)
            return json(WebBotReads.forBrowser(WebBotDetail(try await data.bot(n)), macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .templates:
            // The templates doz carries — no HostOp: read from this build's bundle (WebTemplates).
            return json(WebTemplates.list())
        case .macs:
            // One read-only HostOp; every browser that may read sees the same list (names and origins only).
            return json(WebMacList(try await data.macs(), thisMac: WebMacReads.thisMacName))
        case .macSessionScreen(let session):
            return json(try await data.sessionScreen(MacPlace.name, session: session))
        case .macSessionNetwork(let session):
            return json(try await data.macNetwork(session))
        case .macSessionTranscripts(let session):
            return json(try await data.macTranscripts(session))
        case .macSessionTranscript(let session, let endedAt, let name):
            // 683 M5: an archived conversation, whole, as a download — another computer only with `interactive`.
            if let r = WebExposure.decideMacExport(ctx.principal, settings.macSessions) { throw r }
            let file = WebMacTranscripts.fileName(endedAt: endedAt, name: name)      // both checked by the route's rules
            return .response(200, [("Content-Type", "application/x-ndjson; charset=utf-8"),
                                   ("Content-Disposition", "attachment; filename=\"\(file)\"")],
                             try await data.macTranscript(session, endedAt: endedAt, name: name))
        case .macSessionQuarantine(let session):
            return json(try await data.macQuarantine(session))
        case .macSessionFiles(let session, let path):
            // A read (`mac-session`: serve.mac_sessions watch or interactive for another computer); opening a file stays the
            // sandbox route's `files/open`, mac-screen — there is none for a session on this Mac.
            return json(try await data.macFiles(session, path: path))
        case .workspacePlan:
            // CSRF-checked (an unsafe method), the Mac's own browser only (WebExposure: mac-screen), the action's fields
            // strictly; exactly one read-only HostOp — nothing written, no daemon started. A project's fill that cannot be
            // made is the plan's first refusal.
            try Self.requireJSONBody(md)
            var (w, fromProject) = try WebWorkspaceNew.decodePlan(body)
            let project = WebWorkspaceNew.project(w)
            var refused: String?
            if fromProject {
                do { try WebWorkspaceNew.fill(&w) } catch let e as WebAction.Invalid { refused = e.message }
            }
            var plan = WebWorkspacePlan(try await data.workspacePlan(w), project: project)
            if let refused { plan.refusals.insert(refused, at: 0) }
            return json(plan)
        case .workerPlan:
            // CSRF-checked (an unsafe method), the Mac's own browser only (WebExposure: mac-screen), the workspace by its rule
            // and the action's fields strictly, before any call; exactly one read-only HostOp — nothing written, no daemon
            // started.
            try Self.requireJSONBody(md)
            let q = try WebWorkerAdd.decodePlan(body)
            return json(WebWorkerPlan(try await data.workerPlan(q), taskInFile: WorkerAddCommand.taskInFile(q)))
        case .workspaceLifecyclePlan:
            // CSRF-checked (an unsafe method), the Mac's own browser only (WebExposure: mac-screen), the workspace by its rule
            // and the verb strictly, before any call; exactly one read-only HostOp — nothing written, no daemon started.
            try Self.requireJSONBody(md)
            return json(WebWorkspaceLifecyclePlan(try await data.workspaceLifecyclePlan(try WebWorkspaceLifecycle.decodePlan(body))))
        case .workspaceReach:
            // A read that carries its question: CSRF-checked (an unsafe method), the workspace and the agent by their rules
            // strictly (400 before any call); exactly one read-only HostOp — no daemon started. Another computer: this Mac's
            // sessions only with serve.mac_sessions on, held secrets a count only.
            try Self.requireJSONBody(md)
            let reach = WebWorkspaceReach(try await data.workspaceReach(try WebWorkspaceViews.decodeReach(body)))
            return json(WebWorkspaceReach.forBrowser(reach, remote: ctx.principal.isRemote, macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .workspaceFolders:
            // The same, `workspace-folders`: what changed in a folder only this Mac's sessions work in follows serve.mac_sessions.
            try Self.requireJSONBody(md)
            let w = try WebWorkspaceViews.decodeFolders(body)
            let macAllowed = WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)
            let f = WebWorkspaceFolders(try await data.workspaceFolders(w))
            if macAllowed { return json(f) }
            let d = try await data.workspace(w.name ?? "")
            return json(WebWorkspaceFolders.forBrowser(f, macAllowed: false, macAgents: Set(d.agents.filter { $0.place.hasPrefix(MacPlace.name) }.map(\.name))))
        case .workspaceActivity:
            // The same, one page of `workspace-log`: the lines about this Mac's sessions follow serve.mac_sessions (counted).
            try Self.requireJSONBody(md)
            return json(WebWorkspaceActivity(try await data.workspaceActivity(try WebWorkspaceViews.decodeActivity(body)),
                                             macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .workspaceRuns:
            // A read that carries its question: CSRF-checked, the workspace by its rule strictly; one read-only HostOp.
            try Self.requireJSONBody(md)
            return json(try await data.workspaceRuns(try WebRuns.decodeRuns(body)))
        case .workspaceRunChat:
            // The same, `workspace-run-chat`: a run's messages from its verified archive (decided above as chat for another
            // computer); never a conversation or a screen.
            try Self.requireJSONBody(md)
            return json(try await data.workspaceRunChat(try WebRuns.decodeChat(body)))
        case .workspaceSpace:
            // A read that carries its question: CSRF-checked, the workspace by its rule strictly (400 before any call); one
            // read-only HostOp — the record's file, never a path from the request. Another computer only with serve.chat read
            // or write (decided above), and it never saves (`canSave` false: the command instead).
            try Self.requireJSONBody(md)
            let f = try await data.workspaceSpace(try WebSpace.decodeRead(body))
            return json(WebSpaceFile(f, canSave: !ctx.principal.isRemote, picture: WebSpace.picture(f.text)))
        case .workspaceDoc:
            // 781: a workspace made with no space file, drawn: its document (`workspace-doc` — the one `doz workspace doc`
            // prints, one read-only HostOp, the workspace by its rule strictly) in the renderer's words. Another computer only
            // with serve.chat read or write (decided above, as the space file); this Mac's agents left out of the drawing while
            // serve.mac_sessions keeps them from it. Never a path from the request; the document holds no token.
            try Self.requireJSONBody(md)
            let a = try await data.workspaceDoc(try WebSpace.decodeRead(body))
            return json(try WebWorkspaceDoc(a, macAllowed: WebGridsRequest.macAllowed(ctx.principal, settings.macSessions)))
        case .workspaceSpacePlan:
            // The page's open text planned: read in doz ui under the space file's rules (the record's path; `${VAR}` from the
            // .env beside it only), then the existing read-only `workspace-up-plan` — nothing written, no daemon started.
            try Self.requireJSONBody(md)
            let (w, text) = try WebSpace.decodePlan(body)
            return json(try await data.spacePlan(workspace: w, text: text))
        case .workspaceState:
            // `workspace-state`: this Mac's sessions as serve.mac_sessions allows (set here, never by the browser).
            try Self.requireJSONBody(md)
            var w = try WebSpace.decodeRead(body)
            w.macSessionsHidden = WebGridsRequest.macAllowed(ctx.principal, settings.macSessions) ? nil : true
            // An open ask's question: another computer only with serve.chat read or write; answered here only on this Mac.
            w.askTextHidden = ctx.principal.isRemote && settings.chatServe == .off ? true : nil
            w.asksAnsweredElsewhere = ctx.principal.isRemote ? true : nil
            return json(try await data.workspaceState(w))
        case .workspaceRunFrames:
            // `workspace-run-frames`: each frame projected as the state is (this Mac's sessions as serve.mac_sessions allows).
            try Self.requireJSONBody(md)
            var w = try WebSpace.decodeFrames(body)
            w.macSessionsHidden = WebGridsRequest.macAllowed(ctx.principal, settings.macSessions) ? nil : true
            return json(try await data.workspaceRunFrames(w))
        case .chatRoomPlan:
            // CSRF-checked, the Mac's own browser only (mac-screen), strict; one read-only HostOp — never `loose`.
            try Self.requireJSONBody(md)
            return json(try await data.chatRoomPlan(try WebRuns.decodePlan(body)))
        case .macSessionPlan:
            // 683 M5: CSRF-checked (an unsafe method, above), the Mac's own browser only (WebExposure: mac-screen), a strict
            // body; the command is built on the Mac from the enums. `open: true` only for an Open-in-Terminal shape.
            try Self.requireJSONBody(md)
            return json(try await data.macSessionPlan(try WebMacPlanRequest.decode(body)))
        case .macTerminalTicket:
            // CSRF-checked (an unsafe method), a strict body (a session named; interactive or watch), the mode decided for
            // this principal, then a one-use ticket bound to `@mac` — its socket attaches to a session the host holds.
            try Self.requireJSONBody(md)
            guard settings.terminalsEnabled else { throw WebRejection.terminalsOff }
            let r = try WebMacTicket.decode(body)
            if let rej = WebExposure.decideMacTerminal(r.mode, ctx.principal, settings.macSessions) { throw rej }
            let t = try await tickets.mint(cookie: cookie, sandbox: MacPlace.name, session: r.session, mode: r.mode, size: r.size, reattach: r.reattach)
            return json(WebTerminalTicketInfo(ticket: t, expiresInSeconds: Int(tickets.lifetime), session: r.session, mode: r.mode))
        case .settings:
            return json(settings.report())
        case .recipes:
            return json(settings.recipes(store: DozableStore(root: URL(fileURLWithPath: data.storePath))))
        case .settingsChange:
            try Self.requireJSONBody(md)
            let change = try WebSettingChange.decode(body)
            let report = try settings.apply(change)
            // 694: the daemon's login item follows daemon.always_on (daemon.login_item itself is set on the Mac only; with
            // always_on back on, an item is added only where daemon.login_item is already on).
            if change.key == SettingKey.alwaysOn {
                let ws = DozableStore(root: URL(fileURLWithPath: data.storePath))
                DaemonLoginItem.sync(store: ws, mode: .command, settings: settings.current, keepers: MacSessions.keptCount(store: ws))
            }
            return json(report)
        case .sessionScreen(let name, let session):
            return json(try await data.sessionScreen(name, session: session))
        case .terminalLayout(let name):
            return json(try await data.terminalLayout(name))
        case .bootLogs(let name):
            return json(try await data.bootLogs(name))
        case .bootLog(let name, let n):
            return json(try await data.bootLog(name, number: n))
        case .buildLog(let name):
            return json(try await data.buildLog(name))
        case .files(let name, let path):
            return json(try await data.files(name, path: path))
        case .filesWatch(let name, let paths):
            // 643: resolved and watched first (an isolated sandbox, a folder outside, a locked one: a plain error answer,
            // never an empty stream), then a client of the files hub.
            let watch = try await data.watchFiles(name, folders: paths)
            guard let client = filesHub.add(cookie: cookie) else { watch.cancel(); throw WebRejection.tooManyStreams }
            return .fileStream(client, watch)
        case .terminalLayoutSet(let name):
            try Self.requireJSONBody(md)
            return json(try await data.setTerminalLayout(name, try WebTerminalLayout.decode(body)))
        case .filesTree(let name):
            return json(try await data.fileTree(name))
        case .filesTreeSet(let name):
            try Self.requireJSONBody(md)
            return json(try await data.setFileTree(name, try WebFileTree.decode(body)))
        case .filesOpen(let name):
            // 644: the Mac's screen (WebExposure: mac-screen); CSRF-checked above; a strict body.
            try Self.requireJSONBody(md)
            return json(["message": try await data.openFile(name, try WebFileOpen.decode(body))])
        case .portOpen(let name):
            // 666: the Mac's screen (WebExposure: mac-screen); CSRF-checked above; a strict body. The host opens the port —
            // signed in when its recipe says how — and answers the plain URL only.
            try Self.requireJSONBody(md)
            return json(try await data.openPort(name, port: try WebPortOpen.decode(body)))
        case .editors:
            // 646: read-only (LaunchServices asked, nothing launched); mac-screen like files/open, which it serves.
            return json(try await data.editors())
        case .grids:
            // 648: CSRF-checked (an unsafe method, above), a strict body; the host's session-grids, never starting one.
            try Self.requireJSONBody(md)
            let items = try WebGridsRequest.decode(body)
            if items.contains(where: { MacPlace.isPlace($0.sandbox) }), !WebGridsRequest.macAllowed(ctx.principal, settings.macSessions) {
                throw WebRejection.macSession
            }
            return json(await data.grids(items))
        case .onboarding:
            var o = try await data.onboarding()
            let f = settings.onboardingFiles()
            o.settingsPath = f.settings
            o.settingsExists = f.settingsExists
            o.promptTemplatePath = f.template
            o.promptTemplateExists = f.templateExists
            return json(o)
        case .onboardingConfig:
            try Self.requireJSONBody(md)
            let written = try settings.writeOnboardingConfig(try WebOnboardingConfig.decode(body))
            UsageRuntime.recordOnboarding(via: "web", step: "settings", completed: false)   // only while statistics are on
            return json(written)
        case .signup:
            // CSRF-checked (an unsafe method, above), a strict body, the official build's package. The email is in this
            // request's body only: never logged, never in an answer, never in an error (one fixed message).
            try Self.requireJSONBody(md)
            guard Usage.isOfficial else { throw WebRejection.signupUnavailable }
            let r = try WebSignup.decode(body)
            do {
                return json(try await Usage.signup(r))
            } catch {
                throw HostError(.failed, WebSignup.failure)
            }
        case .updatesCheck:
            // 647: CSRF-checked (an unsafe method, above), the body {} only. The checker's own rules: never a development
            // build, never a guarded test run without its feed; forced, so the feed is asked past the CDN's copy.
            try Self.requireJSONBody(md)
            try WebUpdateCheck.decodeRequest(body)
            let current = WebUpdateNotice.current(own: version, installed: data.installedVersion())   // 714
            let ctx = UpdateContext.current(version: current, executable: HostLauncher.executablePath)
            let r = await UpdateChecker.check(ctx, force: true)
            return json(WebUpdateCheck(current: current, checkedAt: Date(), disabled: r.disabled, offline: r.offline,
                                       problem: r.problem, update: r.disabled == nil ? updateNotice : nil))
        case .uiRestart:
            // 714: CSRF-checked (an unsafe method, above), this Mac's browser only (WebExposure `mac-only`, above), the body
            // {} only. The restart `doz ui restart` makes (its checks, the same port), once, after this answer is written.
            try Self.requireJSONBody(md)
            try WebUpdateCheck.decodeRequest(body)
            guard let r = restarter else { throw HostError(.unavailable, "this doz ui cannot restart itself — on the Mac: doz ui restart") }
            if let why = r.check() { throw HostError(.failed, why) }
            if takeRestart() {
                Task.detached {
                    try? await Task.sleep(for: .milliseconds(300))
                    r.restart()
                }
            }
            return json(["restarting": origin.value])
        case .preparations:
            return json(try await data.preparations())
        case .accountAdd:
            // CSRF-checked (an unsafe method, above), then the setting, then a strict body. The
            // secret is in this request's body only; a failure's message is scrubbed of it.
            try Self.requireJSONBody(md)
            guard settings.secretEntryAllowed else { throw WebRejection.secretEntryOff }
            let a = try WebAccountAdd.decode(body)
            // 641 (D1): a replace only for a key that is failing now — or, from an explicit Edit… (`edit`), any key Dozable
            // keeps itself — read here, so the page's view cannot be stale.
            if a.replace, let why = a.replaceProblem(try await data.accounts().accounts) { throw WebAction.Invalid(why) }
            do {
                return json(try await data.addAccount(a))
            } catch let e as HostError {
                throw HostError(e.code, a.scrub(e.message))
            } catch {
                throw HostError(.failed, a.scrub(error.localizedDescription))
            }
        case .sandboxKey(let name):
            // The same model as accountAdd: CSRF (above), the setting, a strict body, scrubbed errors.
            try Self.requireJSONBody(md)
            guard settings.secretEntryAllowed else { throw WebRejection.secretEntryOff }
            let k = try WebKeySet.decode(body, sandbox: name)
            do {
                return json(try await data.setKey(k))
            } catch let e as HostError {
                throw HostError(e.code, k.scrub(e.message))
            } catch {
                throw HostError(.failed, k.scrub(error.localizedDescription))
            }
        case .dotfilesResolve:
            // 657: CSRF (above), a strict body; the host fetches on the Mac (with its own git login).
            try Self.requireJSONBody(md)
            return json(WebDotfilesResolved(try await data.dotfilesResolve(try WebDotfilesResolve.decode(body).source)))
        case .access:
            return json(try await data.access(check: nil))
        case .accessCheck:
            // 599e: changes no setting (the record of the last check only); POST (CSRF, above) — it starts
            // the host and carries the choices to confirm before they are written.
            try Self.requireJSONBody(md)
            return json(try await data.access(check: try WebAccessCheck.decode(body)))
        case .accessGithubKey:
            // The model of accountAdd: CSRF (above), the setting, a strict body, scrubbed errors.
            try Self.requireJSONBody(md)
            guard settings.secretEntryAllowed else { throw WebRejection.secretEntryOff }
            let k = try WebAccessGitHubKey.decode(body)
            do {
                return json(try await data.setAccessGitHubKey(k))
            } catch let e as HostError {
                throw HostError(e.code, k.scrub(e.message))
            } catch {
                throw HostError(.failed, k.scrub(error.localizedDescription))
            }
        case .workspaceCheck:
            // Changes nothing; POST (CSRF, above) because it carries a typed path.
            try Self.requireJSONBody(md)
            let q = try WebWorkspaceQuery.decode(body)
            let taken = Set(((try? await data.overview())?.sandboxes ?? []).map(\.name))
            return json(WebWorkspaceCheck.check(q, taken: taken, settings: settings.current, store: data.storePath))
        case .workspaceChoose:
            try Self.requireJSONBody(md)
            let start = try WebFolderPicker.decodeStart(body)
            let projects = (Workspace.defaultPath(name: "x", settings: settings.current) as NSString).deletingLastPathComponent
            return json(try await folderPicker.choose(start: WebFolderPicker.startFolder(start, projectsDir: projects)))
        case .quickAdd:
            // 599c: changes nothing; POST (CSRF, above) like the workspace check.
            try Self.requireJSONBody(md)
            let q = try WebQuickAddQuery.decode(body)
            async let overview = data.overview()
            async let images = data.images()
            async let accounts = data.accounts()
            let taken = Set(((try? await overview)?.sandboxes ?? []).map(\.name))
            return json(try q.plan(taken: taken, settings: settings.current, images: (try? await images) ?? [],
                                   accounts: (try? await accounts) ?? WebAccounts(accounts: [], defaultAccount: "none", keepalive: false)))
        case .projectOpen:
            // 599f: changes nothing; POST (CSRF, above) because it carries a path.
            try Self.requireJSONBody(md)
            let q = try WebProjectRequest.decode(body, allowed: ["folder"])
            return json(WebProject.open(q, settings: settings.current, store: data.storePath))
        case .projectPreview, .projectWrite:
            try Self.requireJSONBody(md)
            let writing = route == .projectWrite
            let q = try WebProjectRequest.decode(body, allowed: writing ? ["folder", "form", "explicit", "replace"] : ["folder", "form", "explicit"])
            let taken = Set(((try? await data.overview())?.sandboxes ?? []).map(\.name))
            if writing { return json(try WebProject.write(q, settings: settings.current, store: data.storePath, taken: taken)) }
            var (out, back) = try WebProject.preview(q, settings: settings.current, store: data.storePath, taken: taken)
            // 617: the review shows the plan (best effort — the file is the review's subject; a plan that cannot be made
            // leaves it out rather than failing the preview).
            out.plan = try? await data.plan(WebProject.planRequest(back, folder: out.folder, path: out.path, settings: settings.current))
            return json(out)
        case .projectsDirChoose:
            // 599c: the Mac's picker; what the person chose there is written here — never a path from the page.
            try Self.requireJSONBody(md)
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any], obj.isEmpty else {
                throw WebAction.Invalid("the body is {}")
            }
            let projects = (Workspace.defaultPath(name: "x", settings: settings.current) as NSString).deletingLastPathComponent
            let c = try await folderPicker.choose(start: WebFolderPicker.startFolder(projects, projectsDir: projects), prompt: WebFolderPicker.projectsPrompt)
            guard let path = c.path, !c.cancelled else { return json(WebProjectsDirChoice(path: nil, cancelled: true, report: settings.report())) }
            let report = try settings.applyProjectsDir(path, store: data.storePath)
            return json(WebProjectsDirChoice(path: (try? Workspace.normalize(path)) ?? path, cancelled: false, report: report))
        case .bases:
            return json(try await data.bases())
        case .tryCatalog:
            // 617: read-only — each agent's try plan from the host's read-only op (in-process with no host).
            // Every agent planned on ONE reading of the store (the host's `plans`) — it was one `plan` each, ~0.6 s apiece.
            let d = data
            let store = DozableStore(root: URL(fileURLWithPath: d.storePath)), current = settings.current
            return json(await WebTryCatalog.build(plans: { await d.plans($0) }, secretEntry: settings.secretEntryAllowed,
                                                  currency: AgentCurrency.all(store: store),
                                                  accounts: (try? await d.accounts().accounts) ?? [],
                                                  installs: { WebTryCatalog.installs(store: store, settings: current, images: $0) }))
        case .tryList:
            // 617: the list alone, from the recipes (no host, no plan) — the page draws its cards from it at once.
            let store = DozableStore(root: URL(fileURLWithPath: data.storePath))
            return json(WebTryCatalog.list(secretEntry: settings.secretEntryAllowed, currency: AgentCurrency.all(store: store),
                                           installs: WebTryCatalog.installs(store: store, settings: settings.current)))
        case .models(let source):
            // 618: read-only — the host's `models` (in-process with no host: the cache only), as a projection.
            return json(try await data.models(source))
        case .plan:
            // 617: changes nothing; POST (CSRF, above) like the quick-add question.
            try Self.requireJSONBody(md)
            return json(try await data.plan(try WebPlanQuery.decode(body).request))
        case .dockerfileChoose:
            // The MAC's file picker (CSRF above); opened at the field's folder, else the projects folder.
            try Self.requireJSONBody(md)
            let start = try WebFolderPicker.decodeStart(body)
            let projects = (Workspace.defaultPath(name: "x", settings: settings.current) as NSString).deletingLastPathComponent
            let from = start.map { s -> String in
                let e = (s as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: e, isDirectory: &isDir) && !isDir.boolValue ? (e as NSString).deletingLastPathComponent : s
            }
            return json(try await dockerfilePicker.choose(start: WebFolderPicker.startFolder(from, projectsDir: projects)))
        case .resources:
            return json(try await data.resources())
        case .resourcesPreview:
            // Changes nothing (a dry run); POST (CSRF, above) because it carries ids.
            try Self.requireJSONBody(md)
            return json(try await data.resourcesPreview(try WebResourcePreview.decode(body)))
        case .events:
            return json(await monitor.recent)
        case .doctor:
            return json(try await data.doctor())
        case .stream:
            guard let client = hub.add(cookie: cookie) else { throw WebRejection.tooManyStreams }
            await monitor.streamOpened()
            return .stream(client)
        case .chat(let c):
            return try await chatReply(c, md, body: body, cookie: cookie, writable: !ctx.principal.isRemote || settings.chatServe == .write,
                                       mac: !ctx.principal.isRemote)
        }
    }

    // MARK: server-sent events

    private func stream(_ client: SSEClient, conn: Connection, outbound: NIOAsyncChannelOutboundWriter<HTTPServerResponsePart>,
                        head: HTTPRequestHead) async throws {
        // `hello` first: the page (re)fetches everything on it — every (re)connect is a resync. 605: with
        // this build's page script and style, so a page of an older build offers a reload.
        let hello = (try? WebJSON.encoder.encode(WebHello(serverRun: serverRun, version: version, script: assets.pageScript,
                                                          style: assets.pageStyle))) ?? Data()
        try await sse(client, hub: hub, first: SSEFrame(event: "hello", id: hub.nextSeq(), json: hello), conn: conn, outbound: outbound, head: head)
    }

    /// 643: a file-watch stream — `files-ready` (what is watched) first, then a `files` event per coalesced batch (the
    /// watched folders whose listing changed — never a name — or `resync`). The same bounded queue, heartbeats and ends
    /// as the live-update stream.
    private func fileStream(_ client: SSEClient, _ watch: WebFileWatch, conn: Connection,
                            outbound: NIOAsyncChannelOutboundWriter<HTTPServerResponsePart>, head: HTTPRequestHead) async throws {
        let files = filesHub
        let ready = (try? WebJSON.encoder.encode(WebFilesReady(sandbox: watch.sandbox, folders: watch.folders))) ?? Data()
        let relay = Task {
            for await b in watch.batches {
                guard let d = try? WebJSON.encoder.encode(WebFileBatch(b)) else { continue }
                client.send(SSEFrame(event: "files", id: files.nextSeq(), json: d))
            }
        }
        defer { relay.cancel() }
        try await sse(client, hub: files, first: SSEFrame(event: "files-ready", id: files.nextSeq(), json: ready), conn: conn, outbound: outbound, head: head)
    }

    /// `beat`: the heartbeat (the session's re-check and the ping), the standard one unless given — chat's relay beats
    /// every 2 s, so a browser that went away (only a failed write tells) lets go of its upstream within seconds.
    private func sse(_ client: SSEClient, hub: SSEHub, first: SSEFrame, conn: Connection,
                     outbound: NIOAsyncChannelOutboundWriter<HTTPServerResponsePart>, head: HTTPRequestHead, beat: TimeInterval? = nil) async throws {
        defer { hub.remove(client) }
        var h = HTTPHeaders()
        for (k, v) in WebSecurity.responseHeaders { h.add(name: k, value: v) }
        h.add(name: "Content-Type", value: "text/event-stream; charset=utf-8")
        h.add(name: "Cache-Control", value: "no-store")
        try await outbound.write(.head(HTTPResponseHead(version: head.version, status: .ok, headers: h)))
        try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: first.bytes))))
        conn.channel.closeFuture.whenComplete { _ in client.finish(.clientGone) }
        let auth = self.auth, cookie = client.cookie, beat = beat ?? limits.heartbeatInterval, channel = conn.channel
        let heartbeat = Task {
            var overflowSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(beat * 1000)))
                if Task.isCancelled { return }
                if client.end == .overflow {
                    // Ended for overflow but the writer is stuck on a peer that reads nothing: close it.
                    if let t = overflowSince, Date().timeIntervalSince(t) > max(1, beat) { channel.close(promise: nil); return }
                    overflowSince = overflowSince ?? Date()
                    continue
                }
                guard await auth.isValid(cookie) else { client.finish(.sessionEnded); return }
                client.send(SSEFrame(comment: "ping"))
            }
        }
        defer { heartbeat.cancel() }
        for await f in client.frames {
            try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: f.bytes))))
        }
        var movedTo: String?
        let last: String? = switch client.end {
        case .overflow: "resync"
        case .sessionEnded: "session-ended"
        case .shutdown: "shutdown"
        case .rotated: "rotated"
        case .replaced: "replaced"
        case .restarting: "restarting"
        case .moved(let o): { movedTo = o; return "moved" }()
        case .revoked: "revoked"
        case .chatGone: "chat-gone"
        case .clientGone, nil: nil
        }
        if let last {
            // 605: `moved` says where doz ui went (an origin — no key).
            var body = ["reason": last]
            if let movedTo { body["origin"] = movedTo }
            let d = (try? WebJSON.encoder.encode(body)) ?? Data()
            try await outbound.write(.body(.byteBuffer(ByteBuffer(bytes: SSEFrame(event: last == "resync" ? "resync" : "end", id: hub.nextSeq(), json: d).bytes))))
        }
        try await outbound.write(.end(nil))
    }
}
