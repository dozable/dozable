import Darwin
import Foundation
import DozableKit
import DozableHost

/// Everything the UI can show and do, as typed calls. The server knows nothing else: it has no path
/// to a VM, a keychain or a file except through these calls (tests substitute a fake).
extension DozableWebData {
    /// 859: a data source that keeps no attention (a test's fake) takes a look and does nothing.
    public func sessionLooked(place: String, session: String) async throws {}
}

public protocol DozableWebData: Sendable {
    var storePath: String { get }
    /// 714: the release installed now at this dashboard's stable path (the update notice compares with it).
    func installedVersion() -> String?
    func overview() async throws -> WebOverview
    func sandbox(_ name: String) async throws -> WebSandboxDetail
    func sessions(_ name: String) async throws -> [WebSessionRow]
    func network(_ name: String) async throws -> WebNetwork
    func images() async throws -> [WebImage]
    /// 593: the lineage (the host's `image-tree`; in-process from the store when no host runs).
    func imageTree() async throws -> WebImageTree
    func accounts() async throws -> WebAccounts
    func metrics(_ q: WebMetricsQuery) async throws -> WebMetrics
    /// Every row of the filter, as CSV (cells that a spreadsheet would run as a formula are defused).
    func metricsCSV(_ q: WebMetricsQuery) async throws -> Data
    func doctor() async throws -> [WebDoctorCheck]
    /// The host's event stream, while a host runs (nil when none does). The stream ends when the
    /// host goes away or the task consuming it is cancelled.
    func hostEvents() -> AsyncStream<HostEvent>?
    /// Phase 2: one host operation (a `WebAction`'s request), starting the host when needed, its
    /// progress lines passed to `onEvent`. Returns the host's result.
    func perform(_ r: HostRequest, onEvent: @escaping @Sendable (HostEvent) -> Void) async throws -> JSONValue
    /// What a policy edit would make of the sandbox's policy (nothing changes).
    func policyPreview(_ name: String, _ edit: WebPolicyEdit) async throws -> WebPolicyPreview
    /// Open Terminal.app attached to the sandbox's session. Returns a line for the page.
    func openTerminal(_ name: String, session: String?) async throws -> String
    /// 591: attach to a session (nil: the image's own) for a browser terminal — the host's `attach`
    /// with `wake: false`, exactly as the CLI sends it. `size` 0×0 keeps the session's size (watch).
    func attachTerminal(_ name: String, session: String?, size: TermSize) async throws -> any WebTerminalAttachment
    /// 591: the boot console as it is written (the host's `console --follow`); nil when no host runs.
    func bootConsole(_ name: String) -> AsyncStream<String>?
    /// 593 §9: a session's last saved screen (`session-screen`; in-process when no host runs).
    func sessionScreen(_ name: String, session: String) async throws -> WebSavedScreen
    /// 593 §9: the sandbox's terminal layout (nil: none yet), and its change (`terminal-layout-set` —
    /// through the host when one runs, else in-process: it never starts one).
    func terminalLayout(_ name: String) async throws -> WebTerminalLayout?
    func setTerminalLayout(_ name: String, _ layout: TerminalLayout) async throws -> WebTerminalLayout?
    /// 859: a person looked at a session (its tab shown in a focused window).
    func sessionLooked(place: String, session: String) async throws
    /// 593: the kept boots (the host's `boot-log`; in-process when no host runs), and one rendered.
    func bootLogs(_ name: String) async throws -> WebBootList
    func bootLog(_ name: String, number: Int) async throws -> WebBootLog
    /// 617: the build log of the sandbox's image (the host's `build-log`; in-process when no host runs).
    func buildLog(_ name: String) async throws -> WebBuildLog
    /// 594: the onboarding wizard's facts — the checks, the account step, the images, the preparations,
    /// the store's onboarding record (the settings file's part is the server's).
    func onboarding() async throws -> WebOnboarding
    /// 594: the image preparations in the host (running, then recent); empty with no host.
    func preparations() async throws -> [WebPreparation]
    /// 594 (owner ruling): add an account from a key or a token — the host's `account-add`, exactly
    /// the request `doz account add` sends (`HostRequest.accountAdd`), with no progress callback (so
    /// nothing of it reaches an operation or an event). Returns the accounts (never a secret).
    func addAccount(_ a: WebAccountAdd) async throws -> WebAccounts
    /// 594 (owner ruling): a sandbox's own Anthropic key — the host's `key-set`, exactly the request
    /// `doz key set NAME --anthropic` sends (`HostRequest.keySet`, source `browser`), no progress
    /// callback. Returns the sandbox's keys (never a secret).
    func setKey(_ k: WebKeySet) async throws -> [WebCredential]
    /// 595: the Resources account (the host's `resources`; in-process when no host runs), and what a
    /// deletion would do (a dry run — changes nothing).
    func resources() async throws -> WebResources
    func resourcesPreview(_ p: WebResourcePreview) async throws -> ResourcePlan
    /// 594 W18: the host's state without starting one (read before each overview); nil when the
    /// source cannot tell (the overview's `host` is then all there is).
    func hostProbe() -> WebHostProbe?
    /// 594 W18: a host answers its socket now (a terminal's REattach waits for one rather than start
    /// one: an open page must never undo a `doz host stop`).
    func hostAnswers() -> Bool
    /// 594 W20: stop an OLDER host and start this UI's build (refused otherwise).
    func restartHost(onEvent: @escaping @Sendable (HostEvent) -> Void) async throws -> JSONValue
    /// Chat on — exactly `doz chat on [--name NAME]`: named first when you have no name (`chat-sync` with it, chat still off),
    /// `chat.enabled` set in the settings file, then `chat-sync` until the chat server is ready (its `ChatServerState`).
    func chatOn(name: String?) async throws -> JSONValue
    /// 596: the recommended bases and Apple's container tool (the host's `bases` and `builder-status`,
    /// in-process when no host runs — looking never starts anything).
    func bases() async throws -> WebBases
    /// 599e: the Access report — from the record (never starting a host), or after a live check of
    /// `items` (the host's `access` with `check`), of `choices` when given (else the settings').
    func access(check: WebAccessCheck?) async throws -> AccessReport
    /// 599e: set or remove the default GitHub key (the host's `access-github-key`); never echoed.
    func setAccessGitHubKey(_ k: WebAccessGitHubKey) async throws -> AccessReport
    /// 599h: a sandbox's tools layer — the plan and the last apply (the host's `tools`; a host must run).
    func tools(_ name: String) async throws -> ToolsLayerReport
    /// 657: a dotfiles source's head and what applying it does (the host's `dotfiles-resolve` — it fetches on the Mac).
    func dotfilesResolve(_ source: String?) async throws -> DotfilesResolved
    /// 617: the host's read-only `plan` for a try or a new sandbox (in-process when no host runs).
    func plan(_ r: PlanRequest) async throws -> WebPlan
    /// 617: many plans on one reading of the store (the Quick try's readiness); nil: that one could not be planned.
    func plans(_ rs: [PlanRequest]) async -> [WebPlan?]
    /// 618: the models a provider or gateway offers (the host's `models`; in-process with no host: the cache only).
    func models(_ source: String) async throws -> WebModelList
    /// 643: one folder of a sandbox's /workspace (the host's read-only `files-list`; in-process when no host runs).
    func files(_ name: String, path: String?) async throws -> WebFileList
    /// 643: watch folders of a sandbox's SHARED workspace — in this process, on the Mac (never the host, never the guest).
    /// An isolated sandbox is refused (list it again to refresh).
    func watchFiles(_ name: String, folders: [String]) async throws -> WebFileWatch
    /// 644: the Files panel's open folders (the host's `files-tree`), and their change (`files-tree-set` — through the
    /// host when one runs, else in-process: it never starts one).
    func fileTree(_ name: String) async throws -> WebFileTree
    func setFileTree(_ name: String, _ state: FileTreeState) async throws -> WebFileTree
    /// 644: open a file of a shared workspace on the Mac, or show it in the Finder (`files-open`). One line for the page.
    func openFile(_ name: String, _ o: WebFileOpen) async throws -> String
    /// 666: open a running sandbox's web port in this Mac's browser — signed in when its recipe declares how (`port-open`).
    func openPort(_ name: String, port: Int) async throws -> WebPortOpened
    /// 646: the editors `openFile`'s `app` takes on this Mac (the host's read-only `editors`; in-process when no host runs).
    func editors() async throws -> [WebEditor]
    /// 648: the running sessions' pictures as cells (the host's `session-grids`) — NEVER starting a host: with none,
    /// every item is unavailable.
    func grids(_ items: [SessionGridRequest]) async -> WebGrids
    /// The sessions on this Mac (`@mac`): the host's `sessions` for the place, read from its socket folder in-process when
    /// no host runs — looking never starts one.
    /// 790c (F7): this Mac's own Needs you (nil: none, or no daemon). A default (none) for a source that has none.
    func macNeedsYou() async -> [FeedNeedsYou]?
    func macSessions() async throws -> [WebMacSession]
    /// 683 M5: a fenced session's Network tab — its permissions and policy (`net-permissions`/`net-policy` for the place),
    /// its connection log and its fence's refusals (a host's; empty with none). Looking never starts a host.
    func macNetwork(_ session: String) async throws -> WebMacNetwork
    /// 683 M5: its archived conversations (`session-transcripts`), and one of them whole — an archived `<uuid>.jsonl` the
    /// listing names, read without following a link (`MacFenceHostFS`); nothing else is ever read.
    func macTranscripts(_ session: String) async throws -> WebMacTranscripts
    func macTranscript(_ session: String, endedAt: String, name: String) async throws -> Data
    /// 683 M5: what the git guard took out (`session-quarantine`).
    func macQuarantine(_ session: String) async throws -> WebMacQuarantine
    /// One folder of a session's own folder (the host's read-only `files-list` for `@mac`; in-process when no host runs).
    func macFiles(_ session: String, path: String?) async throws -> WebFileList
    /// 683 M5: the New session wizard's plan, built on the Mac; with `open` (an Open-in-Terminal shape only — checked by
    /// the caller) the one-shot `.command` file is written in `<store>/ui-terminal/` and opened by the person's terminal app.
    func macSessionPlan(_ r: WebMacPlanRequest) async throws -> WebMacPlan
    /// The New workspace wizard's plan (`workspace-plan` — `WebWorkspaceNew.planRequest`): nothing written; in-process when
    /// no daemon runs.
    func workspacePlan(_ w: WorkspaceRequest) async throws -> WorkspacePlan
    /// The Add a worker page's plan (`worker-plan` — `WebWorkerAdd.planRequest`): nothing written; in-process when no daemon
    /// runs.
    func workerPlan(_ q: WorkerRequest) async throws -> WorkerPlan
    /// A lifecycle verb's plan (`workspace-lifecycle-plan` — `WebWorkspaceLifecycle.planRequest`): nothing written; in-process
    /// when no daemon runs.
    func workspaceLifecyclePlan(_ w: WorkspaceRequest) async throws -> WorkspaceLifecyclePlan
    func workspaceRuns(_ w: WorkspaceRequest) async throws -> WorkspaceRunsListing
    func workspaceRunChat(_ w: WorkspaceRequest) async throws -> WorkspaceRunChat
    func chatRoomPlan(_ q: ChatRoomRequest) async throws -> ChatRoomPlan
    /// A space workspace: its file as it is now (`workspace-space`), what is true about it (`workspace-state`) — each the CLI's
    /// request (`WebSpace.request`), in-process when no daemon runs — and the page's open text planned (`spacePlan`: the
    /// record's path and the files beside it read in doz ui, then the existing `workspace-up-plan`).
    func workspaceSpace(_ w: WorkspaceRequest) async throws -> WorkspaceSpaceFile
    func workspaceState(_ w: WorkspaceRequest) async throws -> SpaceState
    func spacePlan(workspace: String, text: String) async throws -> SpacePlan
    func workspaceRunFrames(_ w: WorkspaceRequest) async throws -> SpaceRunDetail
    /// 781: a workspace's document (`workspace-doc`, the CLI's request): what a workspace made with no space file is drawn from.
    func workspaceDoc(_ w: WorkspaceRequest) async throws -> WorkspaceDocumentAnswer
    /// A workspace's wide views: what each agent can reach and hold (`workspace-reach`), its folders' changes and restore
    /// points (`workspace-folders`), one page of its log (`workspace-log` with `before`/`limit`) — each the CLI's request
    /// (`WebWorkspaceViews.request`); in-process when no daemon runs.
    func workspaceReach(_ w: WorkspaceRequest) async throws -> WorkspaceReach
    func workspaceFolders(_ w: WorkspaceRequest) async throws -> WorkspaceFolders
    func workspaceActivity(_ w: WorkspaceRequest) async throws -> WorkspaceLogPage
    /// The workspaces and the loose agents (`workspace-ls`; `loose`: `--loose`), a workspace (`workspace-show`), the Agents /
    /// Bots (`bot-ls`) — each the request `WebWorkspaceReads.request(for:)` builds; in-process when no daemon runs.
    func workspaces(loose: Bool) async throws -> WorkspaceListing
    func workspace(_ name: String) async throws -> WorkspaceDetail
    /// A workspace with its brief's text (`workspace-show --brief`), and its log (`workspace-log`, `since`).
    func workspaceBrief(_ name: String) async throws -> WorkspaceDetail
    func workspaceLog(_ name: String, since: Date?) async throws -> [WorkspaceLogEntry]
    func bots() async throws -> BotListing
    /// The retired bots (`bot-ls --retired`) and one bot with its instructions' text (`bot-show --instructions`).
    func retiredBots() async throws -> BotListing
    func bot(_ name: String) async throws -> BotDetail
    /// Your Macs (`macs-ls` — `WebMacReads.request(for: .macs)`); in-process when no daemon runs.
    func macs() async throws -> MacListing
    /// 792: the workspace groups (`group-ls`) and one (`group-show`) — the CLI's requests; in-process when no daemon runs.
    func groups() async throws -> GroupListing
    func group(_ name: String) async throws -> GroupDetail
}

