import DozableHost
import DozableKit
import Foundation

/// The CLOSED route table (590). Every route is a case; a path that does not parse to one is a 404
/// before any session is looked at or any host call is made. Identifiers are allowlisted here (a
/// sandbox name is the library's own rule: 1–40 of [a-z0-9-], not starting with `-`), so no
/// request text reaches the host that the host would not accept from the CLI.
///
/// The unsafe routes are the session's own (bootstrap, renew, sign out) and, since phase 2, the
/// typed actions (`WebAction`: a closed enum, each exactly one `HostOp`), the policy preview and
/// Terminal.app. There is deliberately no generic command, exec, file-read, URL-open, proxy or PTY
/// route — and none may be added: a new capability is a new TYPED case. 591's terminal socket is
/// not a PTY route: it ATTACHES to a session the host already holds (the CLI's `attach`), only with
/// a one-use ticket minted by a CSRF-checked POST, and a new session is still the typed
/// `open-session` action.
public enum WebRoute: Equatable, Sendable {
    // static
    case index
    case asset(String)
    /// 591: GET /terminal-frame — the terminal engine's document, loaded only into a sandboxed,
    /// opaque-origin iframe of the page (its own CSP; `frame-ancestors 'self'`).
    case terminalFrame
    /// 605: GET /offline — the page the service worker shows while doz ui is down (no session, no data).
    case offline
    /// 605: GET /sw.js — the service worker (its own CSP; it caches only the offline page and its files).
    case serviceWorker
    /// 745: GET /chat — the chat window's document (the room in the fragment, `/chat#/ROOM`). No session, no data: every
    /// read it makes is a chat route under `/api/v1/chat/`, decided as the Chat page's are.
    case chatPage
    // session
    case sessionBootstrap          // POST   /api/v1/session   (Authorization: Bearer <capability>)
    case sessionInfo               // GET    /api/v1/session
    case sessionRenew              // POST   /api/v1/session/renew
    case sessionEnd                // DELETE /api/v1/session
    // read-only views
    case overview                  // GET /api/v1/overview
    case sandbox(String)           // GET /api/v1/sandboxes/{name}
    case sandboxSessions(String)   // GET /api/v1/sandboxes/{name}/sessions
    case sandboxNetwork(String)    // GET /api/v1/sandboxes/{name}/network
    case sandboxTools(String)      // GET /api/v1/sandboxes/{name}/tools (599h: the tools layer — plan + last apply)
    case images                    // GET /api/v1/images
    case imageTree                 // GET /api/v1/images/tree   (593: the lineage, with sizes)
    case accounts                  // GET /api/v1/accounts
    case metrics(WebMetricsQuery)  // GET /api/v1/metrics?image=&days=&steps=
    case metricsCSV(WebMetricsQuery) // GET /api/v1/metrics.csv?…  (a download)
    case events                    // GET /api/v1/events
    case doctor                    // GET /api/v1/doctor
    case stream                    // GET /api/v1/stream   (server-sent events)
    // phase 2 — actions (every one: exact Origin + X-Doz-CSRF + a JSON body)
    case actions                   // POST /api/v1/actions   ({"action": <closed enum>, …} → one HostOp)
    case operations                // GET  /api/v1/operations (the UI's recent operations)
    // 650 — withdraw operations still QUEUED (CSRF; strict {ids}). Not an action: it sends no host operation.
    case operationsCancel          // POST /api/v1/operations/cancel  ({ids: [id, …]} 1–256)
    case policyPreview(String)     // POST /api/v1/sandboxes/{name}/network/preview (changes nothing)
    case terminal(String)          // POST /api/v1/sandboxes/{name}/terminal (Terminal.app, fixed script)
    // 591 — browser terminals (591.01-DESIGN.md §4): a one-use ticket, then the socket it opens.
    case terminalTicket(String)    // POST /api/v1/sandboxes/{name}/terminal-ticket (CSRF; {mode, session?, cols?, rows?})
    case terminalSocket(String)    // GET  /api/v1/sandboxes/{name}/terminal-socket (WebSocket upgrade + the ticket)
    // 591 settings — doz.toml: the report, and ONE typed change (closed schema, CSRF).
    case settings                  // GET  /api/v1/settings
    case settingsChange            // POST /api/v1/settings  ({key, value} | {key, reset: true})
    // 669 — Settings › Recipes: every recipe's state on this Mac and its settings (read; from the store, never a host).
    case recipes                   // GET  /api/v1/recipes
    // 593 §9 — session memory (WebSessionMemory.swift): a saved screen (read), the terminal layout
    // (read, and ONE typed CSRF-checked change).
    case sessionScreen(String, String)  // GET  /api/v1/sandboxes/{name}/sessions/{session}/screen
    case terminalLayout(String)         // GET  /api/v1/sandboxes/{name}/layout
    case terminalLayoutSet(String)      // POST /api/v1/sandboxes/{name}/layout  ({split, focusedPane, panes})
    /// 859: a session's tab shown in a focused window — its "your turn" is over.
    case sessionLooked                  // POST /api/v1/looked  ({place, session})
    // 593 — the Boot log (WebBootLogs.swift): the kept boots, and one of them rendered (read-only).
    case bootLogs(String)               // GET  /api/v1/sandboxes/{name}/boots
    case bootLog(String, Int)           // GET  /api/v1/sandboxes/{name}/boots/{n}   (1 = the latest; 1–99)
    // 617 — the build log of the sandbox's image (WebBootLogs.swift), rendered (read-only).
    case buildLog(String)               // GET  /api/v1/sandboxes/{name}/build-log
    // 643 — the file watcher (WebFiles.swift): one folder of /workspace (names, kinds, sizes, times — never a file's
    // content), and a server-sent stream of which watched folders changed (a shared workspace, watched on the Mac).
    case files(String, String?)         // GET  /api/v1/sandboxes/{name}/files?path=P          (none: /workspace)
    case filesWatch(String, [String])   // GET  /api/v1/sandboxes/{name}/files/watch?path=P…   (≤ 64; none: /workspace)
    // 644 — the file explorer panel (WebFiles.swift): its open folders, kept by the host (read, and ONE typed CSRF-checked
    // change); and a file of a shared workspace opened on the Mac (mac-screen — never for a doz serve browser). The
    // panel's changes to files are the typed actions files-mkdir | files-new | files-move | files-rm.
    case filesTree(String)              // GET  /api/v1/sandboxes/{name}/files/tree
    case filesTreeSet(String)           // POST /api/v1/sandboxes/{name}/files/tree   ({expanded: [folder, …]})
    case filesOpen(String)              // POST /api/v1/sandboxes/{name}/files/open   ({path, reveal?, app?})
    // 666 — a web port opened on the Mac by the host, signed in when its recipe declares a sign-in command (mac-screen:
    // the Mac's own browser opens; the sign-in link never reaches the page).
    case portOpen(String)               // POST /api/v1/sandboxes/{name}/ports/open   ({port})
    // 646 — the editors files/open's `app` takes on this Mac (read; mac-screen — only the Mac's own browser opens with one).
    case editors                        // GET  /api/v1/editors
    // 648 — the dashboard's tiles painted from their screens (WebGrids.swift): the host's `session-grids` (a read; POST
    // because it carries the pictures asked, with their gens; never starts a host).
    case grids                          // POST /api/v1/grids   ({items: [{sandbox, session, gen}]} ≤ 64)
    // The sessions on THIS Mac (`@mac` — no isolation; WebMac.swift). Their own typed routes, never a sandbox's: the list,
    // a saved screen, and a terminal (the same two steps — a one-use ticket bound to `@mac`, then its socket, which ATTACHES
    // to a session the host holds). No route opens one. WebExposure kind `mac-session`: `serve.mac_sessions` decides for
    // another computer.
    case macSessions                    // GET  /api/v1/mac/sessions
    case macSessionScreen(String)       // GET  /api/v1/mac/sessions/{session}/screen
    case macTerminalTicket              // POST /api/v1/mac/terminal-ticket  ({mode: interactive|watch, session, cols?, rows?, reattach?})
    case macTerminalSocket              // GET  /api/v1/mac/terminal-socket  (WebSocket upgrade + the ticket)
    // 683 M5 — a fenced session's Network tab (its permissions read-only, its log, its fence's refusals), its archived
    // conversations (the list, and one exported: a download of an archived `<uuid>.jsonl` only), what the git guard took
    // out (read); and the New session wizard's plan (CSRF; the Mac's own browser only — `mac-screen`): the command, and
    // with `open: true` Open in Terminal for the plainly fenced shapes. Still no route OPENS a session in the host.
    case macSessionNetwork(String)      // GET  /api/v1/mac/sessions/{session}/network
    case macSessionTranscripts(String)  // GET  /api/v1/mac/sessions/{session}/transcripts
    case macSessionTranscript(String, String, String) // GET /api/v1/mac/sessions/{session}/transcripts/{endedAt}/{uuid}.jsonl
    case macSessionQuarantine(String)   // GET  /api/v1/mac/sessions/{session}/quarantine
    // A session's own folder, one folder at a time (`files-list` for `@mac`, read-only): `path=` relative to the folder
    // its record names (absolute and `..` refused by the daemon). Its query is the sandbox files route's (`WebFilesQuery`).
    case macSessionFiles(String, String?) // GET /api/v1/mac/sessions/{session}/files?path=P   (none: the folder itself)
    // The New workspace wizard's plan: what `workspace-new` would do with the wizard's fields — nothing written (the
    // read-only HostOp `workspace-plan`, CSRF; the Mac's own browser only — `mac-screen`: it shows this Mac's folders and
    // bots). `workspaceCheck` is the folder check below.
    case workspacePlan                  // POST /api/v1/workspace-plan    ({workspace, brief, refs?, folders?, newFolder?, fromProject?, room?, noRoom?, manager?, managerIsolation?, workerIsolation?, network?, adopt?})
    // The Add a worker page's plan: what `worker-add` would do with the page's fields — nothing written (the read-only HostOp
    // `worker-plan`, CSRF; the Mac's own browser only — `mac-screen`). The workspace by its name rule before any call (400).
    case workerPlan                     // POST /api/v1/worker-plan   ({workspace, name?, task?, agent?, isolation?, sandbox?, session?, cpus?, memory?, fromBot?, rooms?, allowTools?})
    // A lifecycle verb's plan: what stop, sleep, wake, finish, reopen, archive, restore or delete would do to each agent — nothing
    // written (the read-only HostOp `workspace-lifecycle-plan`, CSRF; the Mac's own browser only — `mac-screen`). No payload:
    // the workspace is in the body, by its name rule before any call (400).
    case workspaceLifecyclePlan         // POST /api/v1/workspace-lifecycle-plan  ({workspace, verb, removeSandboxes?, keepTemplates?, binFolders?})
    // A workspace's wide views — Can do, Network & secrets, Folders & points, Activity: three reads that carry their question
    // (POST, CSRF), each exactly one read-only HostOp the CLI also sends (`workspace-reach`, `workspace-folders`, `workspace-log`
    // with a page). No payload: the workspace is in the body, by its name rule before any call (400). Exposure `read`.
    case workspaceReach                 // POST /api/v1/workspace-reach     ({workspace, agent?})
    case workspaceFolders               // POST /api/v1/workspace-folders   ({workspace})
    case workspaceActivity              // POST /api/v1/workspace-activity  ({workspace, before?, limit?})
    case workspaceRuns                  // POST /api/v1/workspace-runs      ({workspace})
    case workspaceRunChat               // POST /api/v1/workspace-run-chat  ({workspace, run, room, before?, limit?})
    // A space workspace's file and state — the space view's reads (POST, CSRF, payload-less: the workspace in the body, by its
    // name rule before any call; strictly decoded). `workspace-space` is the record's file (`workspace-space`; another computer
    // only with serve.chat read or write); `-space-plan` plans the page's open text with the existing `workspace-up-plan`
    // (the same exposure); `-state` is `workspace-state` (this Mac's sessions as serve.mac_sessions allows). WebSpace.swift.
    case workspaceSpace                 // POST /api/v1/workspace-space       ({workspace})
    case workspaceSpacePlan             // POST /api/v1/workspace-space-plan  ({workspace, text})
    case workspaceState                 // POST /api/v1/workspace-state       ({workspace})
    case workspaceRunFrames             // POST /api/v1/workspace-run-frames  ({workspace, run}) — a space's run in frames
    // 781: a workspace made with no space file drawn from its document (`workspace-doc`, `doz workspace doc W`), in the
    // renderer's words — the same exposure as `workspace-space`; this Mac's agents as serve.mac_sessions allows. WebSpace.swift.
    case workspaceDoc                   // POST /api/v1/workspace-doc         ({workspace})
    case chatRoomPlan                   // POST /api/v1/chat-room-plan      ({room, verb})
    case macSessionPlan                 // POST /api/v1/mac/session-plan  ({case, program, folder, session?, preset?, account?, github?, agentConfig?, simulator?, keychain?, ports?, open?})
    // 594 — onboarding: the wizard's facts; the settings file + prompt template written only when
    // missing (CSRF, strict {base?, access?, ignoreMode?}); the host's image preparations.
    case onboarding                // GET  /api/v1/onboarding
    case onboardingConfig          // POST /api/v1/onboarding/config
    case preparations              // GET  /api/v1/preparations
    // 594 (owner ruling) — an account from a key or a setup token typed in a masked field. NOT an
    // action: an action is an operation (a title, progress, an outcome on every page); this is one
    // synchronous request whose body alone carries the secret, allowed while ui.allow_secret_entry.
    case accountAdd                // POST /api/v1/accounts  ({name, kind, secret, plan?})
    // 594 (owner ruling: "allow sandbox keys in the browser also") — a sandbox's own Anthropic key,
    // what `doz key set NAME --anthropic` does; same setting, same guarantees as accountAdd.
    case sandboxKey(String)        // POST /api/v1/sandboxes/{name}/key  ({secret})
    // 594 (owner: "an easier way to pick a workspace folder"): a new sandbox's defaults and what a
    // typed folder would do (changes nothing); and the MAC's own folder picker (one at a time; the
    // answer is a path string, nothing else).
    case workspaceCheck            // POST /api/v1/folder/check      ({image?, name?, path?})
    case workspaceChoose           // POST /api/v1/folder/choose    ({start?})
    // 599c — Quick add: what one click would make (changes nothing; POST + CSRF like the check), and
    // the Settings page's Choose… for defaults.projects_dir: the Mac's folder picker, whose answer the
    // SERVER writes — the browser never names the path (the setting stays read-only to `settings`).
    case quickAdd                  // POST /api/v1/quick-add  ({image?, isolated?})
    case projectsDirChoose         // POST /api/v1/settings/projects-dir/choose  ({})
    // 599f — the New Sandbox wizard's project file (WebProject.swift): read (changes nothing), the exact
    // file it would write and its diff (changes nothing), and the write (an existing file only by its digest).
    case projectOpen               // POST /api/v1/project/open     ({folder})
    case projectPreview            // POST /api/v1/project/preview  ({folder, form, explicit})
    case projectWrite              // POST /api/v1/project/write    ({folder, form, explicit, replace?})
    // 595 — Resources: the account of everything Dozable uses (read), and what a deletion WOULD do
    // (changes nothing; POST + CSRF because it carries ids). Deleting is the typed actions
    // `resources-rm` / `resources-clean`; choosing the kernel is `resources-kernel`.
    case resources                 // GET  /api/v1/resources
    case resourcesPreview          // POST /api/v1/resources/preview  ({ids} | {clean: true})
    // 596 — base images (WebBases.swift): the catalogue + Apple's container tool (read); the Mac's
    // file picker for a Dockerfile (one at a time; the answer is a path and its folder).
    case bases                     // GET  /api/v1/bases
    case tryCatalog                // GET  /api/v1/try (617: the Quick try page's list)
    case tryList                   // GET  /api/v1/try/list (617: the same list without the plans — the page draws at once)
    case models(String)            // GET  /api/v1/models/{source} (618: the models a provider or gateway offers — a projection)
    case plan                      // POST /api/v1/plan  ({purpose, name?, agent?, base?, isolated?} — 617)
    case dockerfileChoose          // POST /api/v1/dockerfile/choose  ({start?})
    // 599e — Access: each credential's choice and last confirmation (read, never starts a host); a live
    // check (changes no setting; POST + CSRF: it carries choices to confirm before they are written);
    // the default GitHub key (a secret in the body alone, while ui.allow_secret_entry, like accountAdd).
    case access                    // GET  /api/v1/access
    case accessCheck               // POST /api/v1/access/check  ({items?, choices?: {github?, githubSource?, ssh?}})
    case accessGithubKey           // POST /api/v1/access/github-key  ({secret} | {remove: true})
    // 657 — what a source of dotfiles is at now (the host fetches it on the Mac): New Sandbox's review.
    case dotfilesResolve           // POST /api/v1/dotfiles/resolve  ({} | {source: https URL})
    // 606 — doz serve: this browser and the server (read), the devices and the recent remote activity (read),
    // a new invite (link + code + QR), a device revoked or renamed; and the doctor's probe (no session: a one-use
    // token doz serve issued over serve.sock — answered only by doz serve). In doz ui (the Mac) the device routes
    // are answered through serve.sock.
    // The optional sign-up (the setup wizard's Stay in touch): an email and its interests, handed to the official
    // build's package (`Usage.signup`). Never logged, never echoed; a build from the repository answers 404.
    case signup                    // POST /api/v1/signup  ({email, interests})
    // 647 — the sidebar's status card: look for an update NOW (the feed asked, past the CDN's copy; the answer is what
    // the banner then shows). POST + CSRF: it asks the network and writes the checker's state.
    case updatesCheck              // POST /api/v1/updates/check  ({})
    // 714 — the status panel's Restart dashboard: this doz ui restarts as `doz ui restart` does (same port; the page waits
    // and reloads). POST + CSRF; this Mac's own browser only (WebExposure kind `mac-only`).
    case uiRestart                 // POST /api/v1/ui/restart  ({})
    case serveStatus              // GET  /api/v1/serve
    case serveDevices              // GET  /api/v1/serve/devices
    case serveShare                // POST /api/v1/serve/share  ({})
    case serveRevoke(String)       // POST /api/v1/serve/devices/{id}/revoke  ({})
    case serveRename(String)       // POST /api/v1/serve/devices/{id}/name  ({name})
    case serveProbe                // GET  /api/v1/serve/probe  (X-Doz-Probe: <one-use token>)
    // Chat (WebChat.swift): a CLOSED set under /api/v1/chat/ — each a fixed call on the owner's socket built from checked
    // values; never a generic path. WebExposure kind `chat`: this Mac's own browser only.
    case chat(WebChatRoute)
    // Workspaces and Agents / Bots (WebWorkspaces.swift): reads only, each exactly one read-only HostOp the CLI also sends.
    case workspaces                     // GET  /api/v1/workspaces        (workspace-ls)
    case workspace(String)              // GET  /api/v1/workspaces/{w}    (workspace-show; the name checked before any call — 400)
    case workspaceBrief(String)         // GET  /api/v1/workspaces/{w}/brief  (workspace-show --brief; refused remotely while serve.chat is off)
    case workspaceLog(String, Date?)    // GET  /api/v1/workspaces/{w}/log[?since=EPOCH]  (workspace-log --since)
    case loose                          // GET  /api/v1/loose             (workspace-ls --loose)
    case bots                           // GET  /api/v1/bots              (bot-ls)
    // 792: workspace groups — reads only, each exactly the read-only HostOp `doz group ls` / `doz group show G` sends.
    case groups                         // GET  /api/v1/groups            (group-ls)
    case group(String)                  // GET  /api/v1/groups/{g}        (group-show; the name checked before any call — 400)
    case botsRetired                    // GET  /api/v1/bots?retired=1    (bot-ls --retired)
    case bot(String)                    // GET  /api/v1/bots/{name}       (bot-show --instructions; the name checked before any call — 400)
    // Your Macs (WebMacs.swift): a read only, exactly the read-only HostOp `doz ui macs ls` sends.
    case macs                           // GET  /api/v1/macs              (macs-ls)
    // 782: the workspace templates doz carries (the New workspace wizard's gallery) — each template.json with its drawing in
    // the renderer's words; nothing of this Mac's (WebTemplates).
    case templates                      // GET  /api/v1/templates