extension DozableWebData {
    /// 714: the doz installed now (nil: not known — a test's data source).
    public func installedVersion() -> String? { nil }
    public func tools(_ name: String) async throws -> ToolsLayerReport { throw HostError(.notImplemented, "tools") }
    public func dotfilesResolve(_ source: String?) async throws -> DotfilesResolved { throw HostError(.notImplemented, "dotfiles") }
    public func plan(_ r: PlanRequest) async throws -> WebPlan { throw HostError(.notImplemented, "plan") }
    public func models(_ source: String) async throws -> WebModelList { throw HostError(.notImplemented, "models") }
    public func files(_ name: String, path: String?) async throws -> WebFileList { throw HostError(.notImplemented, "files") }
    public func watchFiles(_ name: String, folders: [String]) async throws -> WebFileWatch { throw HostError(.notImplemented, "files") }
    public func fileTree(_ name: String) async throws -> WebFileTree { throw HostError(.notImplemented, "files") }
    public func setFileTree(_ name: String, _ state: FileTreeState) async throws -> WebFileTree { throw HostError(.notImplemented, "files") }
    public func openFile(_ name: String, _ o: WebFileOpen) async throws -> String { throw HostError(.notImplemented, "files") }
    public func openPort(_ name: String, port: Int) async throws -> WebPortOpened { throw HostError(.notImplemented, "ports") }
    public func editors() async throws -> [WebEditor] { throw HostError(.notImplemented, "editors") }
    public func grids(_ items: [SessionGridRequest]) async -> WebGrids { .unavailable(items, WebGrids.sentence(.noHost)) }
    public func macSessions() async throws -> [WebMacSession] { [] }
    public func macNeedsYou() async -> [FeedNeedsYou]? { nil }
    public func macNetwork(_ session: String) async throws -> WebMacNetwork { throw HostError(.notImplemented, "mac network") }
    public func macTranscripts(_ session: String) async throws -> WebMacTranscripts { throw HostError(.notImplemented, "transcripts") }
    public func macTranscript(_ session: String, endedAt: String, name: String) async throws -> Data { throw HostError(.notImplemented, "transcripts") }
    public func macQuarantine(_ session: String) async throws -> WebMacQuarantine { throw HostError(.notImplemented, "quarantine") }
    public func macFiles(_ session: String, path: String?) async throws -> WebFileList { throw HostError(.notImplemented, "files") }
    public func macSessionPlan(_ r: WebMacPlanRequest) async throws -> WebMacPlan { throw HostError(.notImplemented, "session plan") }
    public func workspacePlan(_ w: WorkspaceRequest) async throws -> WorkspacePlan { throw HostError(.notImplemented, "workspaces") }
    public func workerPlan(_ q: WorkerRequest) async throws -> WorkerPlan { throw HostError(.notImplemented, "workers") }
    public func workspaceLifecyclePlan(_ w: WorkspaceRequest) async throws -> WorkspaceLifecyclePlan { throw HostError(.notImplemented, "workspaces") }
    public func workspaceRuns(_ w: WorkspaceRequest) async throws -> WorkspaceRunsListing { throw HostError(.notImplemented, "workspaces") }
    public func workspaceRunChat(_ w: WorkspaceRequest) async throws -> WorkspaceRunChat { throw HostError(.notImplemented, "workspaces") }
    public func chatRoomPlan(_ q: ChatRoomRequest) async throws -> ChatRoomPlan { throw HostError(.notImplemented, "workspaces") }
    public func workspaceSpace(_ w: WorkspaceRequest) async throws -> WorkspaceSpaceFile { throw HostError(.notImplemented, "workspaces") }
    public func workspaceState(_ w: WorkspaceRequest) async throws -> SpaceState { throw HostError(.notImplemented, "workspaces") }
    public func spacePlan(workspace: String, text: String) async throws -> SpacePlan { throw HostError(.notImplemented, "workspaces") }
    public func workspaceRunFrames(_ w: WorkspaceRequest) async throws -> SpaceRunDetail { throw HostError(.notImplemented, "workspaces") }
    public func workspaceDoc(_ w: WorkspaceRequest) async throws -> WorkspaceDocumentAnswer { throw HostError(.notImplemented, "workspaces") }
    public func workspaceReach(_ w: WorkspaceRequest) async throws -> WorkspaceReach { throw HostError(.notImplemented, "workspaces") }
    public func workspaceFolders(_ w: WorkspaceRequest) async throws -> WorkspaceFolders { throw HostError(.notImplemented, "workspaces") }
    public func workspaceActivity(_ w: WorkspaceRequest) async throws -> WorkspaceLogPage { throw HostError(.notImplemented, "workspaces") }
    public func workspaces(loose: Bool) async throws -> WorkspaceListing { throw HostError(.notImplemented, "workspaces") }
    public func workspace(_ name: String) async throws -> WorkspaceDetail { throw HostError(.notImplemented, "workspaces") }
    public func workspaceBrief(_ name: String) async throws -> WorkspaceDetail { throw HostError(.notImplemented, "workspaces") }
    public func workspaceLog(_ name: String, since: Date?) async throws -> [WorkspaceLogEntry] { throw HostError(.notImplemented, "workspaces") }
    public func bots() async throws -> BotListing { throw HostError(.notImplemented, "bots") }
    public func retiredBots() async throws -> BotListing { throw HostError(.notImplemented, "bots") }
    public func bot(_ name: String) async throws -> BotDetail { throw HostError(.notImplemented, "bots") }
    public func macs() async throws -> MacListing { throw HostError(.notImplemented, "macs") }
    public func groups() async throws -> GroupListing { throw HostError(.notImplemented, "groups") }
    public func group(_ name: String) async throws -> GroupDetail { throw HostError(.notImplemented, "groups") }
    public func plans(_ rs: [PlanRequest]) async -> [WebPlan?] { var out: [WebPlan?] = []; for r in rs { out.append(try? await plan(r)) }; return out }
    public func access(check: WebAccessCheck?) async throws -> AccessReport { throw HostError(.notImplemented, "access") }
    public func setAccessGitHubKey(_ k: WebAccessGitHubKey) async throws -> AccessReport { throw HostError(.notImplemented, "access") }
    public func bases() async throws -> WebBases { throw HostError(.notImplemented, "bases") }
    public func restartHost(onEvent: @escaping @Sendable (HostEvent) -> Void) async throws -> JSONValue {
        throw HostError(.notImplemented, "daemon restart")
    }
    public func chatOn(name: String?) async throws -> JSONValue { throw HostError(.notImplemented, "chat on") }
    public func hostProbe() -> WebHostProbe? { nil }
    public func hostAnswers() -> Bool { true }
    public func onboarding() async throws -> WebOnboarding { throw HostError(.notImplemented, "onboarding") }
    public func preparations() async throws -> [WebPreparation] { [] }
    public func addAccount(_ a: WebAccountAdd) async throws -> WebAccounts { throw HostError(.notImplemented, "accounts") }
    public func setKey(_ k: WebKeySet) async throws -> [WebCredential] { throw HostError(.notImplemented, "keys") }
    public func resources() async throws -> WebResources { throw HostError(.notImplemented, "resources") }
    public func resourcesPreview(_ p: WebResourcePreview) async throws -> ResourcePlan { throw HostError(.notImplemented, "resources") }
}

/// `GET /api/v1/metrics[.csv]?image=…&days=…&steps=0|1`.
public struct WebMetricsQuery: Equatable, Sendable {
    public var image: String?
    public var days: Double?
    public var steps: Bool

    public init(image: String? = nil, days: Double? = nil, steps: Bool = false) {
        self.image = image
        self.days = days
        self.steps = steps
    }

    public var filter: MetricsFilter {
        MetricsFilter(image: image, since: days.map { Date().addingTimeInterval(-$0 * 86_400) }, includeSteps: steps)
    }

    /// From a query string: only these three keys, each by its rule; anything else is not a route.
    public static func parse(_ query: String?) -> WebMetricsQuery? {
        var q = WebMetricsQuery()
        guard let query, !query.isEmpty else { return q }
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard kv.count == 2 else { return nil }
            switch kv[0] {
            case "image":
                if kv[1].isEmpty { continue }
                // `custom:NAME` arrives as custom%3ANAME (the only escape accepted).
                let v = kv[1].replacingOccurrences(of: "%3A", with: ":").replacingOccurrences(of: "%3a", with: ":")
                guard v.range(of: "^(custom:)?[a-z0-9][a-z0-9-]{0,39}$", options: .regularExpression) != nil else { return nil }
                q.image = v
            case "days":
                if kv[1].isEmpty { continue }
                guard let d = Double(kv[1]), d > 0, d <= 3650 else { return nil }
                q.days = d
            case "steps":
                guard kv[1] == "0" || kv[1] == "1" else { return nil }
                q.steps = kv[1] == "1"
            default:
                return nil
            }
        }
        return q
    }
}