    public var isStatic: Bool {
        switch self { case .index, .asset, .terminalFrame, .offline, .serviceWorker, .chatPage: true; default: false }
    }

    /// Parse a request target. Only the metrics routes (three keys) and the file routes (643: `path` only,
    /// `WebFilesQuery`) read a query string, each key by its rule — anything else there is not a route; the
    /// others ignore it. Anything unusual in the
    /// path — percent-encoding, dot segments, a trailing slash, a double slash — is not a route.
    public static func parse(method: WebHTTPMethod, target: String) -> WebRoute? {
        var path = target
        var query: String?
        if let q = path.firstIndex(of: "?") {
            query = String(path[path.index(after: q)...])
            path = String(path[..<q])
        }
        // Chat's attachments: the one path whose last part may carry `%20` (a name with a space) — decoded by its own rule.
        if path.hasPrefix(WebChatRoute.prefix + "files/") {
            return query == nil && !path.contains("//") && path.count <= 256 ? WebChatRoute.parseFile(method: method, path: path).map(WebRoute.chat) : nil
        }
        guard path.hasPrefix("/"), !path.contains("%"), !path.contains("//"), path.count <= 256 else { return nil }
        if path == "/" { return method.isSafe ? .index : nil }
        if path == WebAssets.frameDocument { return method.isSafe ? .terminalFrame : nil }
        if path == WebAssets.offlineDocument { return method.isSafe ? .offline : nil }
        if path == WebAssets.serviceWorker { return method.isSafe ? .serviceWorker : nil }
        if path == WebAssets.chatDocument { return method.isSafe ? .chatPage : nil }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        if parts.count == 2, parts[0] == "assets" { return method.isSafe ? .asset(path) : nil }
        // 607: the page script's modules, one directory per layer — /assets/app/<dom|core|components|views>/<file>.
        // (Served only when the manifest lists the exact path, like every asset.)
        if parts.count == 4, parts[0] == "assets", parts[1] == "app", WebAssets.moduleLayers.contains(parts[2]) {
            return method.isSafe ? .asset(path) : nil
        }
        // 744: a vendored tree — /assets/vendor-<package>-<16 hex>/<file> or /<folder>/<file> (its layout kept; served only
        // when the manifest lists the exact path).
        if parts.count == 3 || parts.count == 4, parts[0] == "assets", WebAssets.isVendorTreeFolder(parts[1]),
           parts.dropFirst(2).allSatisfy(WebAssets.isPlainPart) {
            return method.isSafe ? .asset(path) : nil
        }
        guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { return nil }
        let rest = Array(parts.dropFirst(2))
        if rest.first == "chat" {
            return rest.count >= 2 ? WebChatRoute.parse(method: method, parts: Array(rest.dropFirst()), query: query).map(WebRoute.chat) : nil
        }
        switch (method, rest.count) {
        case (.post, 1) where rest[0] == "session": return .sessionBootstrap
        case (.get, 1) where rest[0] == "session": return .sessionInfo
        case (.delete, 1) where rest[0] == "session": return .sessionEnd
        case (.post, 2) where rest == ["session", "renew"]: return .sessionRenew
        case (.post, 1) where rest[0] == "actions": return .actions
        case (.post, 2) where rest == ["operations", "cancel"]: return .operationsCancel
        case (.post, 1) where rest[0] == "settings": return .settingsChange
        case (.post, 2) where rest == ["onboarding", "config"]: return .onboardingConfig
        case (.post, 1) where rest[0] == "accounts": return .accountAdd
        case (.post, 2) where rest == ["folder", "check"]: return .workspaceCheck
        case (.post, 2) where rest == ["folder", "choose"]: return .workspaceChoose
        case (.post, 1) where rest[0] == "quick-add": return .quickAdd
        case (.post, 1) where rest[0] == "plan": return .plan
        case (.post, 1) where rest[0] == "grids": return .grids
        case (.post, 2) where rest == ["mac", "terminal-ticket"]: return .macTerminalTicket
        case (.post, 2) where rest == ["mac", "session-plan"]: return .macSessionPlan
        case (.post, 1) where rest[0] == "workspace-plan": return .workspacePlan
        case (.post, 1) where rest[0] == "worker-plan": return .workerPlan
        case (.post, 1) where rest[0] == "workspace-lifecycle-plan": return .workspaceLifecyclePlan
        case (.post, 1) where rest[0] == "workspace-reach": return .workspaceReach
        case (.post, 1) where rest[0] == "workspace-folders": return .workspaceFolders
        case (.post, 1) where rest[0] == "workspace-activity": return .workspaceActivity
        case (.post, 1) where rest[0] == "workspace-runs": return .workspaceRuns
        case (.post, 1) where rest[0] == "workspace-run-chat": return .workspaceRunChat
        case (.post, 1) where rest[0] == "workspace-space": return .workspaceSpace
        case (.post, 1) where rest[0] == "workspace-space-plan": return .workspaceSpacePlan
        case (.post, 1) where rest[0] == "workspace-state": return .workspaceState
        case (.post, 1) where rest[0] == "workspace-run-frames": return .workspaceRunFrames
        case (.post, 1) where rest[0] == "workspace-doc": return .workspaceDoc
        case (.post, 1) where rest[0] == "chat-room-plan": return .chatRoomPlan
        case (.post, 2) where rest == ["project", "open"]: return .projectOpen
        case (.post, 2) where rest == ["project", "preview"]: return .projectPreview
        case (.post, 2) where rest == ["project", "write"]: return .projectWrite
        case (.post, 3) where rest == ["settings", "projects-dir", "choose"]: return .projectsDirChoose
        case (.post, 2) where rest == ["resources", "preview"]: return .resourcesPreview
        case (.post, 2) where rest == ["dockerfile", "choose"]: return .dockerfileChoose
        case (.post, 2) where rest == ["access", "check"]: return .accessCheck
        case (.post, 2) where rest == ["access", "github-key"]: return .accessGithubKey
        case (.post, 2) where rest == ["dotfiles", "resolve"]: return .dotfilesResolve
        case (.post, 1) where rest[0] == "signup": return .signup
        case (.post, 2) where rest == ["updates", "check"]: return .updatesCheck
        case (.post, 1) where rest[0] == "looked": return .sessionLooked
        case (.post, 2) where rest == ["ui", "restart"]: return .uiRestart
        case (.post, 2) where rest == ["serve", "share"]: return .serveShare
        case (.post, 4) where rest[0] == "serve" && rest[1] == "devices" && isDeviceID(rest[2]) && rest[3] == "revoke": return .serveRevoke(rest[2])
        case (.post, 4) where rest[0] == "serve" && rest[1] == "devices" && isDeviceID(rest[2]) && rest[3] == "name": return .serveRename(rest[2])
        case (.post, 4) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "network" && rest[3] == "preview":
            return .policyPreview(rest[1])
        case (.post, 3) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "terminal":
            return .terminal(rest[1])
        case (.post, 3) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "terminal-ticket":
            return .terminalTicket(rest[1])
        case (.post, 3) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "key":
            return .sandboxKey(rest[1])
        case (.post, 3) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "layout":
            return .terminalLayoutSet(rest[1])
        case (.post, 4) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "files" && rest[3] == "tree":
            return .filesTreeSet(rest[1])
        case (.post, 4) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "files" && rest[3] == "open":
            return .filesOpen(rest[1])
        case (.post, 4) where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "ports" && rest[3] == "open":
            return .portOpen(rest[1])
        default: break
        }
        guard method == .get else { return nil }
        switch rest.count {
        case 1:
            switch rest[0] {
            case "overview": return .overview
            case "images": return .images
            case "accounts": return .accounts
            case "metrics": return WebMetricsQuery.parse(query).map(WebRoute.metrics)
            case "metrics.csv": return WebMetricsQuery.parse(query).map(WebRoute.metricsCSV)
            case "operations": return .operations
            case "events": return .events
            case "doctor": return .doctor
            case "stream": return .stream
            case "settings": return .settings
            case "recipes": return .recipes
            case "onboarding": return .onboarding
            case "preparations": return .preparations
            case "resources": return .resources
            case "bases": return .bases
            case "try": return .tryCatalog
            case "access": return .access
            case "serve": return .serveStatus
            case "editors": return .editors
            case "workspaces": return .workspaces
            case "groups": return query == nil ? .groups : nil
            case "loose": return .loose
            case "bots":
                // The only query: `retired=1` (the roster's "Show retired"); anything else there is not a route.
                switch query { case nil: return .bots; case "retired=1": return .botsRetired; default: return nil }
            case "macs": return .macs
            case "templates": return .templates
            default: return nil
            }
        case 2 where rest[0] == "bots":
            return query == nil ? .bot(rest[1]) : nil
        case 2 where rest[0] == "workspaces":
            return .workspace(rest[1])
        case 2 where rest[0] == "groups":
            return query == nil ? .group(rest[1]) : nil
        case 3 where rest[0] == "workspaces" && rest[2] == "brief":
            return query == nil ? .workspaceBrief(rest[1]) : nil
        case 3 where rest[0] == "workspaces" && rest[2] == "log":
            guard let query else { return .workspaceLog(rest[1], nil) }
            return WebWorkspaceReads.since(query).map { .workspaceLog(rest[1], $0) }
        case 2 where rest[0] == "models" && ModelSources.ids.contains(rest[1]):
            return .models(rest[1])
        case 2 where rest == ["try", "list"]:
            return .tryList
        case 2 where rest == ["images", "tree"]:
            return .imageTree
        case 2 where rest == ["mac", "sessions"]:
            return .macSessions
        case 2 where rest == ["mac", "terminal-socket"]:
            return .macTerminalSocket
        case 4 where rest[0] == "mac" && rest[1] == "sessions" && isMacSessionName(rest[2]):
            switch rest[3] {
            case "files":
                guard let paths = WebFilesQuery.parse(query, maximum: 1) else { return nil }
                return .macSessionFiles(rest[2], paths.first)
            case "screen": return .macSessionScreen(rest[2])
            case "network": return .macSessionNetwork(rest[2])
            case "transcripts": return .macSessionTranscripts(rest[2])
            case "quarantine": return .macSessionQuarantine(rest[2])
            default: return nil
            }
        case 6 where rest[0] == "mac" && rest[1] == "sessions" && isMacSessionName(rest[2]) && rest[3] == "transcripts"
                     && WebMacTranscripts.isStamp(rest[4]) && MacTranscripts.isTranscriptName(rest[5]):
            return .macSessionTranscript(rest[2], rest[4], rest[5])
        case 2 where rest == ["serve", "devices"]:
            return .serveDevices
        case 2 where rest == ["serve", "probe"]:
            return .serveProbe
        case 2 where rest[0] == "sandboxes" && isSandboxName(rest[1]):
            return .sandbox(rest[1])
        case 3 where rest[0] == "sandboxes" && isSandboxName(rest[1]):
            switch rest[2] {
            case "sessions": return .sandboxSessions(rest[1])
            case "network": return .sandboxNetwork(rest[1])
            case "tools": return .sandboxTools(rest[1])
            case "terminal-socket": return .terminalSocket(rest[1])
            case "layout": return .terminalLayout(rest[1])
            case "boots": return .bootLogs(rest[1])
            case "build-log": return .buildLog(rest[1])
            case "files":
                guard let paths = WebFilesQuery.parse(query, maximum: 1) else { return nil }
                return .files(rest[1], paths.first)
            default: return nil
            }
        case 4 where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "files" && rest[3] == "watch":
            guard let paths = WebFilesQuery.parse(query, maximum: WebFilesQuery.maximumPaths) else { return nil }
            return .filesWatch(rest[1], paths)
        case 4 where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "files" && rest[3] == "tree":
            return .filesTree(rest[1])
        case 4 where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "boots":
            // 1–99, digits only (no sign, no leading zero).
            guard (1...2).contains(rest[3].count), rest[3].first != "0", rest[3].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(rest[3]) else { return nil }
            return .bootLog(rest[1], n)
        case 5 where rest[0] == "sandboxes" && isSandboxName(rest[1]) && rest[2] == "sessions" && isSessionName(rest[3]) && rest[4] == "screen":
            return .sessionScreen(rest[1], rest[3])
        default:
            return nil
        }
    }

    /// The host's session-name rule (`GuestCommand.validateSessionName`): 1–64 of [A-Za-z0-9._-], not
    /// starting with `.` (so never `.` or `..` either).
    public static func isSessionName(_ s: String) -> Bool {
        (1...64).contains(s.count) && s.first != "."
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// A session on this Mac: the session-name rule, at most 32 (`MacPlace.maximumSessionName`).
    public static func isMacSessionName(_ s: String) -> Bool { isSessionName(s) && s.count <= MacPlace.maximumSessionName }

    /// 606: an action's name as the audit log may write it — 1–40 of [a-z-].
    public static func isActionWord(_ s: String) -> Bool {
        (1...40).contains(s.count) && s.allSatisfy { ("a"..."z").contains($0) || $0 == "-" }
    }

    /// 606: a device's id — 6 of [a-z0-9].
    public static func isDeviceID(_ s: String) -> Bool {
        s.count == 6 && s.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// The library's sandbox-name rule (`SandboxSpec.validate`).
    public static func isSandboxName(_ s: String) -> Bool {
        (1...40).contains(s.count) && s.first != "-" && s.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
}