/// The real source: a CLIENT of the store's host (`<store>/host.sock`, the same JSON-lines protocol
/// as the CLI) — the UI never owns a VM. With no host running it answers from the store in this
/// process (`HostCore(readOnly: true)`), exactly as the CLI's read-only commands do: looking never
/// starts the host, except when a crashed host left a sandbox that only a host can recover (the
/// CLI's rule too).
public final class HostWebData: DozableWebData, @unchecked Sendable {
    public let store: DozableStore
    public let version: String
    let doctorChecks: @Sendable () -> [WebDoctorCheck]
    /// Records beyond this are left out of the network view (the log lives in the host's memory).
    let logLimit = 500
    private let lock = NSLock()
    private var doctorCache: (Date, [WebDoctorCheck])?

    /// The `doz` executable Terminal runs (this process's own, symlinks resolved).
    let executable: String
    /// 714: the release installed now (`StableExecutable.installedVersion`) — nil when not known.
    let installed: @Sendable () -> String?
    let terminalLauncher: @Sendable (String) throws -> Void

    /// 594: whether Claude Code is signed in on this Mac (the onboarding's account step) — read-only.
    let macLogin: @Sendable () -> Bool
    private var macLoginCache: (Date, Bool)?
    /// 643: this UI's file watches (one FSEventStream per sandbox, shared by every open watch stream).
    let fileWatches = FileWatchHub()
    /// The space view's plan: the CLI's reading of a space file (its resolver lives with the CLI — Yams is the CLI's alone),
    /// given the store, the workspace, the page's text and the way this data source asks the daemon (in-process with none).
    /// Set by `doz ui` before it serves; nil: not offered.
    public var spacePlanner: (@Sendable (_ store: String, _ workspace: String, _ text: String,
                                         _ send: @escaping @Sendable (HostRequest) async throws -> JSONValue) async throws -> SpacePlan)?

    public init(store: DozableStore, version: String, executable: String = HostLauncher.executablePath,
                terminal: (@Sendable (String) throws -> Void)? = nil,
                macLogin: @escaping @Sendable () -> Bool = { false },
                installed: @escaping @Sendable () -> String? = { nil },
                doctor: @escaping @Sendable () -> [WebDoctorCheck]) {
        self.store = store
        self.version = version
        self.executable = executable
        self.installed = installed
        terminalLauncher = terminal ?? TerminalHandoff.launcher(store: store)
        self.macLogin = macLogin
        doctorChecks = doctor
    }

    // MARK: 594 — onboarding

    public func onboarding() async throws -> WebOnboarding {
        let status = try await query(HostRequest(.prepareStatus)).0.decode(PrepareStatus.self)
        let doctor = try await self.doctor()
        // 634: the disk line is the store's base's need.
        let base = status.base.flatMap { BaseCatalogue.base($0.id) } ?? BaseCatalogue.all[0]
        let checks = Onboarding.checks(doctor: doctor.map { (check: $0.check, status: $0.status, detail: $0.detail) }, store: store,
                                       base: base, prepared: status.base?.prepared == true)
        let signedIn: Bool
        if let (t, v) = lock.withLock({ macLoginCache }), Date().timeIntervalSince(t) < 30 {
            signedIn = v
        } else {
            let probe = macLogin
            signedIn = (try? await blocking { probe() }) ?? false
            lock.withLock { macLoginCache = (Date(), signedIn) }
        }
        let file = AccountStore(store: store, settings: .load()).load()
        // 634: this Mac's own Codex login, as the accounts list says it (read-only; never the Mac's file here).
        let codexMac = ((try? await accounts())?.accounts ?? []).contains { $0.kind == AccountKind.codexMac.rawValue && ($0.state == "ok" || $0.state == "expired") }
        return WebOnboarding(status: status, checks: checks, freeBytes: Onboarding.volume(of: store)?.free, macSignedIn: signedIn,
                             codexMac: codexMac, defaultAccount: file.defaultAccount)
    }

    public func addAccount(_ a: WebAccountAdd) async throws -> WebAccounts {
        let store = self.store
        // 641: `replace` (the server checked the key is failing) is the CLI's --force — the same request.
        let r = a.provider.map { HostRequest.keyAccountAdd(name: a.name, provider: $0, secret: a.secret, force: a.replace) }
            ?? HostRequest.accountAdd(name: a.name, kind: a.kind, plan: a.plan, secret: a.secret, force: a.replace)
        let m = try await blocking { try HostClient.request(r, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try await accounts()
    }

    public func setKey(_ k: WebKeySet) async throws -> [WebCredential] {
        let store = self.store
        let r = HostRequest.keySet(name: k.sandbox, secret: k.secret, source: "browser")
        let m = try await blocking { try HostClient.request(r, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try (m.result ?? .null).decode([CredentialRow].self).map(WebCredential.init)
    }

    public func access(check: WebAccessCheck?) async throws -> AccessReport {
        guard let check else { return try await query(HostRequest(.access)).0.decode(AccessReport.self) }
        let store = self.store
        var r = HostRequest(.access)
        r.check = true
        r.items = check.items
        r.accessChoices = check.choices?.dictionary
        let request = r
        let m = try await blocking { try HostClient.request(request, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try (m.result ?? .null).decode(AccessReport.self)
    }

    public func dotfilesResolve(_ source: String?) async throws -> DotfilesResolved {
        let store = self.store
        var r = HostRequest(.dotfilesResolve)
        r.dotfilesSource = source
        let request = r
        let m = try await blocking { try HostClient.request(request, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try (m.result ?? .null).decode(DotfilesResolved.self)
    }

    public func tools(_ name: String) async throws -> ToolsLayerReport {
        let store = self.store
        guard store.hostIsRunning() else { throw HostError(.unavailable, "the daemon is not running — a sandbox's tools are set up when it starts") }
        let m = try await blocking { try HostClient.request(HostRequest(.tools, name: name), store: store, autostart: false) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try (m.result ?? .null).decode(ToolsLayerReport.self)
    }

    /// 648: through a RUNNING host only (`autostart: false`; with none, or a stopping one, every item is unavailable —
    /// the page asks twice a second and must never start a host or bring a stopped one back). No in-process answer
    /// either: there would be no watcher to ask, and loading the store twice a second would cost for nothing.
    public func grids(_ items: [SessionGridRequest]) async -> WebGrids {
        let store = self.store
        guard !items.isEmpty else { return WebGrids([]) }
        guard store.hostIsRunning() else { return .unavailable(items, WebGrids.sentence(.noHost)) }
        var r = HostRequest(.sessionGrids)
        r.grids = items
        let request = r
        guard let m = try? await blocking({ try HostClient.request(request, store: store, autostart: false) }), m.ok == true,
              let answers = try? (m.result ?? .null).decode([SessionGridAnswer].self), answers.count == items.count else {
            return .unavailable(items, WebGrids.hostNotAsked)
        }
        return WebGrids(answers)
    }

    public func setAccessGitHubKey(_ k: WebAccessGitHubKey) async throws -> AccessReport {
        let store = self.store
        var r = HostRequest(.accessGithubKey)
        if let s = k.secret { r.secret = s } else { r.clearSetting = true }
        let request = r
        let m = try await blocking { try HostClient.request(request, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        return try await access(check: nil)          // the host answers it (it runs now): its keychain says

    }

    public func preparations() async throws -> [WebPreparation] {
        guard store.hostIsRunning() else { return [] }
        return try await query(HostRequest(.prepareStatus)).0.decode(PrepareStatus.self).preparations.map(WebPreparation.init)
    }

    public var storePath: String { store.root.path }
    public func installedVersion() -> String? { installed() }

    /// A blocking host call, off the cooperative pool.
    private func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try work() }) }
        }
    }

    /// One read: through the host when one runs (or one must recover), else from the store.
    func query(_ r: HostRequest) async throws -> (JSONValue, fromHost: Bool) {
        let store = self.store
        if store.hostIsRunning() {
            // 594 W18: never autostart here. A host that is stopping (`doz host stop`, SIGTERM) closes
            // its socket first and holds its lock while it hibernates everything: a client that
            // autostarts in that window starts the NEXT host at once — an open UI polling every 3 s
            // brought every stopped host straight back. Then read the store, as with no host.
            let reply: HostMessage?
            do {
                reply = try await blocking { try HostClient.request(r, store: store, autostart: false) }
            } catch where !store.daemonSockets.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) || !store.hostIsRunning() {
                reply = nil
            }
            if let m = reply {
                if m.ok == true { return (m.result ?? .null, true) }
                throw m.error ?? HostError(.failed, "the daemon gave no reason")
            }
        } else if !store.needsRecovery().isEmpty {
            // A crashed host left a sandbox only a host can recover: start one (the CLI's rule).
            let m = try await blocking { try HostClient.request(r, store: store, autostart: true) }
            if m.ok == true { return (m.result ?? .null, true) }
            throw m.error ?? HostError(.failed, "the daemon gave no reason")
        }
        let core = HostCore(store: store, readOnly: true, version: version)
        await core.load()
        let m = await core.handle(r)
        if m.ok == true { return (m.result ?? .null, false) }
        throw m.error ?? HostError(.failed, "no reason")
    }

    /// Restart host — `doz host restart`: `host stop` (its sandboxes hibernate, sessions kept), then a host of this
    /// UI's own build, started the normal detached way (HostLauncher). 594 W20 offered it only for an OLDER host;
    /// 647 (owner: "a way to start/restart the host") offers it on the status card for any running host. Refused
    /// with no host (Start host starts one); `host stop` on its own stays out of the browser.
    public func chatOn(name: String?) async throws -> JSONValue {
        let store = self.store
        let paths = ChatPaths(store: store)
        guard paths.socketFits else { throw HostError(.invalid, paths.socketTooLong) }
        if let n = name, let why = ChatNames.refusal(n) { throw HostError(.invalid, why) }
        // You are named first (chat still off, nothing starts), so the daemon never names you itself meanwhile.
        if name != nil || (try? ChatDirectory.load(paths))?.human == nil {
            var first = HostRequest(.chatSync)
            first.chat = ChatRequest(name: name ?? ChatNames.defaultHuman())
            let req = first
            let m = try await blocking { try HostClient.request(req, store: store, autostart: true) }
            guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        }
        do { _ = try DozableSettings.load().writing(SettingKey.chatEnabled, .bool(true)) } catch let e as SettingsError {
            throw HostError(.failed, e.message)
        }
        var r = HostRequest(.chatSync)
        r.chat = ChatRequest(retry: true, wait: true)
        let sync = r
        let m = try await blocking { try HostClient.request(sync, store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        let st = try (m.result ?? .null).decode(ChatServerState.self)
        guard st.ready else { throw HostError(.failed, "chat is on, but the chat server is not ready: " + (st.problem ?? st.state) + " (doz chat status)") }
        return m.result ?? .null
    }

    public func restartHost(onEvent: @escaping @Sendable (HostEvent) -> Void) async throws -> JSONValue {
        let store = self.store
        guard store.hostIsRunning(), await hostStatus() != nil else {
            throw HostError(.invalid, "Dozable is not running — Start Dozable starts it")
        }
        // 594 W22: each sandbox's hibernation reaches the operation as it happens (`onEvent`).
        let stopped = try await blocking { try HostClient.request(HostRequest(.hostStop), store: store, autostart: false, onEvent: onEvent) }
        if stopped.ok != true { throw stopped.error ?? HostError(.failed, "the daemon did not stop") }
        let stop = try? (stopped.result ?? .null).decode(HostStopResult.self)
        // It exits once it has hibernated everything; a new host would wait for its lock anyway.
        for _ in 0..<600 where store.hostIsRunning() { try await Task.sleep(for: .milliseconds(100)) }
        let m = try await blocking { try HostClient.request(HostRequest(.ping), store: store, autostart: true) }
        guard m.ok == true else { throw m.error ?? HostError(.failed, "the daemon gave no reason") }
        let host = try? (m.result ?? .null).decode(HostStatus.self)
        return try JSONValue(encoding: WebHostRestart(stop: stop, host: host))
    }

    public func hostAnswers() -> Bool {
        guard let fd = HostClient.connectAny(store) else { return false }
        close(fd)
        return true
    }

    public func hostProbe() -> WebHostProbe? {
        let store = self.store
        if store.hostIsRunning() { return WebHostProbe(running: true) }
        let stale = store.hostPID().map { kill($0, 0) != 0 && errno == ESRCH } ?? false
        let recovering = store.needsRecovery()
        let lost = recovering.filter { name in
            let layout = store.layout(name)
            guard let p = PersistedSandbox.read(from: layout.persistedState) else { return false }
            return !(p.phase == .asleep && p.isRestorable(layout: layout))
        }
        return WebHostProbe(running: false, stalePID: stale, lost: lost, recovering: recovering,
                            exitReason: HostExitReason.read(store.logFile))
    }

    func hostStatus() async -> HostStatus? {
        let store = self.store
        guard store.hostIsRunning() else { return nil }
        return try? await blocking {
            let m = try HostClient.request(HostRequest(.ping), store: store, autostart: false)
            return try m.result?.decode(HostStatus.self)
        }
    }

    public func overview() async throws -> WebOverview {
        // Never the per-sandbox session count: it connects to every session's holder in the guest,
        // and this is polled every 3 s (590 bug 3). Sessions are listed on a sandbox's own page.
        var ls = HostRequest(.ls)
        ls.withSessions = false
        let (v, fromHost) = try await query(ls)
        var rows = try v.decode([SandboxInfo].self).map(WebSandboxRow.init)
        for i in rows.indices {
            // The sandbox's own policy decides (a custom one may or may not reach the API).
            if let p = SandboxConfig.read(store.configFile(rows[i].name))?.spec.network.policy {
                rows[i].accountApplies = Self.reachesAccountAPI(p)
            }
        }
        // 605: a host that is STOPPING (`doz host stop`: its socket closed, its lock still held) is putting
        // its live sandboxes away (hibernating them). Read in-process meanwhile, a record still saying live
        // looks shut down — and a page closes a shut-down sandbox's terminals. Say what is true: busy (the
        // next look, once the host has gone, shows where each ended up).
        if !fromHost, store.hostIsRunning() {
            let stopping = Set(store.needsRecovery())
            for i in rows.indices where stopping.contains(rows[i].name) { rows[i].busy = true }
        }
        let st = fromHost ? await hostStatus() : nil
        var host = WebHost(running: st != nil, version: st?.version, pid: st?.pid, startedAt: st?.startedAt,
                           idleTimeoutMinutes: st?.idleTimeoutMinutes, idleSeconds: st?.idleSeconds,
                           liveSandboxes: st?.liveSandboxes ?? [], connections: st?.connections,
                           // A live record is only "pending recovery" when no host holds it.
                           // (Nor while a stopping host still holds the lock: it is hibernating them.)
                           recoveryPending: fromHost || store.hostIsRunning() ? [] : store.needsRecovery(), store: store.root.path, uiVersion: version)
        // 714: and the doz installed now — a dashboard left running from an older keg says so (and offers its restart).
        host.installedVersion = installed()
        host.versionNote = WebVersionNote.make(ui: version, host: host.running ? host.version : nil, installed: host.installedVersion)
        var o = WebOverview(host: host, sandboxes: rows, source: fromHost ? "host" : "store")
        o.onboarded = OnboardingRecord.read(store) != nil
        // 859: from the daemon's memory (none without one).
        if fromHost { o.attention = try? await query(HostRequest(.attention)).0.decode(AttentionSummary.self) }
        return o
    }

    /// 859: a person looked at `session` of `place` (its tab shown in a focused window): its "your turn" is over.
    public func sessionLooked(place: String, session: String) async throws {
        guard store.hostIsRunning() else { return }                   // nothing to say it to; looking starts no daemon
        var r = HostRequest(.sessionLooked, name: place)
        r.session = session
        _ = try await query(r)
    }

    public func sandbox(_ name: String) async throws -> WebSandboxDetail {
        let (v, fromHost) = try await query(HostRequest(.inspect, name: name))
        let d = try v.decode(SandboxDetail.self)
        var w = WebSandboxDetail(d, attachCommand: attachCommand(name))
        // 605: as in `overview` — a stopping host is putting it away (never "shut down" meanwhile).
        if !fromHost, store.hostIsRunning(), store.needsRecovery().contains(name) { w.info.busy = true }
        w.info.accountApplies = d.policy.map(Self.reachesAccountAPI) ?? false
        return w
    }

    /// Whether a proxied sandbox's policy lets a connection reach Anthropic's API — only then does
    /// its account matter (590: lab/bake sandboxes showed the store's `mac` account, which is noise).
    static func reachesAccountAPI(_ p: NetworkPolicy) -> Bool {
        CredentialBinding.anthropic.hosts.contains { p.evaluateConnection(host: $0, port: 443).kind != .deny }
    }

    public func sessions(_ name: String) async throws -> [WebSessionRow] {
        try await query(HostRequest(.sessions, name: name)).0.decode([SessionRow].self).map(WebSessionRow.init)
    }

    public func macNeedsYou() async -> [FeedNeedsYou]? { await hostStatus()?.needsYou }

    public func macSessions() async throws -> [WebMacSession] {
        try await query(HostRequest(.sessions, name: MacPlace.name)).0.decode([SessionRow].self).map(WebMacSession.init)
    }

    // MARK: workspaces and Agents / Bots — one read-only HostOp each (WebWorkspaceReads)

    public func workspaces(loose: Bool) async throws -> WorkspaceListing {
        try await query(WebWorkspaceReads.request(for: loose ? .loose : .workspaces)!).0.decode(WorkspaceListing.self)
    }

    public func groups() async throws -> GroupListing {
        try await query(WebWorkspaceReads.request(for: .groups)!).0.decode(GroupListing.self)
    }

    public func group(_ name: String) async throws -> GroupDetail {
        try await query(WebWorkspaceReads.request(for: .group(name))!).0.decode(GroupDetail.self)
    }

    public func workspacePlan(_ w: WorkspaceRequest) async throws -> WorkspacePlan {
        try await query(WebWorkspaceNew.planRequest(w)).0.decode(WorkspacePlan.self)
    }

    public func workerPlan(_ q: WorkerRequest) async throws -> WorkerPlan {
        try await query(WebWorkerAdd.planRequest(q)).0.decode(WorkerPlan.self)
    }

    public func workspaceLifecyclePlan(_ w: WorkspaceRequest) async throws -> WorkspaceLifecyclePlan {
        try await query(WebWorkspaceLifecycle.planRequest(w)).0.decode(WorkspaceLifecyclePlan.self)
    }

    public func workspaceSpace(_ w: WorkspaceRequest) async throws -> WorkspaceSpaceFile {
        try await query(WebSpace.request(.workspaceSpace, w)).0.decode(WorkspaceSpaceFile.self)
    }

    public func workspaceState(_ w: WorkspaceRequest) async throws -> SpaceState {
        try await query(WebSpace.request(.workspaceState, w)).0.decode(SpaceState.self)
    }

    public func workspaceDoc(_ w: WorkspaceRequest) async throws -> WorkspaceDocumentAnswer {
        try await query(WebSpace.request(.workspaceDoc, w)).0.decode(WorkspaceDocumentAnswer.self)
    }

    public func workspaceRunFrames(_ w: WorkspaceRequest) async throws -> SpaceRunDetail {
        try await query(WebSpace.request(.workspaceRunFrames, w)).0.decode(SpaceRunDetail.self)
    }

    public func spacePlan(workspace: String, text: String) async throws -> SpacePlan {
        guard let planner = spacePlanner else { throw HostError(.notImplemented, "the space view's plan") }
        return try await planner(storePath, workspace, text) { [self] r in try await self.query(r).0 }
    }

    public func workspaceRuns(_ w: WorkspaceRequest) async throws -> WorkspaceRunsListing {
        try await query(WebRuns.request(.workspaceRuns, w)).0.decode(WorkspaceRunsListing.self)
    }

    public func workspaceRunChat(_ w: WorkspaceRequest) async throws -> WorkspaceRunChat {
        try await query(WebRuns.request(.workspaceRunChat, w)).0.decode(WorkspaceRunChat.self)
    }

    public func chatRoomPlan(_ q: ChatRoomRequest) async throws -> ChatRoomPlan {
        try await query(WebRuns.planRequest(q)).0.decode(ChatRoomPlan.self)
    }

    public func workspaceReach(_ w: WorkspaceRequest) async throws -> WorkspaceReach {
        try await query(WebWorkspaceViews.request(.workspaceReach, w)).0.decode(WorkspaceReach.self)
    }

    public func workspaceFolders(_ w: WorkspaceRequest) async throws -> WorkspaceFolders {
        try await query(WebWorkspaceViews.request(.workspaceFolders, w)).0.decode(WorkspaceFolders.self)
    }

    public func workspaceActivity(_ w: WorkspaceRequest) async throws -> WorkspaceLogPage {
        let v = try await query(WebWorkspaceViews.request(.workspaceLog, w)).0
        if let page = try? v.decode(WorkspaceLogPage.self) { return page }
        // An older daemon ignores the page and answers every entry: its newest page, with nothing before it offered.
        let all = try v.decode([WorkspaceLogEntry].self)
        return WorkspaceLogPage(entries: Array(all.suffix(w.limit ?? WorkspaceLogPage.defaultLimit).reversed()), first: nil, more: false)
    }

    public func workspace(_ name: String) async throws -> WorkspaceDetail {
        try await query(WebWorkspaceReads.request(for: .workspace(name))!).0.decode(WorkspaceDetail.self)
    }

    public func workspaceBrief(_ name: String) async throws -> WorkspaceDetail {
        try await query(WebWorkspaceReads.request(for: .workspaceBrief(name))!).0.decode(WorkspaceDetail.self)
    }

    public func workspaceLog(_ name: String, since: Date?) async throws -> [WorkspaceLogEntry] {
        try await query(WebWorkspaceReads.request(for: .workspaceLog(name, since))!).0.decode([WorkspaceLogEntry].self)
    }

    public func bots() async throws -> BotListing {
        try await query(WebWorkspaceReads.request(for: .bots)!).0.decode(BotListing.self)
    }

    public func retiredBots() async throws -> BotListing {
        try await query(WebWorkspaceReads.request(for: .botsRetired)!).0.decode(BotListing.self)
    }

    public func bot(_ name: String) async throws -> BotDetail {
        try await query(WebWorkspaceReads.request(for: .bot(name))!).0.decode(BotDetail.self)
    }

    public func macs() async throws -> MacListing {
        try await query(WebMacReads.request(for: .macs)!).0.decode(MacListing.self)
    }

    // MARK: 683 M5 — a fenced session's network, conversations, quarantine; the wizard's plan

    private func macRequest(_ op: HostOp, _ session: String) -> HostRequest {
        var r = HostRequest(op, name: MacPlace.name)
        r.session = session
        return r
    }

    public func macFiles(_ session: String, path: String?) async throws -> WebFileList {
        var r = macRequest(.filesList, session)
        r.filePath = path
        return WebFileList(try await query(r).0.decode(FileList.self))
    }

    public func macNetwork(_ session: String) async throws -> WebMacNetwork {
        let perms = try await query(macRequest(.netPermissions, session)).0.decode(PermissionReport.self)
        let policy = try? await query(macRequest(.netPolicy, session)).0.decode(NetworkPolicy.self)
        let live = store.hostIsRunning()
        let recs = live ? ((try? await query(macRequest(.netLog, session)).0.decode([ConnectionRecord].self)) ?? []) : []
        var dr = macRequest(.netLog, session)
        dr.denials = true
        let fence = live ? try? await query(dr).0.decode(FenceDenials.self) : nil
        let net = WebNetwork(name: "@mac \(session)", proxied: true, mode: "fenced", policy: policy.map(WebPolicy.init),
                             log: recs.suffix(logLimit).map(WebConnection.init), logTotal: recs.count,
                             denied: recs.filter { $0.verdict == .denied }.count, logAvailable: live,
                             note: live ? nil : "the connection log lives in the daemon, from its start — no daemon is running",
                             permissions: WebPermissions(perms))
        return WebMacNetwork(session: session, network: net, denialLog: fence?.denialLog ?? "off",
                             denials: (fence?.denials ?? []).suffix(256).map(WebFenceDenial.init),
                             commands: ["doz net show @mac --session \(session)", "doz net allow @mac --session \(session) PERMISSION",
                                        "doz net deny @mac --session \(session) PERMISSION", "doz net log @mac --session \(session)"])
    }

    public func macTranscripts(_ session: String) async throws -> WebMacTranscripts {
        WebMacTranscripts(try await query(macRequest(.sessionTranscripts, session)).0.decode(MacTranscripts.Listing.self))
    }

    public func macTranscript(_ session: String, endedAt: String, name: String) async throws -> Data {
        let l = try await query(macRequest(.sessionTranscripts, session)).0.decode(MacTranscripts.Listing.self)
        // Only a file the listing names, in its archive folder — read with no link followed, ≤ 64 MiB.
        guard let item = l.items.first(where: { $0.endedAt == endedAt && $0.name == name }),
              item.path.hasSuffix("/transcripts/\(session)/\(endedAt)/\(name)") else {
            throw HostError(.notFound, "no archived conversation \(name) of \(session) (doz sessions @mac --transcripts \(session))")
        }
        return try await blocking { try MacFenceHostFS.readRegular(item.path, maximum: 64 << 20) }
    }

    public func macQuarantine(_ session: String) async throws -> WebMacQuarantine {
        WebMacQuarantine(try await query(macRequest(.sessionQuarantine, session)).0.decode(SessionQuarantine.self))
    }

    public func macSessionPlan(_ r: WebMacPlanRequest) async throws -> WebMacPlan {
        var p = WebMacPlan.make(r, settings: .load(), home: MacSessions.plannedHome(), shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
                                executable: executable, store: store, defaultStore: DozableStore.resolve(nil, environment: [:]))
        guard r.open else { return p }
        guard p.openable else { throw HostError(.invalid, "Open in Terminal is not offered for this one: \(p.copyOnly ?? "copy the command") (nothing was opened)") }
        let launch = terminalLauncher, command = p.terminalCommand
        try await blocking { try launch(command) }
        p.opened = "Terminal opened — the session starts there; it shows here once it runs"
        return p
    }

    public func network(_ name: String) async throws -> WebNetwork {
        let info = try await query(HostRequest(.inspect, name: name)).0.decode(SandboxDetail.self)
        let proxied = info.policy != nil
        guard proxied else {
            return WebNetwork(name: name, proxied: false, mode: info.info.network, policy: nil, log: [], logTotal: 0, denied: 0,
                              logAvailable: false, note: "not proxied (network \(info.info.network)) — it has no policy or connection log")
        }
        // 597: what the agent can do (and, with a host, what it was refused lately).
        let perms = (try? await query(HostRequest(.netPermissions, name: name)).0.decode(PermissionReport.self)).map(WebPermissions.init)
        let macPort = info.info.localModelPort, macHost = macPort == nil ? nil : MacModelServer.hostName      // 660
        guard store.hostIsRunning() else {
            return WebNetwork(name: name, proxied: true, mode: info.info.network, policy: info.policy.map(WebPolicy.init), log: [], logTotal: 0,
                              denied: 0, logAvailable: false, note: "the connection log lives in the daemon, from its start — no daemon is running",
                              permissions: perms, macPort: macPort, macHost: macHost)
        }
        let recs = try await query(HostRequest(.netLog, name: name)).0.decode([ConnectionRecord].self)
        return WebNetwork(name: name, proxied: true, mode: info.info.network, policy: info.policy.map(WebPolicy.init),
                          log: recs.suffix(logLimit).map(WebConnection.init), logTotal: recs.count,
                          denied: recs.filter { $0.verdict == .denied }.count, logAvailable: true, note: nil, permissions: perms,
                          macPort: macPort, macHost: macHost)
    }

    public func images() async throws -> [WebImage] {
        try await query(HostRequest(.imageList)).0.decode([ImageRow].self).map(WebImage.init)
    }

    public func imageTree() async throws -> WebImageTree {
        WebImageTree(try await query(HostRequest(.imageTree)).0.decode(ImageTree.self))
    }

    public func accounts() async throws -> WebAccounts {
        let rows = try await query(HostRequest(.accountList)).0.decode([AccountRow].self)
        let file = AccountStore(store: store, settings: .load()).load()
        return WebAccounts(accounts: rows.map(WebAccount.init), defaultAccount: file.defaultAccount, keepalive: file.keepalive,
                           openaiDefault: rows.first { $0.isDefault && AccountKind(rawValue: $0.kind)?.provider == "openai" }?.name,
                           providerDefaults: file.providerDefaults ?? [:])
    }

    public func metrics(_ q: WebMetricsQuery) async throws -> WebMetrics {
        let url = store.metrics
        guard FileManager.default.fileExists(atPath: url.path) else {
            return WebMetrics(available: false, runs: 0, rows: 0, sessions: 0, networkMinutes: 0, summary: [])
        }
        return try await blocking {
            let m = try MetricsStore(url: url)
            let c = m.counts()
            return WebMetrics(available: true, runs: c.runs, rows: c.events, sessions: c.sessions, networkMinutes: c.networkMinutes,
                              summary: m.summary(q.filter).map(WebMetricsRow.init))
        }
    }

    public func metricsCSV(_ q: WebMetricsQuery) async throws -> Data {
        let url = store.metrics
        guard FileManager.default.fileExists(atPath: url.path) else { return Data(MetricsStore.csv([]).utf8) }
        return try await blocking {
            let events = try MetricsStore(url: url).events(q.filter).map(WebCSV.defuse)
            return Data(MetricsStore.csv(events).utf8)
        }
    }

    // MARK: phase 2 — actions

    public func perform(_ r: HostRequest, onEvent: @escaping @Sendable (HostEvent) -> Void) async throws -> JSONValue {
        // 644: the Files panel's changes never start a host — a shared workspace is changed on the Mac (through the host
        // when one runs, else in this process); an isolated one needs a running sandbox, so a host runs already.
        if [.filesMkdir, .filesNew, .filesMove, .filesRm].contains(r.op) { return try await query(r).0 }
        let store = self.store
        let m = try await blocking { try HostClient.request(r, store: store, autostart: true, onEvent: onEvent) }
        if m.ok == true { return m.result ?? .null }
        throw m.error ?? HostError(.failed, "the daemon gave no reason")
    }

    public func policyPreview(_ name: String, _ edit: WebPolicyEdit) async throws -> WebPolicyPreview {
        let d = try await query(HostRequest(.inspect, name: name)).0.decode(SandboxDetail.self)
        guard let live = d.policy else { throw HostError(.invalid, "\(name) is not proxied (network \(d.info.network)) — it has no policy") }
        // `before` without the strict sign-in block, like `after`: the host re-derives that block.
        let base = d.info.base.flatMap { BaseCatalogue.base($0) != nil ? $0 : nil }
        let agent = ImageChoice.parse(d.info.image)?.agent        // 599i: Codex keeps "Talk to OpenAI"
        let before = try HostCore.editedPolicy(live, HostRequest(.netPolicy, name: name), base: base, agent: agent)
        return WebPolicyPreview(before: before, after: try HostCore.editedPolicy(live, edit.request(name), base: base, agent: agent))
    }

    public func openTerminal(_ name: String, session: String?) async throws -> String {
        // The sandbox must exist (a clear 404 rather than a Terminal tab that says so).
        _ = try await query(HostRequest(.inspect, name: name))
        let command = TerminalHandoff.command(executable: executable, store: store, sandbox: name, session: session)
        let launch = terminalLauncher
        try await blocking { try launch(command) }
        return "Terminal opened: \(session.map { "\(name) \($0)" } ?? name)"
    }

    public func attachTerminal(_ name: String, session: String?, size: TermSize) async throws -> any WebTerminalAttachment {
        let store = self.store
        return try await blocking { try HostTerminalAttachment.open(store: store, sandbox: name, session: session, size: size) }
    }

    /// `doz doctor`'s checks, at most every 30 s (it runs `claude --version` and reads the keychain's
    /// attributes; it never prints a secret, and neither does this).
    public func doctor() async throws -> [WebDoctorCheck] {
        if let (t, c) = lock.withLock({ doctorCache }), Date().timeIntervalSince(t) < 30 { return c }
        let run = doctorChecks
        let checks = try await blocking { run() }
        lock.withLock { doctorCache = (Date(), checks) }
        return checks
    }

    public func hostEvents() -> AsyncStream<HostEvent>? {
        guard store.hostIsRunning(), let client = try? HostClient.connect(store: store, autostart: false) else { return nil }
        var request = HostRequest(.events)
        request.sessionStatus = true                     // 612: the agents' status changes (the page's chips and notices)
        do { try client.send(request) } catch { return nil }
        let (stream, cont) = AsyncStream<HostEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let fd = client.fd
        cont.onTermination = { _ in Darwin.shutdown(fd, SHUT_RDWR) }
        Thread.detachNewThread {
            while let m = try? client.next() {
                if m.ok == false { break }
                if let e = m.event { cont.yield(e) }
            }
            cont.finish()
            _ = client                                   // closed (deinit) once the reader is done
        }
        return stream
    }

    /// 591: `console NAME --follow` — the boot console's lines as they are written (the CLI's
    /// `doz console --follow`). Nil when no host runs. Ends when the stream is cancelled.
    public func bootConsole(_ name: String) -> AsyncStream<String>? {
        guard store.hostIsRunning(), let client = try? HostClient.connect(store: store, autostart: false) else { return nil }
        var r = HostRequest(.console, name: name)
        r.follow = true
        do { try client.send(r) } catch { return nil }
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(4096))
        let fd = client.fd
        cont.onTermination = { _ in Darwin.shutdown(fd, SHUT_RDWR) }
        Thread.detachNewThread {
            while let m = try? client.next() {
                if m.ok == false { break }
                if let e = m.event, e.kind == .console { cont.yield(e.text ?? "") }
            }
            cont.finish()
            _ = client
        }
        return stream
    }

    // MARK: 593 §9 — session memory

    public func sessionScreen(_ name: String, session: String) async throws -> WebSavedScreen {
        var r = HostRequest(.sessionScreen, name: name)
        r.session = session
        return WebSavedScreen(try await query(r).0.decode(SessionScreen.self))
    }

    public func terminalLayout(_ name: String) async throws -> WebTerminalLayout? {
        try await query(HostRequest(.terminalLayout, name: name)).0.decode(TerminalLayout?.self).map(WebTerminalLayout.init)
    }

    public func setTerminalLayout(_ name: String, _ layout: TerminalLayout) async throws -> WebTerminalLayout? {
        var r = HostRequest(.terminalLayoutSet, name: name)
        r.layout = layout
        return try await query(r).0.decode(TerminalLayout?.self).map(WebTerminalLayout.init)
    }

    public func bootLogs(_ name: String) async throws -> WebBootList {
        var r = HostRequest(.bootLog, name: name)
        r.list = true
        return WebBootList(try await query(r).0.decode(BootLogList.self))
    }

    public func bootLog(_ name: String, number: Int) async throws -> WebBootLog {
        var r = HostRequest(.bootLog, name: name)
        r.boot = number
        return WebBootLog(try await query(r).0.decode(BootLogRecord.self))
    }

    public func buildLog(_ name: String) async throws -> WebBuildLog {
        WebBuildLog(try await query(HostRequest(.buildLog, name: name)).0.decode(BuildLog.self))
    }

    // MARK: 643 — the file watcher

    public func files(_ name: String, path: String?) async throws -> WebFileList {
        var r = HostRequest(.filesList, name: name)
        r.filePath = path
        return WebFileList(try await query(r).0.decode(FileList.self))
    }

    /// The share is resolved from the store (its record and the settings) and watched by THIS process's hub — one
    /// FSEventStream per sandbox for every open stream; no host is asked, started or kept.
    public func watchFiles(_ name: String, folders: [String]) async throws -> WebFileWatch {
        let store = self.store, hub = fileWatches
        return try await blocking {
            let t = try FileWatchTarget.resolve(store: store, sandbox: name, folders: folders)
            let (stream, cont) = AsyncStream<FileChangeBatch>.makeStream(bufferingPolicy: .bufferingNewest(64))
            let sub = try hub.watch(t) { cont.yield($0) }
            return WebFileWatch(sandbox: name, folders: Array(Set(t.folders.values)).sorted(), batches: stream) {
                sub.cancel()
                cont.finish()
            }
        }
    }

    // MARK: 644 — the file explorer panel

    public func fileTree(_ name: String) async throws -> WebFileTree {
        WebFileTree(try await query(HostRequest(.filesTree, name: name)).0.decode(FileTreeState.self))
    }

    public func setFileTree(_ name: String, _ state: FileTreeState) async throws -> WebFileTree {
        var r = HostRequest(.filesTreeSet, name: name)
        r.fileTree = state
        return WebFileTree(try await query(r).0.decode(FileTreeState.self))
    }

    public func openFile(_ name: String, _ o: WebFileOpen) async throws -> String {
        var r = HostRequest(.filesOpen, name: name)
        r.filePath = o.path
        r.reveal = o.reveal ? true : nil
        r.app = o.app
        let c = try await query(r).0.decode(FileChangeResult.self)
        return c.message ?? "opened \(c.path)"
    }

    public func editors() async throws -> [WebEditor] {
        try await query(HostRequest(.editors)).0.decode([EditorApps.Editor].self).map(WebEditor.init)
    }

    public func openPort(_ name: String, port: Int) async throws -> WebPortOpened {
        var r = HostRequest(.portOpen, name: name)
        r.openPort = port
        return WebPortOpened(try await query(r).0.decode(PortOpened.self))
    }

    /// `doz attach NAME`, with `--store` when this is not the default store (shell-quoted). The UI
    /// shows it to copy; it carries no authority (host.sock is the user's own).
    func attachCommand(_ name: String) -> String {
        let def = DozableStore.resolve(nil, environment: [:])
        guard store != def else { return "doz attach \(name)" }
        return "doz attach \(name) --store \(shellQuote(store.root.path))"
    }
}

/// POSIX single-quoting.
func shellQuote(_ s: String) -> String {
    if !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-+:@".contains($0)) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
