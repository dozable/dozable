import Foundation
import DozableKit

// The host protocol (585): one Unix socket, `<store>/host.sock` (0600, the store directory is the
// user's own), and on it JSON LINES. A client connects, writes ONE request line, and reads lines:
// zero or more `event` lines (the operation's progress — steps, notes, downloads) and then exactly
// one line with `ok` set — the result, or the error. Then the host closes the connection, except:
//
//   · `attach` — after its `ok` line the connection carries the terminal, raw: the host writes the
//     session's VT bytes (a SNAPSHOT first, then output), the client writes keystrokes and in-band
//     frames `0xFF 'H' cols rows` (HELLO) / `0xFF 'R' cols rows` (RESIZE), sizes big-endian u16 —
//     the SandboxLab attach wire (`ClientWire`). When the session is over the host writes
//     `ClientWire.endedNotice` and closes; any other close means "reattach when it runs again".
//   · `events` and `net-log --follow` — `event` lines until the client hangs up.
//
// `v` is the protocol version. A host answers a request whose `v` it does not speak with
// `error.code = "version"`; fields are only ever added, never repurposed — except at a version
// step, when the host refuses what is older than `minimum` (3: the folder rename).

public enum HostProtocol {
    /// 3 (0.51): what a sandbox or session works on is its FOLDER — `workspace` → `folder`, a request's `workdir` → `cwd`
    /// (in a sandbox) or `folder` (on this Mac). An older daemon would silently drop the new names (a sandbox made
    /// ISOLATED), so each side refuses the other's requests: the old daemon answers `v` 3 with "version", this one `v` < 3.
    public static let version = 3
    /// What an open-session asking for a FENCED session on this Mac carries (2 when fences came; any request now).
    public static let fencedVersion = 3
    /// 790a: what a request that KEEPS a session on this Mac carries (`doz run @mac --keep`, `session-keep`): an older daemon
    /// refuses it ("version") rather than silently not keeping — the pattern `fencedVersion` began. Every other request is
    /// still `version`, so this doz and an older daemon go on talking.
    public static let keepVersion = 4
    /// 791n: `agent-from` / `agent-from-plan` carry it — an older daemon answers "version" rather than doing half a move.
    public static let agentFromVersion = 1
    /// 792: `group-*` requests carry it in their `GroupRequest`.
    public static let groupsVersion = 1
    /// 828: an open-session that `doz hold` marks as its own (`HostRequest.hold`) carries it — an older daemon refuses it
    /// ("version") rather than opening a session it would not mark (the next `doz hold` would then refuse to join it).
    public static let holdVersion = 5
    /// 861: an open-session or restart carrying a terminal's handoff (`HostRequest.terminalHandoff`) carries it — an older
    /// daemon refuses it ("version") rather than start the program without what the terminal handed over; the CLI then
    /// starts it without (and says so). An attach carries the field at its usual version: an older daemon drops it.
    public static let handoffVersion = 6
    /// 928: a session-restart asking for the built-in's own flags (`HostRequest.builtIn`, `doz hold NAME --restart-built-in`)
    /// carries it — an older daemon refuses it ("version") rather than restart the program with the command it had.
    public static let builtInVersion = 7
    /// 942: `sessions-restart-outdated` carries it — an older daemon answers "version" (the CLI says which build runs)
    /// rather than an unknown operation.
    public static let outdatedVersion = 8
    /// The newest request this host answers.
    public static let accepted = 8
    /// The oldest request this host answers (`ping` and `host-stop` excepted: they carry no field that changed, so a doz
    /// of either side can always see and stop the other's daemon).
    public static let minimum = 3

    /// Why this host refuses `r` (nil: it answers it).
    public static func refusal(_ r: HostRequest) -> HostError? {
        if r.op == .ping || r.op == .hostStop { return nil }
        guard r.v > accepted || r.v < minimum else { return nil }
        return HostError(.version, "this daemon speaks protocol \(accepted), the request is \(r.v) — restart it (doz daemon stop)")
    }

    /// The CLI's words for a "version" refusal: which build runs, which one asks, and what to do.
    public static func skewMessage(daemon: String?, this: String) -> String {
        "the running daemon is \(daemon ?? "of another version"), this doz is \(this): doz daemon stop (the next command starts the new one)"
    }
}

/// Every operation the host serves.
public enum HostOp: String, Codable, Sendable, CaseIterable {
    case ping
    case create, start, wake, pause, resume, sleep, hibernate
    case shutdown, reset, rm
    case ls, inspect, sessions
    case openSession = "open-session"
    case attach, exec
    case pointTake = "point-take", pointList = "point-ls", pointRevert = "point-revert", pointFork = "point-fork"
    case pointRm = "point-rm", pointSaveImage = "point-save-image"
    case imageList = "image-ls", imageBake = "image-bake", imageRm = "image-rm"
    case netPolicy = "net-policy", netLog = "net-log"
    /// 597: a sandbox's permissions as a checklist, its preset, its sites and suggestions from the
    /// connections it was refused (`PermissionReport`). Read-only.
    case netPermissions = "net-permissions"
    case keySet = "key-set", keyRm = "key-rm", keyList = "key-ls"
    /// 588: what the proxy does with a credential the guest supplied itself (allow | strict).
    case keyPolicy = "key-policy"
    /// 588: named Anthropic credentials (the Mac login, setup tokens, API keys).
    case accountList = "account-ls", accountAdd = "account-add", accountRemove = "account-rm"
    case accountDefault = "account-default", accountUse = "account-use", accountVerify = "account-verify"
    /// 617: read an account's key from its source again now (the cached value is dropped).
    case accountRefresh = "account-refresh"
    /// 641: edit an account's details in place — `newName` renames it (its keychain item, the defaults and every
    /// sandbox that names it go with it), `plan` changes a setup token's plan. Its key is replaced by `account-add`
    /// with `force`, as before.
    case accountEdit = "account-edit"
    case accountKeepalive = "account-keepalive"
    case events
    case hostStop = "host-stop"
    /// 591: a sandbox's boot console (the kernel + vminitd serial log, `Sandbox.bootLogURL`) —
    /// its lines so far as the result, or, with `follow`, `console` event lines as they are
    /// written, until the client hangs up (a stream, like `events`).
    case console
    /// 593: the image lineage — OCI base → baked image → template (custom image) → sandboxes, with
    /// 587's `DiskAccounting` sizes (`ImageTree`).
    case imageTree = "image-tree"
    /// 593: a template (a custom image, never the state disk) from a sandbox's current disk — any
    /// phase: a live one goes through a temporary restore point — or from one of its restore points.
    case templateCreate = "template-create"
    /// 593: a new sandbox from an existing one's disk (or a restore point), with overrides
    /// (`DuplicateOptions`); the state disk starts fresh unless `copyState`.
    case duplicate
    /// 594 (D3, D4): prepare built-in images in the host — kernel, guest init, base pull, bake — one
    /// preparation per image at a time (a second asker joins it). `images` names them; `follow`
    /// (default true) waits, streaming the progress; none named + follow joins what is running.
    case prepare
    /// 594: the preparations (running and recent), the onboarding record and the images.
    case prepareStatus = "prepare-status"
    /// 594: cancel preparations (`images`, or every running one).
    case prepareCancel = "prepare-cancel"
    /// 594 (D8): `prepare`, and the store's onboarding record once every named image is ready —
    /// written by the host, so a detached `doz onboard` or a closed wizard still completes it.
    case onboard
    /// 594 (D15, D16): a sandbox's environment prompt — rendered (read), or its per-sandbox layer set
    /// (`prompt`, `promptMode`) or cleared (`clearPrompt`).
    case agentPrompt = "agent-prompt"
    /// 593 §9 (S5): a session's last SAVED screen (`SavedScreens`: VT + text + what is known) — read
    /// from the sandbox's directory in any phase; nothing in the guest is asked.
    case sessionScreen = "session-screen"
    /// 593 §9 (S1): a sandbox's terminal layout as the web UI last left it (`TerminalLayout`), and its
    /// change. UI state kept beside `doz.json`; never a VM, never a secret.
    case terminalLayout = "terminal-layout"
    case terminalLayoutSet = "terminal-layout-set"
    /// 593 (owner, 2026-09-30): a sandbox's kept BOOTS (`BootLogs`) — `list`, or boot `boot` (1 = the
    /// latest): its events and kernel console. Read-only; from the sandbox's directory (plus, from the
    /// host, a boot under way).
    case bootLog = "boot-log"
    /// 617: the build log of a sandbox's image (`BuildLogs`: its last preparation in this store — steps and every
    /// step's whole output). Read-only; from the store.
    case buildLog = "build-log"
    /// 595: everything Dozable uses (`ResourceReport`: every byte of the store attributed, memory, CPUs,
    /// traffic, kernels). Read-only; answered in-process when no host runs.
    case resources
    /// 595: delete resources by id (`ids`), or the safe set (`resources-clean`); `dryRun` plans only.
    /// Run with nothing starting, waking or being prepared (serialised with the lifecycle).
    case resourcesRemove = "resources-rm"
    case resourcesClean = "resources-clean"
    /// 595 (R5): which kernel NEW sandboxes boot — `kernel` = a kernel id (`kernel:<version>`) or `pinned`.
    case resourcesKernel = "resources-kernel"
    /// 596 (B3): the recommended bases (`BaseRow`: the catalogue, each tag's digest as resolved, which
    /// agents' images are prepared). Read-only.
    case bases
    /// 596 (B7): Apple's `container` tool as Dozable sees it (`ContainerToolStatus`) — read-only, never
    /// starts anything.
    case builderStatus = "builder-status"
    /// 596 (B7): start Apple's container services (`container system start --enable-kernel-install`)
    /// — sent only because a person asked (the CLI's question, the UI's button).
    case builderStart = "builder-start"
    /// 596 (B7): install Apple's container tool on demand: its signed package (pinned, sha256-checked)
    /// downloaded and opened in macOS Installer — the person approves it there. Never sudo.
    case builderInstall = "builder-install"
    /// 599: a sandbox's own choices of the per-sandbox settings (`DozableSettings.perSandbox`: the clipboard
    /// and browser bridges, tmux, the agent's sudo) — read (no `setting`), set (`setting` + `settingValue`)
    /// or cleared back to the setting (`setting` + `clearSetting`). `doz config set --sandbox NAME`.
    case sandboxSettings = "sandbox-settings"
    /// 599e: the Access step — every credential choice and its last confirmation (`AccessReport`); with
    /// `check`, each (or `items`) is CONFIRMED live first (needs the host: a key it holds, the Mac's gh).
    case access
    /// 599e: the default GitHub key (`github.credentials = key` without a sandbox's own): `secret` sets it
    /// (the login keychain, `doz-github`), `clearSetting` removes it. Never echoed.
    case accessGithubKey = "access-github-key"
    /// 599h: the tools layer of a sandbox — its plan (each tool, why, from where) and the last apply; with
    /// `apply`: apply it again now, shown as steps (the wizard's Retry, `doz tools NAME --apply`).
    case tools
    case toolsApply = "tools-apply"
    /// 599g: a sandbox's workspace rules (`WorkspaceRulesReport`): `.dozignore` / `.dozreadonly` as the Mac
    /// reads them, the mode, the warnings, and — from a host whose sandbox runs — what the guest's view does;
    /// with `paths`, which rule decides each. Read-only (in-process when no host runs: no VM needed).
    case workspaceRules = "workspace-rules"
    /// 608: end a session's program (`session`) — HUP, then TERM, then KILL of its process group
    /// (`SessionEnded`). A running sandbox only: it never wakes one.
    case sessionEnd = "session-end"
    /// Forget ended and gone sessions on this Mac (`@mac` only): `session` or `sessions` named, or every ended one
    /// (`forgetEnded`); `dryRun` says what would be forgotten and kept, in-process with no daemon (`SessionsForgotten`).
    /// Each is carried back first (a fenced session's conversations); never a running session, a workspace's, or one whose
    /// carry-back was refused or skipped files — each kept with why.
    case sessionForget = "session-forget"
    /// 608: end it and open the SAME session again — the program, folder and user it was opened with
    /// (`sessions.json`); an agent's session continues its conversation unless `fresh` (648: each Claude Code session its own; else the default session only)
    /// (`SessionRestarted`). Serialised with open-session.
    case sessionRestart = "session-restart"
    /// 678 B5: type `input` (bytes, ≤ 64 KiB) into a session (`session`) — answered once deckhold acknowledged it
    /// (`SessionSent`). A sleeping or hibernated sandbox is woken unless `wake` is false; one that is off is refused.
    case sessionSend = "session-send"
    /// 678 B5: a session's screen as it is now (`SessionLive`) — while running, `deckhold dump`; otherwise its last
    /// saved screen, said so (`live: false`); `wake` true wakes a sleeping one first. Read-only unless it wakes.
    case sessionLive = "session-live"
    /// Block until a session's program reports one of `until` (OSC 7501 states) — `SessionWaited`; at `timeoutSeconds`
    /// it answers `timedOut`. A running sandbox, or `@mac`; never wakes.
    case sessionWait = "session-wait"
    /// `@mac` only: a fenced session stopped for a git config change — every process of its fence continued again
    /// (`SessionResumed`); refused while a change outside the allowlist is still there.
    case sessionResume = "session-resume"
    /// 865: a session's program continued (SIGCONT to its group) — what a shell's `fg` does after Ctrl-Z, which nothing here
    /// can give (the program's group is orphaned): `doz sessions fg PLACE SESSION`, the attach panel's `z` (`SessionContinued`).
    /// Any place; refused for a fenced session stopped for a git config change (that is `session-resume`'s).
    case sessionFg = "session-fg"
    /// `@mac` only: what the host took out of a fenced session's git configs and kept aside (`SessionQuarantine`).
    /// Read-only.
    case sessionQuarantine = "session-quarantine"
    /// 683, `@mac` only: a fenced session's bridges (open a URL, open files, the clipboard) — read, or changed live
    /// (`macBridges`); `SessionBridges`.
    case sessionBridges = "session-bridges"
    /// 683, `@mac` only: a fenced session's archived conversations (`MacTranscripts.Listing`). Read-only.
    case sessionTranscripts = "session-transcripts"
    /// 790a, `@mac` only: keep a session running (`keep` true: its program is restarted when it dies, never when it is
    /// quiet) or stop keeping it (`keep` false) — `SessionKept`. Carries `HostProtocol.keepVersion`.
    case sessionKeep = "session-keep"
    /// 790b: standing consent for a kept agent with No fence whose command bypasses its permissions to start by itself (the
    /// login start, the keeper after a lost login) — give (`consent`: `ConsentRequest`, the command read from the record),
    /// revoke, list (`ConsentAnswer`). Given only at a terminal on this Mac or in this Mac's own browser.
    case consentGive = "consent-give"
    case consentRevoke = "consent-revoke"
    case consentList = "consent-list"
    /// 790b: the login item's job asks a daemon whose login has ended (`reason` `dead-login`) to hand over: it hibernates its
    /// sandboxes, ends each kept agent's holder as resumable (its conversation kept, never "ended by you"), answers
    /// `HostStopResult` and exits; the job then starts a daemon in the live login, which resumes the kept agents. A daemon
    /// whose login is live refuses it.
    case daemonHandover = "daemon-handover"
    /// 790c (F7): an informational notice of this Mac's Needs you dismissed (`needsYouID`) — `NeedsYouDismissed`. One
    /// that needs you clears only with its cause.
    case needsYouDismiss = "needs-you-dismiss"
    /// 791e: services — a program on this Mac the daemon holds for a workspace or the Mac (`service`: a `ServiceSpec`).
    /// `service-add` records it (and starts it unless `start` false) — `ServiceDone`; `service-ls` lists them (`ServiceList`;
    /// read-only, in-process with no daemon); `service-start`, `-stop` (a person's stop: never a crash), `-pause` (a deploy
    /// window, `forSeconds`), `-rm` (stopped, its tailnet mapping cleared, its record removed) — each `ServiceDone`.
    case serviceAdd = "service-add"
    case serviceList = "service-ls"
    case serviceStart = "service-start"
    case serviceStop = "service-stop"
    case servicePause = "service-pause"
    case serviceRemove = "service-rm"
    /// 791f: schedules — a prompt the daemon types into an agent on a timer, for a workspace or this Mac (`schedule`: a
    /// `ScheduleSpec`). `schedule-add` records it — `ScheduleDone`; `schedule-ls` lists them (`ScheduleList`; read-only,
    /// in-process with no daemon); `schedule-edit` (its prompt, times, quiet hours, zone or agent: used at the next send),
    /// `-pause`, `-resume`, `-rm` and `-run-now` (a send due now: typed when the agent is idle) — each `ScheduleDone`.
    case scheduleAdd = "schedule-add"
    case scheduleList = "schedule-ls"
    case scheduleEdit = "schedule-edit"
    case schedulePause = "schedule-pause"
    case scheduleResume = "schedule-resume"
    case scheduleRemove = "schedule-rm"
    case scheduleRunNow = "schedule-run-now"
    /// 791m: an agent's health (`statusQuery`): a workspace's agents, one of them, or a loose session on this Mac —
    /// `AgentStatusList`. Read-only, in-process with no daemon.
    case agentStatus = "agent-status"
    /// 791m, `@mac` only: the conversations Claude Code keeps for a session's folder (or `folder`), newest first, each with
    /// its first and last lines and its name — `ClaudeConversations.Listing`. Read-only (Claude's files are only read),
    /// in-process with no daemon.
    case sessionFindConversation = "session-find-conversation"
    /// 792, `@mac` only: answer the question Claude Code's screen SHOWS in session `session` — `answer`: `trust` (the folder
    /// trust question), `bypass` (accept bypass permissions) or `continue` (the first-run security notes). Only that
    /// screen's answer, never automatically: an explicit command by you, a trusted agent, or a manager with `agent.health`
    /// over that agent (`SessionAnswered`). Recorded in Done for you.
    case sessionAnswer = "session-answer"
    /// 791m: what agents did as you, newest first (`DoneForYouList`); with `needsYouID`, undo that one — exactly the one
    /// HostOp it names, as you. This Mac only (the dashboard's This Mac; 403 `mac-only` for another computer).
    case doneForYou = "done-for-you"
    /// 617 (616.03 §6 2b): what a create would make (`plan`: a `PlanRequest`) — `CreatePlan`: the command, the project
    /// file, what it can reach, the image's readiness, the problems. Read-only; answered in-process when no host runs.
    case plan
    /// 617 (owner: "fold doz cp into 617", then "doz put and doz get"): copy files and folders out of or into a running
    /// sandbox (`fileCopy`: a `CopyRequest`). Answered with `CopyReady`; then the connection carries `CopyFrame`s — a tar
    /// stream over the guest stream (no new guest→host channel) — and ends with `CopyDone`.
    case copy
    /// 617 (RP-1): a sandbox's web-port forwards — listed, or one added (`portAdd`) or removed (`portRemove`); answered
    /// with `PortsAnswer`. Listeners live in the host, so this always needs it.
    case ports
    /// 666: open a RUNNING sandbox's web port (`openPort`) in this Mac's browser — signed in when its recipe declares a
    /// sign-in command (`ports@1 sign_in`): the host runs it in the sandbox as the session's user and opens the link it
    /// printed at the forward; the link never leaves the host (`PortOpened` carries the plain URL only). A failed
    /// sign-in opens the plain URL and says why. Needs the host (the forwards live there).
    case portOpen = "port-open"
    /// 617 (owner: "try now … a blank modal with a considerable delay"): `plan` for many requests at once
    /// (`planRequests`, ≤ 128) — the store's facts read ONCE (the image list alone costs ~0.6 s), answered with
    /// `[CreatePlan]` in the same order. The Quick try's readiness. Read-only.
    case plans
    /// 618 (owner: "… its also missing the step to choose a model"): the models a source offers (`modelsSource`; none:
    /// every source) — `[ModelList]`. A gateway's public list is read again by the host when it is a day old (or
    /// `modelsRefresh`), never by a sandbox; in-process (no host) the cache only. Read-only.
    case models
    /// 643: one folder of a sandbox's /workspace (`filePath`; nil = /workspace) — `FileList`. A shared workspace is read
    /// ON THE MAC (its rules applied; any phase; never a guest call); an isolated sandbox from the guest, only while it
    /// runs (never woken or started). Read-only: answered in-process when no host runs.
    case filesList = "files-list"
    /// 644: the file explorer panel's changes to /workspace — a new folder, a new empty file, a move (a rename is a move
    /// within its folder; `fileTarget` the destination; never replaces), a delete (`recursive` for a folder with contents).
    /// A SHARED workspace is changed ON THE MAC (any phase; the rules honoured; through the host when one runs, else
    /// in-process — never a host started, never a wake); an isolated one by one exec as the image's user, while it runs.
    case filesMkdir = "files-mkdir", filesNew = "files-new", filesMove = "files-move", filesRm = "files-rm"
    /// 644: open a file of a shared workspace on the Mac (or `reveal` it in the Finder) — the open-files bridge's rules.
    case filesOpen = "files-open"
    /// 646: the editors `files-open`'s `app` takes here — the known ones installed on this Mac, then `bridges.open_apps`
    /// (`[EditorApps.Editor]`). No sandbox; read-only (LaunchServices asked, nothing launched).
    case editors
    /// 644: the panel's open folders (`FileTreeState`), kept beside doz.json — read, and set (`fileTree`; nil clears).
    case filesTree = "files-tree"
    case filesTreeSet = "files-tree-set"
    /// Owner, 2026-10-23 ("add rename"): a SHUT-DOWN (or failed) sandbox (`name`) gets another name (`newName`) in place —
    /// its disks, restore points, workspace, settings, account, policy and kept UI state go with it. Answered with its
    /// `SandboxInfo` under the new name. Changes the store: needs the host, like `rm`.
    case rename
    /// 648: the pictures of running sessions as cells (`grids`: ≤ 64 `SessionGridRequest`s, any sandboxes) —
    /// `[SessionGridAnswer]` in the order asked: `grid`, `unchanged` (the asked gen is current) or `unavailable` (why).
    /// ONLY over the status watchers the host already holds (one GRID frame each — never a new guest exec), RUNNING
    /// sandboxes only (never a wake or a start), and only to a holder that announced GRID. Read-only: in-process (no
    /// host) every item is unavailable — there is no watcher.
    case sessionGrids = "session-grids"
    /// 859: a person looked at `session` of `name` (the dashboard shows its tab in a focused window): its "your turn" is
    /// over (`HostCore.sessionLooked` — memory only). Answered with nothing.
    case sessionLooked = "session-looked"
    /// 859: every session that waits on you, longest first, and how many are your turn (`AttentionSummary`) — all places,
    /// from the daemon's memory. Read-only (in-process: none).
    case attention
    /// 883: `@mac`'s sessions PUSHED — a stream (like `events`): one snapshot, then one event per change, nothing while
    /// nothing changes (`SessionsWatchHub`; each line a `HostMessage` whose `result` is a `SessionWatchEvent`). Read-only;
    /// served by the daemon only (in-process there is nothing to push).
    case sessionsWatch = "sessions-watch"
    /// 942: `@mac` only — every session (or `outdatedRestart.sessions`) whose holder is older than the running doz,
    /// restarted onto it one at a time, each judged idle twice right before (`OutdatedRestart.judge`); never one that is
    /// working or holds unsent input (`SessionsRestartedOutdated`). `dryRun`: the plan only, nothing changed (in-process
    /// too). The run is the daemon's: the caller's disconnect does not stop it; one at a time (`conflict`).
    case sessionsRestartOutdated = "sessions-restart-outdated"
    /// 657: a sandbox's dotfiles (`DotfilesReport`: the source, the pinned commit, the plan, the last apply). Read-only.
    case dotfiles
    /// 657: fetch a dotfiles source on the Mac (`dotfilesSource`; nil: the setting) and say its head — `DotfilesResolved`
    /// (the commit, its subject, what applying it does). Fetches into the store's cache: needs the host.
    case dotfilesResolve = "dotfiles-resolve"
    /// 657: move a sandbox's dotfiles to `dotfilesCommit` (nil: its source's head) and apply them — now when it runs (as
    /// steps), else at its next start or wake.
    case dotfilesUpdate = "dotfiles-update"
    /// The chat server under the daemon (`ChatSupervisor`; `chat`: a `ChatRequest`). `chat-sync`: the settings read now,
    /// the human named once, a stopped server tried again (`retry`), answered with `ChatServerState` once ready (`wait`).
    /// `chat-add` / `chat-remove` / `chat-token`: a participant added, removed, or its token replaced — answered with
    /// `ChatAnswer`, whose token travels this once and is never logged.
    case chatSync = "chat-sync", chatAdd = "chat-add", chatRemove = "chat-remove", chatToken = "chat-token", chatMembers = "chat-members"
    /// `chat-set`: how an existing participant is reached (`chat`: `name`, `deliver`, and `kind`, `entry`, `session`),
    /// its token, rooms and history kept — answered with `ChatSetAnswer`.
    case chatSet = "chat-set"
    /// A webhook bot's entry (`chat`: `entry`, and for set `url` + `authorization`) — set (into the login keychain),
    /// removed, or looked at (`[ChatWebhookInfo]`: never the path, query or header). Only on the daemon's socket; no web
    /// action maps to any `chat-*` op. Nothing of the request is logged.
    case chatWebhookSet = "chat-webhook-set", chatWebhookRemove = "chat-webhook-remove", chatWebhookStatus = "chat-webhook-status"
    /// Another chat server's history brought in from a copy made for import (`chat`: `path`, `addMissing`, `replace`),
    /// only while chat is off — answered with `ChatImportReport`. Only on the daemon's socket.
    case chatImport = "chat-import"
    /// Workspaces (`workspaceRequest`: a `WorkspaceRequest` — the workspace's name never travels in `name`, which is a
    /// sandbox's). `workspace-ls` (`WorkspaceListing`), `-show` (`WorkspaceDetail`) and `-log` (`[WorkspaceLogEntry]`) only
    /// read: answered in-process when no daemon runs. `-new`, `-adopt`, `-release`, `-edit` and `-rename` change the store
    /// and (new, edit) the chat server: the daemon's, one at a time (`HostCore+Workspaces`), answered with `WorkspaceDetail`.
    case workspaceList = "workspace-ls", workspaceShow = "workspace-show", workspaceLog = "workspace-log"
    /// 747: the timeline — its catalogue, a query, the live feed (a stream, like `events`), each source's retention (and a
    /// prune's dry run or a prune), a rebuild of the derived store. The owner's only.
    case timelineCatalog = "timeline-catalog", timelineQuery = "timeline-query", timelineSubscribe = "timeline-subscribe"
    case timelineRetention = "timeline-retention", timelineRebuild = "timeline-rebuild"
    case workspaceNew = "workspace-new", workspaceAdopt = "workspace-adopt", workspaceRelease = "workspace-release"
    case workspaceEdit = "workspace-edit", workspaceRename = "workspace-rename"
    /// The set-up check, then the kick-off (the brief as your first message, once) and the manager started from its bot
    /// (`WorkspaceStarted`); and the manager stopped, its record and conversation kept (`WorkspaceStopped`). The daemon's,
    /// never read-only (`HostCore+WorkspaceManager`).
    case workspaceStart = "workspace-start", workspaceStop = "workspace-stop"
    /// What `workspace-new` would do with the same `WorkspaceRequest`, with nothing written, no room made and no daemon
    /// started (`WorkspacePlan`: everything new would refuse at once, the set-up check's gaps, the lines and the commands).
    /// Only reads: answered in-process when no daemon runs (`doz workspace new … --dry-run`, the New workspace wizard).
    case workspacePlan = "workspace-plan"
    /// What a lifecycle verb would do (`WorkspaceRequest.verb`: stop, sleep, wake, finish, reopen, archive, restore or delete,
    /// and its flags) — `WorkspaceLifecyclePlan`: each agent's row, what is kept and what goes, every refusal, the queue, how
    /// it is confirmed, the commands and its `sha`. Only reads: answered in-process when no daemon runs, never the keychain
    /// (`doz workspace VERB W --dry-run`, the dashboard's dialogs).
    case workspaceLifecyclePlan = "workspace-lifecycle-plan"
    /// The lifecycle verbs (`WorkspaceRequest`: the name, `ifPlan`, the flags; `WorkspaceChanged`): each builds its plan again
    /// first and acts only on that one — a plan changed since the person looked (`ifPlan`) is refused, nothing done. One
    /// gate per workspace for the whole verb; its agents change at most `ui.batch_concurrency` at once. The daemon's, never
    /// read-only (`HostCore+WorkspaceLifecycle`).
    case workspaceSleep = "workspace-sleep", workspaceWake = "workspace-wake", workspaceFinish = "workspace-finish"
    case workspaceReopen = "workspace-reopen", workspaceArchive = "workspace-archive", workspaceRestore = "workspace-restore"
    case workspaceDelete = "workspace-delete"
    /// 765: open a run — a unit of work (`WorkspaceRequest`: the name, `goal`, `source`, `follows`, `noStart`;
    /// `WorkspaceRunOpened`). One at a time: refused (`run-open`) while one is open. The daemon's, never read-only.
    case workspaceRun = "workspace-run"
    /// 766: the work description (`WorkspaceRequest`: the name, `addendum`, `run`, `proposal`, `decision`). `-retro` makes a
    /// proposal from a run (`propose`, `addendum`, `run` — default the last) and posts its Ask in the main room
    /// (`WorkspaceProposal`); `-decide` applies or declines one (`proposal`, `decision`: apply|decline; `proposal-decided`
    /// when it is decided already); `-addendum` adds one directly, with no proposal (`WorkspaceAddendumAdded`);
    /// `-proposals` lists them (`WorkspaceProposals`, read-only). The daemon's, but for `-proposals`.
    case workspaceRetro = "workspace-retro", workspaceDecide = "workspace-decide", workspaceAddendum = "workspace-addendum"
    /// 767: the run journal, journal/1 (`WorkspaceRequest.journal`). `-journal` reads a run's entries (`WorkspaceJournal`;
    /// the open run by default, or any run, archived ones included; with `after` and `kind`, the effective entries of that
    /// kind after a point, across runs — what `doz workspace wait` polls) — read-only, in-process when no daemon runs.
    /// `-journal-add` appends one entry to the open run (the daemon's): `run-closed` / `no-open-run` (3), `invalid-value`
    /// (65), `limited` (8), `not-permitted` (9). `-journal-follow` is a stream (NDJSON lines, `hello` first), served on the
    /// connection like `events`, from the store at the follower's own pace.
    case workspaceJournal = "workspace-journal", workspaceJournalAdd = "workspace-journal-add", workspaceJournalFollow = "workspace-journal-follow"
    case workspaceProposals = "workspace-proposals"
    /// FEEDS: a workspace's feeds (`WorkspaceRequest.feeds`). `-feeds` lists the routes in effect (`WorkspaceFeeds`) or, with
    /// `dryRun`, where one notice would go (`FeedPlan`) — read-only, in-process when no daemon runs. `-feeds-emit` posts a
    /// notice from the `test` feed as Dozable would (`FeedEmitted`) — the daemon's, the owner's only.
    case workspaceFeeds = "workspace-feeds", workspaceFeedsEmit = "workspace-feeds-emit"
    /// What each agent of a workspace can reach and hold (`WorkspaceRequest.agent`: one only) — `WorkspaceReach`: its isolation
    /// and control, folders, network (preset, sites, this Mac's ports, forwarded ports, refusals while a daemon runs), the
    /// secrets it holds BY NAME and its capability rows. Never a value. Only reads: in-process when no daemon runs.
    case workspaceReach = "workspace-reach"
    /// A workspace's folders, what changed in each since its start (a bounded walk — never a program run in an agent's folder)
    /// and each VM agent's restore points — `WorkspaceFolders`. Only reads: in-process when no daemon runs.
    case workspaceFolders = "workspace-folders"
    /// A workspace's runs (`WorkspaceRunsListing`): each run's window, its archive's status, place and size, and the
    /// timesheet's totals. Only reads: in-process when no daemon runs.
    case workspaceRuns = "workspace-runs"
    /// A closed run's archive written again (`WorkspaceRequest.run`) — when it could not be written at its finish
    /// (`WorkspaceChanged`'s `archive` or `archiveProblem`). The daemon's.
    case workspaceRunArchive = "workspace-run-archive"
    /// One room's messages of a closed run, from its archive's files — verified first (`WorkspaceRunChat`; `WorkspaceRequest`:
    /// `run`, `room`, `before`, `limit`), and the run's timesheet. Never a conversation or a screen. Only reads.
    case workspaceRunChat = "workspace-run-chat"
    /// A room's archive or removal looked at first (`chatRoom`: `room`, `verb` archive | rm, `loose`) — `ChatRoomPlan`: its
    /// owner, state, last seq, archive copy and every refusal. Only reads: in-process when no daemon runs (the last seq then
    /// "not known"). Owner-only operations: never a slash command or a protocol message.
    case chatRoomPlan = "chat-room-plan"
    /// The room's whole history archived into the store (swept, verified), then `/archive` as you (`chatRoom`: `ifPlan`).
    case chatRoomArchive = "chat-room-archive"
    /// The room removed for good, after its archived copy is hash-checked (`chatRoom`: `ifPlan`, `confirm` = the name typed,
    /// `loose`); a tombstone is kept. Through the chat server's control channel — it keeps running.
    case chatRoomRm = "chat-room-rm"
    /// `doz chat room close R --loose` / `open R --loose`: a LOOSE room (made and linked by none of your workspaces) closed
    /// to new messages — still readable — or opened again; kept in the room index (`closedAt`) and handed to the chat server
    /// in the closed set, only over the supervised control channel. Owner only (Dozable's own); a workspace's own rooms are
    /// closed by its finish (and a space's by its down) and opened by its reopen (and up).
    case chatRoomClose = "chat-room-close", chatRoomOpen = "chat-room-open"
    /// Agents / Bots (`botRequest`: a `BotRequest` — never a token). `bot-ls` (`BotListing`) and `bot-show` (`BotDetail`)
    /// only read: answered in-process when no daemon runs. `-new`, `-set`, `-retire`, `-adopt` and `-token` change the
    /// store, the chat server's participants and the bots' keychain items: the daemon's, one at a time (`HostCore+Bots`),
    /// answered with `BotChange` — whose `oneTimeToken` (a bot elsewhere's, this once) is never logged.
    case botList = "bot-ls", botShow = "bot-show", botNew = "bot-new", botSet = "bot-set", botRetire = "bot-retire"
    case botAdopt = "bot-adopt", botToken = "bot-token"
    /// 791n — an agent made (or bound) from a conversation a program holds (`agentFrom`: an `AgentFromRequest`, never a
    /// token). `agent-from-plan` (`AgentFromPlan`) and `agent-move-show` (`AgentMove`) only read: answered in-process when no
    /// daemon runs. `agent-from` takes the move (`AgentMoveAccepted`) and runs it in a task of its own — the caller may end;
    /// `agent-move-cancel` stops one still waiting for its holder to be idle. The daemon's (`HostCore+AgentFrom`).
    case agentFromPlan = "agent-from-plan", agentFrom = "agent-from", agentMoveShow = "agent-move-show", agentMoveCancel = "agent-move-cancel"
    /// Workers (`workerRequest`: a `WorkerRequest` — never a token). `worker-ls` (`WorkerListing`) only reads: answered
    /// in-process when no daemon runs. `-add` (`WorkerAdded`) and `-end` (`WorkerEnded`) make and end a worker — its
    /// participant, token and place: the daemon's (`HostCore+Workers`).
    case workerAdd = "worker-add", workerList = "worker-ls", workerEnd = "worker-end"
    /// What `worker-add` would decide with the same `WorkerRequest` — the add's own checks, nothing written, no participant
    /// made, no keychain item read, nothing started (`WorkerPlan`: the decided fields, or the first refusal with its field,
    /// and the command). Only reads: answered in-process when no daemon runs (`doz worker add … --dry-run`, the dashboard's
    /// Add a worker page).
    case workerPlan = "worker-plan"
    /// 776: a lasting identity's kept memory cleared (`doz worker reset W NAME --yes`; `WorkerRequest` with its name;
    /// answered with `WorkerEnded`, `removed` true when there was memory). The daemon's; refused while its session runs.
    case workerReset = "worker-reset"
    /// What `doz workspace up -f FILE` would do (`space`: a `SpaceRequest` — the merged document, its sources' sha256 and
    /// each place's origin; the daemon never plans from the file): the daemon validates the document again (with the backstop:
    /// nothing that starts or owns something from a defaults file), compiles it and plans the steps against the record
    /// and what it knows (`SpacePlan`). Only reads: answered in-process when no daemon runs, `factsKnown` false. Dozable's
    /// own (an agent never sends it).
    case workspaceUpPlan = "workspace-up-plan"
    /// `doz workspace up -f FILE`: the space acted on (`space`: the same `SpaceRequest`, with `ifPlan` — the plan's sha the
    /// person saw — and `confirmed`, the unfenced agents confirmed on a terminal: exactly the plan's confirm set, or
    /// refused). The daemon plans again and runs each step through its own operations (`SpaceActed`). Dozable's own.
    case workspaceUp = "workspace-up"
    /// `doz workspace down W` (`spaceDown`: a `SpaceDownRequest`): `-plan` is what down — and with `purge` what persists
    /// too — would do (`SpaceDownPlan`; read-only, in-process with no daemon); `workspace-down` does it on the plan the
    /// person saw (`ifPlan`), answering `SpaceActed`. Dozable's own.
    case workspaceDownPlan = "workspace-down-plan", workspaceDown = "workspace-down"
    /// What is true about a space workspace beside what its file says (`WorkspaceRequest`: the name; `SpaceState`): one item
    /// per thing the file declares, extras, attention and a sha over the facts — never a chat message's text. Built from the
    /// merged spec `up` recorded, never the file. Only reads: answered in-process when no daemon runs, `factsKnown` false.
    /// Dozable's own.
    case workspaceState = "workspace-state"
    /// 755: a workspace's document (`WorkspaceRequest`: the name; `WorkspaceDocumentAnswer`) — for EVERY workspace: one with
    /// no space file generated from its record (`RecordDocument.generate`), a space-file one from the spec its last up
    /// recorded with the record's extras merged in. Never a secret's value, a grant, a token or the phase. Only reads:
    /// answered in-process when no daemon runs. An agent's needs `workspace.read`.
    case workspaceDoc = "workspace-doc"
    /// A space workspace's file (`WorkspaceRequest`: the name): `-space` reads it (`WorkspaceSpaceFile`: its text, sha256 and
    /// size — read-only, in-process with no daemon); `-space-save` writes `text` over it only when the file is still the one
    /// whose sha256 is `ifMatch` (`WorkspaceSpaceSaved`; changed since → refused, nothing written) and never runs up. The path
    /// is always the record's. Dozable's own.
    case workspaceSpace = "workspace-space", workspaceSpaceSave = "workspace-space-save"
    /// A space's run in frames (`WorkspaceRequest`: the name and `run`; `SpaceRunDetail`): its state as it changed, from the
    /// run's folder while it is open, else from its archive — verified first, its files and what no longer matches; a run
    /// from before frames were kept has one, the last state. Never a message. Only reads: in-process with no daemon.
    /// Dozable's own.
    case workspaceRunFrames = "workspace-run-frames"
    /// Your Macs (`MacBookmarks`): the other Macs' dashboards this store keeps a bookmark of — `MacListing`, read from
    /// `<store>/macs.json`. Read-only: answered in-process when no daemon runs. Adding, removing and checking are the CLI's
    /// own (`doz ui macs`, in-process): no operation writes the list.
    case macsList = "macs-ls"
    /// What agents may do in Dozable (`permissionsRequest`: a `PermissionsRequest`) — never `net-permissions`, which is what a
    /// sandbox's network may reach. `permissions-show` (`PermissionsShown`) and `-why` (`GrantDecision`) only read: answered
    /// in-process when no daemon runs. `-grant`, `-revoke` and `-ceiling` change the grants, a workspace's record or a bot's
    /// ceiling — the owner's, through the daemon (`HostCore+Permissions`), answered with `PermissionsChanged`.
    case permissionsShow = "permissions-show", permissionsWhy = "permissions-why"
    case permissionsGrant = "permissions-grant", permissionsRevoke = "permissions-revoke", permissionsCeiling = "permissions-ceiling"
    /// Asks, as you (`chatAsk`: a `ChatAskRequest`), each ONE fixed call on the chat server's owner's socket
    /// (`HostCore+ChatAsks`): `chat-ask` posts an ask in a room (`ChatAskOutcome`); `chat-decide` decides one, once per
    /// `actionID` (sent as `X-Chat-Id`: a retry is a duplicate, never a second decision); `chat-withdraw` withdraws your
    /// own; `chat-asks` lists the open asks of your rooms (`ChatAsksListing`). A refusal is told in Dozable's words
    /// (`ChatAskRefusal`). The daemon's — and never for an agent: an agent asks and answers with its own token (dozchat).
    case chatAsk = "chat-ask", chatDecide = "chat-decide", chatWithdraw = "chat-withdraw", chatAsks = "chat-asks"
    /// 771: an agent's journal or work-description call, relayed by the chat server (`agentRelay`: an `AgentRelayRequest` —
    /// the participant its own token authenticated, and the route). Accepted ONLY from the daemon's own supervised chat
    /// server (the connection's peer process is checked: `AgentRelayTrust`); the daemon maps the participant to the
    /// workspace identity it is, decides with the same gate as `--as W/AGENT` and answers `AgentRelayAnswer`. Dozable's own:
    /// never for an agent's `--as`, never from a browser.
    case agentRelay = "agent-relay"
    /// 792 — workspace groups, one level on this Mac (`group`: a `GroupRequest`). `group-ls` (`GroupListing`) and `group-show`
    /// (`GroupDetail`) only read: answered in-process when no daemon runs. `-new`, `-add`, `-remove` and `-rm` change the
    /// group's record (`<store>/groups/G/group.json`) and its manager's seats — its membership of each member's main room,
    /// invited and taken out over the owner's socket — never a member: adding or removing one never starts, stops or edits
    /// it. The daemon's (`HostCore+Groups`); Dozable's own (never an agent's token).
    case groupNew = "group-new", groupList = "group-ls", groupShow = "group-show", groupAdd = "group-add", groupRemove = "group-remove"
    case groupDelete = "group-rm"
    /// `group-edit` (`GroupRequest`: `defaultsText` or `clearDefaults`): the group's shared defaults kept beside it as bytes.
    case groupEdit = "group-edit"
    /// `group-start` / `group-stop` (`GroupRequest`: the name): the group manager run as a KEPT session on this Mac (its
    /// agent's isolation; one already running is bound, nothing started) / ended as a person's stop (never a crash) and
    /// unkept until the next start.
    case groupStart = "group-start", groupStop = "group-stop"
    /// 792 (promote): `helper-promote` / `helper-demote` (`GroupRequest`: `workspace`, `agent`, `directs`) — record only:
    /// which helpers an agent directs; nothing restarts. `group-split-plan` (read-only) / `group-split` (`GroupRequest`:
    /// the group, `workspace`, `agent` the lead, `helpers`, `newName`, `ifPlan`): the lead and its helpers moved into a new
    /// member workspace — their records only (the same sessions, conversations and tokens), invited to its room, their
    /// grants moved, an intent file first (`pending.json`), replayed at a daemon's start.
    case helperPromote = "helper-promote", helperDemote = "helper-demote", groupSplitPlan = "group-split-plan", groupSplit = "group-split"

    /// Operations that only read — answered from the store in-process when no host is running.
    public var isReadOnly: Bool {
        switch self {
        case .ping, .ls, .inspect, .pointList, .imageList, .keyList, .accountList, .imageTree, .prepareStatus, .sessionScreen, .sessionLive, .terminalLayout, .bootLog, .buildLog, .resources,
             .bases, .builderStatus, .netPermissions, .workspaceRules, .plan, .plans, .models, .filesList, .filesTree, .editors, .sessionGrids, .attention, .dotfiles,
             .sessionQuarantine, .sessionTranscripts, .workspaceList, .workspaceShow, .workspaceLog, .workspacePlan, .workspaceLifecyclePlan, .workspaceReach, .workspaceFolders, .workspaceRuns, .workspaceRunChat, .chatRoomPlan, .botList, .botShow, .workerList, .workerPlan, .workspaceUpPlan, .workspaceDownPlan, .macsList,
             .workspaceState, .workspaceDoc, .workspaceProposals, .workspaceJournal, .workspaceFeeds, .workspaceSpace, .workspaceRunFrames, .permissionsShow, .permissionsWhy, .timelineCatalog, .timelineQuery, .timelineRetention, .sessionFindConversation, .doneForYou,
             .scheduleList, .agentFromPlan, .agentMoveShow, .groupList, .groupShow, .groupSplitPlan: true
        case .netPolicy: false        // decided per request (a change needs the host)
        default: false
        }
    }

    /// 644: changes made on the Mac (a shared workspace) or UI state — answered in-process when no host runs, like
    /// `terminal-layout-set` (an isolated sandbox's change then answers that it is not running: no host, no VM).
    public var isAnsweredWithoutHost: Bool {
        switch self {
        case .filesMkdir, .filesNew, .filesMove, .filesRm, .filesOpen, .filesTreeSet, .terminalLayoutSet: true
        default: false
        }
    }
}

/// How `create` / `up` describe a new sandbox.
public struct CreateOptions: Codable, Equatable, Sendable {
    /// `lab`, `claude-code`, `pi`, or the name of a custom image (`doz point save-image`).
    public var image: String
    public var cpus: Int?
    public var memoryMiB: UInt64?
    /// A host directory shared at /workspace.
    public var folder: String?
    /// `agent`, `bake`, `locked`, `open` (proxied, with that preset), `nat` or `none`.
    public var network: String?
    /// vmnet subnet for `--network nat` (default: a free one, picked by the library).
    public var subnet: String?
    /// 588: the account a proxied sandbox uses — a name, `none`, or nil (follow the store default).
    public var account: String?
    /// 594 (D16): this sandbox's own layer of the environment prompt, and whether it is appended to
    /// the template (`append`, the default) or replaces it (`replace`).
    public var agentPrompt: String?
    public var agentPromptMode: String?
    /// 594 (D9): the project file this sandbox was made from (`doz up` in a folder with `doz_project.yaml`).
    public var project: String?
    /// 594: asked for explicitly — no workspace ("isolated"); an error together with `folder`.
    public var isolated: Bool?
    /// 594 W23: the agent's passwordless sudo for this sandbox (nil: follow `sandbox.agent_sudo`).
    public var agentSudo: Bool?
    /// 596 (B6): the Dockerfile the image's base is built from (absolute; `image` is then its
    /// `df-<12 hex>[-agent]`). The host registers it; its first start builds it.
    public var dockerfile: String?
    /// 594 W28: rebuild the image first (the user chose it: an out-of-date image is otherwise used as it is).
    public var rebuild: Bool?
    /// 597 (P4): a proxied sandbox's permissions — exactly these ids (the web form's switches), and/or
    /// words on top of the default (`doz create --allow web,site:api.example.com`, `-error-reports`).
    public var permissions: [String]?
    public var allow: [String]?
    /// 599: this sandbox's own values of per-sandbox settings (`DozableSettings.perSandbox` keys only).
    public var settings: [String: TOMLValue]?
    /// `doz create --prepare`: prepare the image the sandbox's first start would wait for, now (started
    /// or joined, its progress on the request's stream) — without booting the sandbox.
    public var prepare: Bool?
    /// 604: sound with the microphone (`--audio`, the same as `settings["sandbox.audio"] = on`). 667: the host
    /// resolves the sandbox's sound (`resolveSound`) and sets this when it has the device (`SandboxSpec.audio`).
    public var audio: Bool?
    /// 617 (D6): custom key accounts to attach (`--key NAME`, repeatable); each host must be allowed.
    public var keys: [String]?
    /// 617 (models@1): the model source a recipe agent uses (`--provider`/`--gateway`: anthropic, openai, xai, google,
    /// openrouter, vercel-ai-gateway) — its account is then a key of that source — and the model (`--model`).
    public var modelSource: String?
    public var model: String?
    /// 660: the port of a model server on this Mac (`--provider local --local-port N`) — the ONE port of this Mac the
    /// sandbox may reach (as `mac.dozable.internal:N`).
    public var localPort: Int?
    /// 691: ports of this Mac it may reach as `host.dozable.internal:PORT` (`--host-port PORT[:tag]`, `host_ports:`).
    /// `allow` may carry `host:PORT` words too; the daemon takes them here.
    public var hostPorts: [HostPort]?
    /// 618: an exact release of the agent (`NAME@VERSION`) for this sandbox only, over its `images.<id>_version` setting —
    /// checked like a pin before anything is made (the registry has it, its integrity, its major: AgentRef).
    public var agentVersion: String?
    /// 657: this sandbox's dotfiles — a git repository's https:// URL, a folder on the Mac, or `none` (nil: the setting
    /// `sandbox.dotfiles`); and the commit the CLI had the person trust (nil: the host takes the branch's head).
    public var dotfiles: String?
    public var dotfilesCommit: String?
    /// 618: what the person typed, resolved (`opencode`, `opencode@1`, `opencode@2.0.28`) — recorded with the release it
    /// made (`SandboxConfig.agentRef`); nil: the image named the agent.
    public var agentRef: String?
    /// 669 (659 §4): which of these values its project file (`doz_project.yaml`) gave — per-sandbox setting keys
    /// (`sandbox.clipboard`, `approvals`) and the when-made ones (`cpus`, `memory_mib`, `network`, `version`) — so the
    /// sandbox records `from: project` for them (`SandboxConfig.settingsFrom`, `recipeSettings`). nil: none.
    public var fromProject: [String]?

    public init(image: String, cpus: Int? = nil, memoryMiB: UInt64? = nil, folder: String? = nil,
                network: String? = nil, subnet: String? = nil, account: String? = nil) {
        self.account = account
        self.image = image
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.folder = folder
        self.network = network
        self.subnet = subnet
    }
}

/// A flat bag of the arguments an operation may take; each op reads the fields it needs. Flat on
/// purpose: a later version adds fields, never nests or renames.
/// 593 `duplicate`: what the new sandbox changes from its source. Everything nil keeps the source's.
public struct DuplicateOptions: Codable, Equatable, Sendable {
    /// A host directory shared at /workspace (594: made when it does not exist).
    public var folder: String?
    /// 594: drop the source's workspace — the duplicate is isolated.
    public var isolated: Bool?
    public var cpus: Int?
    public var memoryMiB: UInt64?
    /// `agent`, `bake`, `locked`, `open`, `nat` or `none` (nil: the source's, a custom policy included).
    public var network: String?
    /// An account name, `none` or `default` (nil: the source's).
    public var account: String?
    /// Clone the source's state disk (the agent's logins and history) too. Default: a fresh one.
    public var copyState: Bool?

    public init(folder: String? = nil, cpus: Int? = nil, memoryMiB: UInt64? = nil, network: String? = nil,
                account: String? = nil, copyState: Bool? = nil) {
        self.folder = folder
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.network = network
        self.account = account
        self.copyState = copyState
    }
}

public struct HostRequest: Codable, Equatable, Sendable {
    public var v: Int
    public var op: HostOp
    /// The sandbox.
    public var name: String?
    public var session: String?
    public var argv: [String]?
    public var create: CreateOptions?
    public var cols: UInt16?
    public var rows: UInt16?
    /// attach / exec / run: wake a paused or sleeping sandbox first (default true).
    public var wake: Bool?
    /// 594 W27: exec / open-session: cold-start an OFF (or failed) sandbox first (default false — an
    /// older client keeps "`doz start` boots it"; this CLI sends true unless --no-start).
    public var start: Bool?
    public var environment: [String: String]?
    public var user: String?
    /// exec / open-session in a sandbox: the directory in the guest to run in (nil: the session's, else the image's).
    public var cwd: String?
    /// open-session on this Mac (`@mac`): the folder the session runs in (nil: the home folder; fenced: required).
    public var folder: String?
    public var timeoutSeconds: Int64?
    /// 678: exec — the deadline itself (seconds since 1970), counted by the client from when its process started. The
    /// host answers at it whatever is under way (`timeoutSeconds` is still sent, the time left, for an older host).
    public var deadline: Double?
    /// 678 B5: session-send — the bytes to type (`SessionInput.bytes`).
    public var input: Data?
    /// session-send — the same bytes as separate writes (text, each key, Enter: `SessionInput.pieces`); joined they are
    /// `input` (an older host uses `input` alone).
    public var inputPieces: [Data]?
    /// session-wait — the states that end the wait (`ProgramStatus.State` words).
    public var until: [String]?
    /// Restore point id or name; image name; new sandbox name (fork); a note.
    public var point: String?
    public var pointName: String?
    public var image: String?
    public var newName: String?
    public var note: String?
    /// net-policy.
    public var preset: String?
    public var allow: [String]?
    public var deny: [String]?
    public var removeHosts: [String]?
    /// 597 (P6): net-policy by permission — ids to switch on / off, or `site:HOST`.
    public var grant: [String]?
    public var revoke: [String]?
    /// net-log.
    public var deniedOnly: Bool?
    /// `net-log @mac --session S`: the fence's own refusals (`FenceDenials`) instead of the proxy's connections.
    public var denials: Bool?
    public var follow: Bool?
    /// key-set / key-rm: the credential binding (`anthropic`), the secret, and where it came from.
    public var binding: String?
    public var secret: String?
    public var source: String?
    /// 588 account-* / key-policy: the account, its kind (`setup-token`, `api-key`, `mac`), plan,
    /// Claude config dir, adopted keychain service; the policy; verify (default true); force; on/off.
    public var account: String?
    public var accountKind: String?
    /// 775: account-default — this Mac's Claude Code login as an account: `none` (the store declines it: no account `mac`,
    /// the default none) or `mac` (adopted again, the default). Additive: an older daemon sets the default alone.
    public var macLogin: String?
    /// 617: a `key` account's provider (`xai`, `google`); `account-default` by provider.
    public var provider: String?
    /// 617 (§7): account-add — where the key is read from (a reference, never a value), its tool variables, its TTL.
    public var secretSource: SecretSource?
    public var sourceEnv: [String: String]?
    public var ttlSeconds: Int?
    /// 617 (D6): account-add — a custom key's binding; account-use — attach (`extra`) or detach (`removeExtra`) it.
    public var custom: CustomKey?
    public var extra: Bool?
    public var removeExtra: Bool?
    /// 617: `plan` — what was chosen.
    public var planRequest: PlanRequest?
    /// 617: `plans` — several at once.
    public var planRequests: [PlanRequest]?
    /// 618: `models` — the source (a provider or gateway id; nil: every source), and read a gateway's list now.
    public var modelsSource: String?
    public var modelsRefresh: Bool?
    /// 617: `copy`'s what and where.
    public var fileCopy: CopyRequest?
    /// 617: `attach` with no session named — open the image's own session when it is not running (`doz attach`).
    public var openDefault: Bool?
    /// 818: `attach` to a session on this Mac — stay connected when its program is not running (the `not-running` notice,
    /// then the next program). `doz attach` on a terminal sends it; `doz run` and an older client do not, and get the end.
    public var stay: Bool?
    /// 823: `attach` as a WATCHER (`doz attach --watch`, the Ctrl-] menu's `w`): read-only — the daemon drops every key and
    /// size this connection sends (its HELLO is 0×0: it never resizes the session), and never opens a session for it. An
    /// older daemon ignores it (the client then also sends no key and no size of its own).
    public var watch: Bool?
    /// 859: `attach` — push this terminal the `attention` notice (`AttentionNotice`: its session's attention and the others
    /// that wait) at once and on each change. Only a client that asks gets it; an older one never does.
    public var attention: Bool?
    /// 859: `attach` — false: this attach is no person looking (a dashboard pane attaches in the background; the page says
    /// when its tab is shown with `session-looked`). nil/true: it counts.
    public var countsAsLook: Bool?
    public var plan: String?
    /// 617 (RP-1) `ports`: a forward to add (kept in the sandbox's record) or a guest port to stop forwarding.
    public var portAdd: PortForwardEntry?
    public var portRemove: Int?
    /// 666 `port-open`: the guest port to open.
    public var openPort: Int?
    public var configDir: String?
    public var keychainService: String?
    public var policy: String?
    public var verify: Bool?
    public var force: Bool?
    public var enabled: Bool?
    /// 695 `account-keepalive`: off, on or always (`enabled` is still sent: an older daemon reads on/off from it).
    public var keepaliveMode: String?
    /// 590 `ls`: false leaves out each running sandbox's live-session count (`sessions: nil`). The
    /// count asks every session's holder in the guest (`deckhold ls` connects to each), so a poller
    /// — `doz ui`'s, every 3 s — must not pay it (it grew a guest log by 600 KB in 9 hours).
    /// nil or true: counted, as before.
    public var withSessions: Bool?
    /// 593 `duplicate`: the overrides (the new name is `newName`, a restore point `point`).
    public var duplicate: DuplicateOptions?
    /// 594 `prepare` / `onboard` / `prepare-cancel`: the built-in images; who asked (shown in the
    /// preparation's `requestedBy`).
    public var images: [String]?
    public var requestedBy: String?
    /// 634 `onboard` / `prepare`: the store's ONE base to prepare (a catalogue id) — pulled and flattened once, before
    /// any tool is baked on it; its preparation is named `base:<id>`.
    public var base: String?
    /// 594 `agent-prompt`: the sandbox's own layer (text) and its mode (`append` | `replace`), or clear it.
    public var prompt: String?
    public var promptMode: String?
    public var clearPrompt: Bool?
    /// 594 W23 `agent-prompt`: the sandbox's own choice of the agent's passwordless sudo, or (clear)
    /// follow the setting again. From the next session (and every boot).
    public var agentSudo: Bool?
    public var clearAgentSudo: Bool?
    /// 593 `terminal-layout-set`: the layout (nil clears it).
    public var layout: TerminalLayout?
    /// 593 `boot-log`: which kept boot (1 = the latest), or the list of them.
    public var boot: Int?
    public var list: Bool?
    /// 595 `resources-rm`: the resource ids; `dryRun`: plan only (both resources-rm and -clean);
    /// `resources-kernel`: `kernel`.
    public var ids: [String]?
    public var dryRun: Bool?
    public var kernel: String?
    /// 599 `sandbox-settings`: the setting's key, and its value for this sandbox (or clear it).
    public var setting: String?
    public var settingValue: TOMLValue?
    public var clearSetting: Bool?
    /// 669: `project` when the value is its project file's (`doz up` syncing `doz_project.yaml`); nil: the sandbox's own.
    public var settingFrom: String?
    /// 599e `access`: confirm live (true), and which credentials (`claude`, `github`, `ssh`; nil: all).
    public var check: Bool?
    public var items: [String]?
    /// 599e `access`: the choices to confirm instead of the settings' (`github`, `githubSource`, `ssh`) —
    /// the onboarding confirms before it writes them (its settings file is written only when missing).
    public var accessChoices: [String: String]?
    /// 599g `workspace-rules`: the paths to decide (relative to the workspace, `/workspace/…`, or the Mac
    /// path inside it), and whether to compute the warnings (git ls-files on the Mac; a moment on a big tree).
    public var paths: [String]?
    public var warnings: Bool?
    /// 608 `session-restart`: a new conversation instead of continuing the last one.
    public var fresh: Bool?
    /// 791m `session-restart`: resume THIS Claude conversation (an id `session-find-conversation` listed). Additive.
    public var conversation: String?
    /// 792 `session-answer`: `trust`, `bypass` or `continue`. Additive.
    public var answer: String?
    /// 791m: who is acting, as the CLI knows it (a Claude Code tool shell's marker) — recorded, never trusted to widen
    /// anything: a request with no `actAs` is the owner's whatever this says. Additive.
    public var actor: RequestActor?
    /// `session-forget`: these sessions (with `session`, or alone), or `forgetEnded` every ended or gone one.
    public var sessions: [String]?
    public var forgetEnded: Bool?
    /// `session-forget`: also discard the session's conversations, each only where its sha256 is still the one a closed
    /// run's verified archive holds (`TranscriptDiscard`). Additive.
    public var discardTranscripts: Bool?
    /// `session-end` from the dashboard: end a RUNNING session only — one that is not running is refused, never forgotten
    /// (forgetting is this Mac's own browser's `mac-session-forget`). nil: the CLI's end (a second end forgets).
    public var onlyRunning: Bool?
    /// 612 `events`: include `session-status` events (an older client could not decode them).
    public var sessionStatus: Bool?
    /// 643 `files-list`: the folder (relative to /workspace, or `/workspace/…`; nil: /workspace).
    public var filePath: String?
    /// 644 `files-move`: where to (relative to /workspace, or `/workspace/…`; the new name included).
    public var fileTarget: String?
    /// 644 `files-rm`: a folder with everything in it.
    public var recursive: Bool?
    /// 644 `files-open`: show it selected in the Finder instead of opening it.
    public var reveal: Bool?
    /// 646 `files-open`: open it in this editor (a known editor's id or name, or a `bridges.open_apps` name) instead.
    public var app: String?
    /// 644 `files-tree-set`: the open folders (nil clears them).
    public var fileTree: FileTreeState?
    /// 648 `session-grids`: the pictures asked (≤ 64, any sandboxes).
    public var grids: [SessionGridRequest]?
    /// 657 `dotfiles-resolve`: the source (nil: the setting `sandbox.dotfiles`); `dotfiles-update`: the commit the person
    /// trusted (nil: the head, resolved by the host).
    public var dotfilesSource: String?
    public var dotfilesCommit: String?
    /// open-session on `@mac`: run it FENCED (a Seatbelt profile around the program) with these grants; nil: unfenced.
    /// Such a request carries `HostProtocol.fencedVersion`.
    public var macFence: MacFenceRequest?
    /// 790a: open-session on `@mac`: keep it running (`doz run @mac --keep`); `session-keep`: keep (true) or unkeep (false).
    /// Such a request carries `HostProtocol.keepVersion`.
    public var keep: Bool?
    /// 828: open-session on `@mac` by `doz hold`: mark the new session as hold's (its record's `hold`). Such a request carries
    /// `HostProtocol.holdVersion`.
    public var hold: MacHeld?
    /// 861: open-session / session-restart / attach on `@mac`, unfenced: a terminal's handoff (checked by the daemon; a
    /// fenced session never takes one). On open and restart the request carries `HostProtocol.handoffVersion`.
    public var terminalHandoff: TerminalHandoff?
    /// 928: session-restart on `@mac` by `doz hold NAME --restart-built-in`: restart a session `doz hold` made with the
    /// built-in's own flags added to its command (`VendorAgent.builtInUpgrade`). Such a request carries
    /// `HostProtocol.builtInVersion`.
    public var builtIn: Bool?
    /// 942: `sessions-restart-outdated`'s sessions and dry run. Such a request carries `HostProtocol.outdatedVersion`.
    public var outdatedRestart: OutdatedRestartRequest?
    /// 790b: `consent-give` / `consent-revoke` / `consent-list`'s subject and where it was given.
    public var consent: ConsentRequest?
    /// 790b: `daemon-handover`'s reason (`dead-login`).
    public var handoverReason: String?
    /// 790c (F7): `needs-you-dismiss`'s notice id.
    public var needsYouID: String?
    /// 791e: the service of a `service-*` request.
    public var service: ServiceSpec?
    /// 791f: the schedule of a `schedule-*` request.
    public var schedule: ScheduleSpec?
    /// 791m: `agent-status`'s question.
    public var statusQuery: AgentStatusQuery?
    /// 691: `doz run NAME --host-port PORT[:tag]` for a sandbox — ports of this Mac added to it (kept in its record).
    public var hostPorts: [HostPort]?
    /// 692: `doz create` / `doz run NAME` / `doz run @mac` (fenced) `--secret …` — each secret's record, its value (sent ONCE,
    /// never logged or stored) and the real path of its file.
    public var secrets: [LaunchSecretGrant]?
    /// 683 `session-bridges`: the switches to change (each nil: as it is).
    /// The chat server's commands (`chat-*`). Its `token` (`--from-stdin`) is never logged.
    public var chat: ChatRequest?
    public var macBridges: MacFenceRequest?
    /// The `workspace-*` operations' arguments.
    public var workspaceRequest: WorkspaceRequest?
    /// The `bot-*` operations' arguments.
    public var botRequest: BotRequest?
    /// 791n: the `agent-from*` and `agent-move-*` operations' arguments. Additive.
    public var agentFrom: AgentFromRequest?
    /// 792: the `group-*` operations' arguments. Additive.
    public var group: GroupRequest?
    /// The `worker-*` operations' arguments.
    public var workerRequest: WorkerRequest?
    /// `chat-room-plan`, `chat-room-archive`, `chat-room-rm`: the room and how it is confirmed.
    public var chatRoom: ChatRoomRequest?
    /// The `permissions-*` operations' arguments.
    public var permissionsRequest: PermissionsRequest?
    /// `workspace-up-plan`: the merged space (strictly decoded, at most 256 KiB).
    public var space: SpaceRequest?
    /// 747: a timeline request (`TimelineRequest`, strictly decoded by the daemon; at most 256 KiB).
    public var timeline: JSONValue?
    /// `workspace-down-plan`, `workspace-down`: the workspace and `purge`. Additive.
    public var spaceDown: SpaceDownRequest?
    /// `W/AGENT`: this request is made as that agent of workspace W would make it — it NARROWS the owner's request to the
    /// agent's permissions (`PermissionGate`), never widens anything. Only on the owner's socket (the hidden `--as W/AGENT`, a
    /// preview and test path); a request without it is the owner's, and the owner is never gated. Additive.
    public var actAs: String?
    /// The `chat-ask`, `chat-decide`, `chat-withdraw` and `chat-asks` operations' arguments. Additive.
    public var chatAsk: ChatAskRequest?
    /// `--request-id ID` on `workspace-new`, `worker-add`, `workspace-adopt` and `permissions-grant`: a retry with the same id
    /// and arguments is answered with the first answer (`replayed: true`) and does nothing again (`RequestReplay`). Additive:
    /// an older daemon ignores it.
    public var requestID: String?
    /// 771 `agent-relay`: the chat server's relay of an agent's call. Additive.
    public var agentRelay: AgentRelayRequest?
    /// 934 `ping`: answer with a look at the daemon's login made now, not the last one (at most 30 s old) — the login
    /// item's check of a surviving daemon and doctor send it. Additive: an older daemon ignores it (it always looks).
    public var freshLogin: Bool?
    /// 934 `ping`: a brief answer is enough (`HostStatus.brief`) — the build, pid, store, program and keychain, answered at
    /// once without gathering anything; the per-command notes ask this way. Additive: an older daemon ignores it and sends
    /// the full status.
    public var brief: Bool?

    public init(_ op: HostOp, name: String? = nil) {
        v = HostProtocol.version
        self.op = op
        self.name = name
    }

    /// 934: the ping the per-command notes send (`brief`): the daemon's build, pid, store, program and keychain, at once.
    public static var briefPing: HostRequest {
        var r = HostRequest(.ping)
        r.brief = true
        return r
    }
}

/// One line from the host.
public struct HostMessage: Codable, Equatable, Sendable {
    public var v: Int
    /// Set on the final line of a response: true with `result`, false with `error`.
    public var ok: Bool?
    public var result: JSONValue?
    public var error: HostError?
    /// A progress / stream line.
    public var event: HostEvent?

    public init(ok: Bool? = nil, result: JSONValue? = nil, error: HostError? = nil, event: HostEvent? = nil) {
        v = HostProtocol.version
        self.ok = ok
        self.result = result
        self.error = error
        self.event = event
    }

    public static func success(_ result: JSONValue = .null) -> HostMessage { HostMessage(ok: true, result: result) }
    public static func failure(_ e: HostError) -> HostMessage { HostMessage(ok: false, error: e) }
}

/// What went wrong, with a stable code (the CLI maps it to its exit code).
public struct HostError: Codable, Equatable, Sendable, Error, LocalizedError {
    /// Every code maps to ONE exit code through `ExitCodes` (the published table, `doz help exit-codes`) — the switch
    /// there is exhaustive, so a new code does not compile unmapped. Codes are only ever added (an older client decodes
    /// one it does not know as `failed`).
    public enum Code: String, Codable, Sendable, CaseIterable {
        case failed, notFound = "not-found", invalidPhase = "invalid-phase", exists, invalid
        case notImplemented = "not-implemented", version, unavailable
        /// An agent's request its permissions do not allow (never the owner's: the owner is never gated).
        case notPermitted = "not-permitted"
        // The frozen contract's codes (exit in brackets).
        /// [2] what was typed matches several: the message lists them.
        case ambiguous
        /// [3] not possible now, each for its own reason.
        case conflict, planChanged = "plan-changed", fileChanged = "file-changed", alreadyAnswered = "already-answered", notOwned = "not-owned"
        /// [3] a `--request-id` already used for this kind of request with other arguments (the message names which).
        case requestIDReused = "request-id-reused"
        /// [3] 765: a run is open — one at a time (`doz workspace finish W` first).
        case runOpen = "run-open"
        /// [3] 766: the proposal is decided already (applied or declined).
        case proposalDecided = "proposal-decided"
        /// [3] 767: the run is closed — its journal never changes again (write to the next run).
        case runClosed = "run-closed"
        /// [3] 767: no run is open — a journal entry is written only while a run is (doz workspace run W opens one).
        case noOpenRun = "no-open-run"
        /// [3] 767: following or waiting needs a running daemon, and a read never starts one (doz daemon start).
        case noDaemon = "no-daemon"
        /// [4] the contract's name for `exists` (doz still answers `exists`).
        case alreadyExists = "already-exists"
        /// [5] a question nobody answered: no terminal and no --yes, or the answer was no.
        case needsConfirmation = "needs-confirmation"
        /// [6] the contract's name for `unavailable` (doz still answers `unavailable` and `version`).
        case needsDaemon = "needs-daemon"
        /// [8] supported, but not with what was asked.
        case limited
        /// [64] a command used wrongly: a flag, an argument, a combination.
        case usage, unclearRequest = "unclear-request"
        /// [65] a document (a space file …) or a value that does not read.
        case invalidDocument = "invalid-document", invalidValue = "invalid-value", secretValueInDocument = "secret-value-in-document"
        /// [75] some of it was done: a retry does the rest.
        case partial
        /// [124] a deadline passed.
        case timedOut = "timed-out"

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Code(rawValue: raw) ?? .failed
        }
    }
    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    /// A library (or any) error as a host error.
    public static func from(_ error: Error) -> HostError {
        if let e = error as? HostError { return e }
        if let e = error as? WorkerFieldRefusal { return e.error }
        if let e = error as? SandboxError {
            switch e {
            case .invalidPhase, .notRunning: return HostError(.invalidPhase, e.localizedDescription)
            case .restorePointNotFound: return HostError(.notFound, e.localizedDescription)
            case .alreadyExists: return HostError(.exists, e.localizedDescription)
            case .invalidSpec, .invalidSessionName: return HostError(.invalid, e.localizedDescription)
            default: return HostError(.failed, e.localizedDescription)
            }
        }
        return HostError(.failed, error.localizedDescription)
    }
}

/// A progress or stream line: a sandbox's phase change, timed step, note or download progress,
/// or (net-log --follow) a connection record.
public struct HostEvent: Codable, Equatable, Sendable {
    /// 591: `console` — one line of a sandbox's boot console (guest-written text: display it as data).
    /// 593: `started` — a timed step began (`step` or `failed` ends it, same text); `failed` — it failed
    /// (`error` says why); `output` — a line a bake step printed (guest text, already inert).
    /// 612: `session-status` — a session's program reported a new status (`session`, `sessionStatus`); sent only to
    /// an `events` stream that asked for them (`HostRequest.sessionStatus`): an older client cannot decode the kind.
    public enum Kind: String, Codable, Sendable {
        case phase, step, note, progress, connection, host, console, started, failed, output
        case sessionStatus = "session-status"
    }
    public var kind: Kind
    public var time: Date
    public var sandbox: String?
    public var text: String?
    public var phase: String?
    public var milliseconds: Double?
    public var completedBytes: Int64?
    public var totalBytes: Int64?
    public var connection: ConnectionRecord?
    /// 593: a pull's layers (progress), and a failed step's reason.
    public var completedItems: Int?
    public var totalItems: Int?
    public var error: String?
    /// 594 W22: a `step`/`failed` whose text differs from the `started` it ends ("hibernating X" →
    /// "hibernated X"): the started text, so a progress view ends the right line.
    public var startedAs: String?
    /// 612: `session-status` — the session, and its status (nil: the program has none now).
    public var session: String?
    public var sessionStatus: SessionStatus?
    /// 865: a `note` that the session's attached terminals are told too, as a notice of this kind (`continued`).
    public var notice: String?

    public init(kind: Kind, sandbox: String?, text: String? = nil, phase: String? = nil, milliseconds: Double? = nil,
                completedBytes: Int64? = nil, totalBytes: Int64? = nil, connection: ConnectionRecord? = nil, time: Date = Date()) {
        self.kind = kind
        self.time = time
        self.sandbox = sandbox
        self.text = text
        self.phase = phase
        self.milliseconds = milliseconds
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.connection = connection
    }

    /// A library event as a host event (status events carry nothing a client needs: nil).
    public init?(_ e: SandboxEvent, sandbox: String) {
        switch e {
        case .phase(let p): self.init(kind: .phase, sandbox: sandbox, text: PhaseName.label(p), phase: p.rawValue)
        case .step(let s, let ms): self.init(kind: .step, sandbox: sandbox, text: s, milliseconds: ms)
        case .note(let s): self.init(kind: .note, sandbox: sandbox, text: s)
        case .progress(let s, let done, let total):
            self.init(kind: .progress, sandbox: sandbox, text: s, completedBytes: done, totalBytes: total)
        case .transfer(let s, let done, let total, let items, let totalItems):
            self.init(kind: .progress, sandbox: sandbox, text: s, completedBytes: done, totalBytes: total)
            completedItems = items
            self.totalItems = totalItems
        case .stepStarted(let s): self.init(kind: .started, sandbox: sandbox, text: s)
        case .stepFailed(let s, let ms, let why):
            self.init(kind: .failed, sandbox: sandbox, text: s, milliseconds: ms)
            error = why
        case .output(let s): self.init(kind: .output, sandbox: sandbox, text: s)
        // 617: a step's whole output is the preparation's build log, never a client's event (runPreparation takes it).
        // 651: the end of a wake's background steps — the host's boot log reads it (HostCore.handleEvent).
        case .status, .stepOutput, .bakePlan, .afterWakeDone: return nil
        }
    }

    /// One human line.
    public var line: String {
        let who = sandbox.map { "\($0): " } ?? ""
        switch kind {
        case .step: return who + (text ?? "") + (milliseconds.map { String(format: " — %.0f ms", $0) } ?? "")
        case .progress:
            let done = (completedBytes ?? 0) / 1_048_576
            return who + "\(text ?? ""): \(done) MiB" + (totalBytes.map { " of \($0 / 1_048_576) MiB" } ?? "")
                + (totalItems.map { " · \(completedItems ?? 0)/\($0) layers" } ?? "")
        case .started: return who + (text ?? "") + " …"
        case .failed: return who + "FAILED: " + (text ?? "") + (error.map { " — \($0)" } ?? "")
        case .output: return who + "  │ " + (text ?? "")
        case .phase: return who + "→ " + (text ?? phase ?? "")
        case .connection:
            guard let c = connection else { return who }
            return who + "\(c.verdict.rawValue) \(c.kind.rawValue) \(c.target)" + (c.method.map { " \($0) \(c.path ?? "")" } ?? "")
        case .note, .host, .console, .sessionStatus: return who + (text ?? "")
        }
    }
}

/// The owner's names for the phases (2026-09-25), for people; JSON carries `Phase.rawValue`.
public enum PhaseName {
    public static func label(_ p: Phase) -> String {
        switch p {
        case .off: "off"
        case .booting: "booting"
        case .running: "running"
        case .paused: "paused"
        case .asleep: "asleep"
        case .hibernated: "hibernated"
        case .failed: "failed"
        }
    }
}

// MARK: results

/// One row of `ls` (and the head of `inspect`).
/// 617 (RP-1): `ports`' answer — the sandbox's forwards and its phase (listeners exist only while it runs), and a
/// sentence for what a change did (`added`, a moved port).
public struct PortsAnswer: Codable, Equatable, Sendable {
    public var sandbox: String
    public var phase: String
    public var ports: [PortForwardRow]
    public var note: String?
    public init(sandbox: String, phase: String, ports: [PortForwardRow], note: String? = nil) {
        self.sandbox = sandbox; self.phase = phase; self.ports = ports; self.note = note
    }
}

/// 666: `port-open`'s answer. `url` is the forward's plain address (`http://127.0.0.1:MACPORT/PATH`) — never the sign-in
/// link, which only the host ever holds. `problem`: why it could not sign in (it then opened `url`); nil when it signed in
/// or the port declares no sign-in.
public struct PortOpened: Codable, Equatable, Sendable {
    public var sandbox: String
    public var port: Int
    public var title: String
    public var url: String
    public var signedIn: Bool
    public var problem: String?
    enum CodingKeys: String, CodingKey {
        case sandbox, port, title, url, problem
        case signedIn = "signed_in"
    }
    public init(sandbox: String, port: Int, title: String, url: String, signedIn: Bool, problem: String? = nil) {
        self.sandbox = sandbox; self.port = port; self.title = title; self.url = url; self.signedIn = signedIn; self.problem = problem
    }
}

public struct SandboxInfo: Codable, Equatable, Sendable {
    public var name: String
    /// `lab`, `claude-code`, `pi`, or `custom:<name>`.
    public var image: String
    /// `Phase.rawValue`: off, booting, running, paused, asleep, hibernated, failed.
    public var phase: String
    public var busy: Bool
    public var cpus: Int
    /// The guest's allocation.
    public var memoryMiB: UInt64
    /// Guest RAM the Mac is charged for now: the allocation while a VM exists, less what the
    /// memory balloon handed back; 0 hibernated or off.
    public var ramHeldMiB: UInt64
    /// What the balloon currently holds for the Mac (583).
    public var memoryReturnedMiB: UInt64
    /// Allocated bytes of everything the sandbox has on disk (disks, snapshot, restore points).
    public var diskBytes: Int64
    /// Live sessions (nil when the sandbox is not running, so none could be asked).
    public var sessions: Int?
    /// `agent` / `bake` / `locked` / `open` / `custom` (proxied), `nat` or `none`.
    public var network: String
    /// Denied connections in the proxy's log since the host started (proxied only).
    public var deniedConnections: Int?
    public var folder: String?
    public var createdAt: Date?
    /// The sandbox was running when the previous host died: its disk gets e2fsck at the next start.
    public var diedWithHost: Bool?
    /// 678 B7: its guest did not answer a read in time (its phase is kept; `doz shutdown` stops it).
    public var unresponsive: Bool? = nil
    /// 588: the Anthropic account it uses (nil: none), the credential's state (`ok`,
    /// `expires-soon`, `expired`, `signed-out`, `held`, `missing`…), the proxy policy for the
    /// guest's own credentials, and how many such credentials it has seen.
    public var account: String?
    public var credentialState: String?
    public var credentialPolicy: String?
    public var foreignCredentials: Int?
    /// 594: the workspace folder was made by this create (it did not exist).
    public var folderCreated: Bool?
    /// 692: `create --secret`: one line per secret ("secret T → host:port (fp …)") — never a value.
    public var secretLines: [String]? = nil
    /// 594: the agent the sandbox runs (claude-code, pi — its image spec's name; a template's too), and
    /// what is wrong with its account for that agent ("pi can't use the account mac — choose an
    /// API-key account"); nil: it fits.
    public var agent: String?
    public var credentialProblem: String?
    /// 596: the image's base (a catalogue id, or `df-<12 hex>`), the image as a person reads it
    /// ("Python · Claude Code"), the Dockerfile it was built from, and — a Dockerfile sandbox — why a
    /// rebuild is available ("the Dockerfile changed", "a newer build is prepared — reset to take it").
    public var base: String?
    public var imageTitle: String?
    public var dockerfile: String?
    public var rebuildAvailable: String?
    /// 594 W28: its root disk comes from an image an older doz's recipe made — what that image lacks
    /// ("sudo", "package lists", …), for the notice. nil: this doz's image (or no agent image).
    public var olderImage: [String]? = nil
    /// 599g: the workspace's rules (nil: no .dozignore / .dozreadonly in its folder, or isolated).
    public var folderRules: WorkspaceRulesInfo? = nil
    /// 608: how /workspace reaches a RUNNING sandbox — `live` (the live view, no rules), `rules` (the view
    /// with its rules), `direct` (shared directly: workspace.view off), `next-start` (shared directly until
    /// the next start: it started before the view was on), `fallback` (the view could not start — shared
    /// directly; doctor warns). nil: isolated, or not running.
    public var folderView: String? = nil
    /// 594 W28: a create that used an out-of-date image says so (the CLI fills it for --json).
    public var imageNotice: String? = nil
    /// `create` with `prepare`: `prepared` (its image's preparation ran, or was joined, to the end) or
    /// `ready` (nothing to prepare: prepared before, a kept disk, a custom image). nil otherwise.
    public var imagePreparation: String? = nil
    /// 612: each session's program status the host holds (from its watchers — never a guest exec), the most
    /// urgent of them (`SessionStatus.mostUrgent`), and whether any session's program is `working` (the signal
    /// an idle sleep must respect). nil: no program reported anything.
    public var sessionStatuses: [SessionStatus]? = nil
    public var agentStatus: SessionStatus? = nil
    public var agentWorking: Bool? = nil
    /// 634: the folder Dozable made for this sandbox — removed with it while empty (nil: none, or one that was there).
    public var createdFolder: String? = nil
    /// 618: what it was made as — `opencode@2.0.29` (a family's or tool's name and its release); nil: not recorded.
    public var agentRef: String? = nil
    /// 654: the fully qualified recipe it was made from (`dozable/anthropic/claude-code@2.1.299`); nil: not recorded.
    public var recipeRef: String? = nil
    /// 667: its sound — `speakers` or `on` (nil: none, the default) — and, once a boot decided it, its microphone:
    /// `mac` (the Mac's) or why it is silent.
    public var sound: String? = nil
    public var microphone: String? = nil
    /// 617 (D6): the custom keys attached beside the account.
    public var extraKeys: [String]? = nil
    /// 617 (RP-1): its web-port forwards (nil: none) — the dashboard's Open buttons.
    public var ports: [PortForwardRow]? = nil
    /// 635: its sessions as the host knows them from its own events (`SessionRegistry` — never a guest call), and
    /// how many more there are beyond the list. nil: none.
    public var sessionList: [SessionBrief]? = nil
    public var sessionMore: Int? = nil
    /// 657: its dotfiles — where from, the commit, how the last apply went (nil: none).
    public var dotfiles: DotfilesState? = nil
    /// 660: where its agent gets its model, as a person reads it — "via OpenRouter · model anthropic/claude-sonnet-4.6",
    /// "via this Mac's port 11434 · model qwen3-coder" (nil: the agent's own provider and its own choice of model).
    public var modelLine: String? = nil
    /// 660: the ONE port of this Mac it may reach (its model server); nil: none.
    public var localModelPort: Int? = nil
    /// The workspace it was adopted into (`doz ls --json`); nil: loose.
    public var workspace: String? = nil

    /// 594 W28: the notice for `olderImage` (`doz ls`, the sandbox's page, create).
    public var olderImageLine: String? {
        guard let o = olderImage else { return nil }
        let lacks = o == ["its recipe changed"] ? "" : " (it lacks: \(o.joined(separator: ", ")))"
        return "made from an older \(agent ?? image) image\(lacks) — after a rebuild (doz image bake \(agent ?? image)), doz reset \(name) takes the new one: "
            + "it keeps the agent's own state (~/.claude, ~/.pi) and /workspace, and drops everything else installed or changed on its system disk"
    }

    /// 594: "isolated" — no folder of the Mac is shared (`folder` is null).
    public var isolated: Bool { folder == nil }

    enum CodingKeys: String, CodingKey {
        case name, image, phase, busy, cpus, memoryMiB, ramHeldMiB, memoryReturnedMiB, diskBytes, sessions, network, deniedConnections
        case folder, createdAt, diedWithHost, unresponsive, account, credentialState, credentialPolicy, foreignCredentials, folderCreated, isolated
        case agent, credentialProblem, base, imageTitle, dockerfile, rebuildAvailable
        case olderImage, olderImageLine, imageNotice      // 594 W28
        case folderRules                               // 599g
        case folderView                                // 608
        case imagePreparation                             // create --prepare
        case sessionStatuses, agentStatus, agentWorking   // 612
        case extraKeys                                    // 617
        case createdFolder                                // 634
        case agentRef                                     // 618
        case recipeRef                                    // 654
        case ports                                        // 617 (RP-1)
        case sessionList, sessionMore                     // 635
        case dotfiles                                     // 657
        case sound, microphone                            // 667
        case modelLine, localModelPort                    // 660
        case secretLines                                  // 692
        case workspace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        image = try c.decode(String.self, forKey: .image)
        phase = try c.decode(String.self, forKey: .phase)
        busy = try c.decode(Bool.self, forKey: .busy)
        cpus = try c.decode(Int.self, forKey: .cpus)
        memoryMiB = try c.decode(UInt64.self, forKey: .memoryMiB)
        ramHeldMiB = try c.decode(UInt64.self, forKey: .ramHeldMiB)
        memoryReturnedMiB = try c.decode(UInt64.self, forKey: .memoryReturnedMiB)
        diskBytes = try c.decode(Int64.self, forKey: .diskBytes)
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions)
        network = try c.decode(String.self, forKey: .network)
        deniedConnections = try c.decodeIfPresent(Int.self, forKey: .deniedConnections)
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        diedWithHost = try c.decodeIfPresent(Bool.self, forKey: .diedWithHost)
        unresponsive = try c.decodeIfPresent(Bool.self, forKey: .unresponsive)
        account = try c.decodeIfPresent(String.self, forKey: .account)
        credentialState = try c.decodeIfPresent(String.self, forKey: .credentialState)
        credentialPolicy = try c.decodeIfPresent(String.self, forKey: .credentialPolicy)
        foreignCredentials = try c.decodeIfPresent(Int.self, forKey: .foreignCredentials)
        folderCreated = try c.decodeIfPresent(Bool.self, forKey: .folderCreated)
        agent = try c.decodeIfPresent(String.self, forKey: .agent)
        credentialProblem = try c.decodeIfPresent(String.self, forKey: .credentialProblem)
        base = try c.decodeIfPresent(String.self, forKey: .base)
        imageTitle = try c.decodeIfPresent(String.self, forKey: .imageTitle)
        dockerfile = try c.decodeIfPresent(String.self, forKey: .dockerfile)
        rebuildAvailable = try c.decodeIfPresent(String.self, forKey: .rebuildAvailable)
        olderImage = try c.decodeIfPresent([String].self, forKey: .olderImage)
        imageNotice = try c.decodeIfPresent(String.self, forKey: .imageNotice)
        folderRules = try c.decodeIfPresent(WorkspaceRulesInfo.self, forKey: .folderRules)
        folderView = try c.decodeIfPresent(String.self, forKey: .folderView)
        imagePreparation = try c.decodeIfPresent(String.self, forKey: .imagePreparation)
        sessionStatuses = try c.decodeIfPresent([SessionStatus].self, forKey: .sessionStatuses)
        agentStatus = try c.decodeIfPresent(SessionStatus.self, forKey: .agentStatus)
        agentWorking = try c.decodeIfPresent(Bool.self, forKey: .agentWorking)
        extraKeys = try c.decodeIfPresent([String].self, forKey: .extraKeys)
        createdFolder = try c.decodeIfPresent(String.self, forKey: .createdFolder)
        agentRef = try c.decodeIfPresent(String.self, forKey: .agentRef)
        recipeRef = try c.decodeIfPresent(String.self, forKey: .recipeRef)
        ports = try c.decodeIfPresent([PortForwardRow].self, forKey: .ports)
        sessionList = try c.decodeIfPresent([SessionBrief].self, forKey: .sessionList)
        sessionMore = try c.decodeIfPresent(Int.self, forKey: .sessionMore)
        dotfiles = try c.decodeIfPresent(DotfilesState.self, forKey: .dotfiles)
        sound = try c.decodeIfPresent(String.self, forKey: .sound)
        microphone = try c.decodeIfPresent(String.self, forKey: .microphone)
        modelLine = try c.decodeIfPresent(String.self, forKey: .modelLine)
        localModelPort = try c.decodeIfPresent(Int.self, forKey: .localModelPort)
        secretLines = try c.decodeIfPresent([String].self, forKey: .secretLines)
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
    }

    /// `folder` is written even when null (with `isolated: true`), so a reader never has to guess.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(image, forKey: .image)
        try c.encode(phase, forKey: .phase)
        try c.encode(busy, forKey: .busy)
        try c.encode(cpus, forKey: .cpus)
        try c.encode(memoryMiB, forKey: .memoryMiB)
        try c.encode(ramHeldMiB, forKey: .ramHeldMiB)
        try c.encode(memoryReturnedMiB, forKey: .memoryReturnedMiB)
        try c.encode(diskBytes, forKey: .diskBytes)
        try c.encodeIfPresent(sessions, forKey: .sessions)
        try c.encode(network, forKey: .network)
        try c.encodeIfPresent(deniedConnections, forKey: .deniedConnections)
        try c.encode(folder, forKey: .folder)
        try c.encode(isolated, forKey: .isolated)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(diedWithHost, forKey: .diedWithHost)
        try c.encodeIfPresent(unresponsive, forKey: .unresponsive)
        try c.encodeIfPresent(account, forKey: .account)
        try c.encodeIfPresent(credentialState, forKey: .credentialState)
        try c.encodeIfPresent(credentialPolicy, forKey: .credentialPolicy)
        try c.encodeIfPresent(foreignCredentials, forKey: .foreignCredentials)
        try c.encodeIfPresent(folderCreated, forKey: .folderCreated)
        try c.encodeIfPresent(agent, forKey: .agent)
        try c.encodeIfPresent(credentialProblem, forKey: .credentialProblem)
        try c.encodeIfPresent(base, forKey: .base)
        try c.encodeIfPresent(imageTitle, forKey: .imageTitle)
        try c.encodeIfPresent(dockerfile, forKey: .dockerfile)
        try c.encodeIfPresent(rebuildAvailable, forKey: .rebuildAvailable)
        try c.encodeIfPresent(folderRules, forKey: .folderRules)
        try c.encodeIfPresent(folderView, forKey: .folderView)
        try c.encodeIfPresent(olderImage, forKey: .olderImage)
        try c.encodeIfPresent(olderImageLine, forKey: .olderImageLine)
        try c.encodeIfPresent(imageNotice, forKey: .imageNotice)
        try c.encodeIfPresent(imagePreparation, forKey: .imagePreparation)
        try c.encodeIfPresent(extraKeys, forKey: .extraKeys)
        try c.encodeIfPresent(createdFolder, forKey: .createdFolder)
        try c.encodeIfPresent(agentRef, forKey: .agentRef)
        try c.encodeIfPresent(recipeRef, forKey: .recipeRef)
        try c.encodeIfPresent(sound, forKey: .sound)                    // 667
        try c.encodeIfPresent(microphone, forKey: .microphone)
        try c.encodeIfPresent(ports, forKey: .ports)
        try c.encodeIfPresent(sessionStatuses, forKey: .sessionStatuses)
        try c.encodeIfPresent(agentStatus, forKey: .agentStatus)
        try c.encodeIfPresent(agentWorking, forKey: .agentWorking)
        try c.encodeIfPresent(sessionList, forKey: .sessionList)
        try c.encodeIfPresent(sessionMore, forKey: .sessionMore)
        try c.encodeIfPresent(dotfiles, forKey: .dotfiles)
        try c.encodeIfPresent(modelLine, forKey: .modelLine)
        try c.encodeIfPresent(localModelPort, forKey: .localModelPort)
        try c.encodeIfPresent(secretLines, forKey: .secretLines)
        try c.encodeIfPresent(workspace, forKey: .workspace)
    }

    public init(name: String, image: String, phase: String, busy: Bool, cpus: Int, memoryMiB: UInt64, ramHeldMiB: UInt64,
                memoryReturnedMiB: UInt64, diskBytes: Int64, sessions: Int?, network: String, deniedConnections: Int?,
                folder: String?, createdAt: Date?, diedWithHost: Bool?, account: String? = nil, credentialState: String? = nil,
                credentialPolicy: String? = nil, foreignCredentials: Int? = nil) {
        self.account = account
        self.credentialState = credentialState
        self.credentialPolicy = credentialPolicy
        self.foreignCredentials = foreignCredentials
        self.name = name
        self.image = image
        self.phase = phase
        self.busy = busy
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.ramHeldMiB = ramHeldMiB
        self.memoryReturnedMiB = memoryReturnedMiB
        self.diskBytes = diskBytes
        self.sessions = sessions
        self.network = network
        self.deniedConnections = deniedConnections
        self.folder = folder
        self.createdAt = createdAt
        self.diedWithHost = diedWithHost
    }
}

/// `inspect`.
public struct SandboxDetail: Codable, Equatable, Sendable {
    public var info: SandboxInfo
    public var spec: SandboxSpec
    public var policy: NetworkPolicy?
    public var sessions: [SessionRow]?
    public var restorePoints: [RestorePoint]
    public var credentials: [CredentialRow]
    public var directory: String
    public var bootLog: String
    public var snapshotBytes: Int64
    public var hasRootDisk: Bool
    /// The session `up` / `attach` use when none is named.
    public var defaultSession: String
    /// 594 (D15, D16): the environment prompt the agent gets at its next session (nil: this image
    /// runs no agent).
    public var agentPrompt: AgentPromptReport?
    /// 594: the project file it was made from (`doz_project.yaml`), when it was.
    public var project: String?
    /// 617.11: a recipe agent's guide — the recipe's steps and Dozable's facts of this sandbox (nil: none).
    public var guide: SandboxGuide? = nil
    /// 635: the default session's program — what a new agent session (claude-2, …) runs.
    public var defaultArgv: [String]? = nil
    /// 669 (659 item 13): its settings — what it overrides (its own, its project's), what it follows, and its recipe's
    /// values as recorded when it was made (`doz config show --sandbox NAME`).
    public var settings: SandboxSettingsReport? = nil
}

/// One guest session (`deckhold ls`).
public struct SessionRow: Codable, Equatable, Sendable {
    public var name: String
    public var pid: Int?
    public var cols: UInt16?
    public var rows: UInt16?
    public var clients: Int
    public var screen: String?
    public var command: String
    public var exitCode: Int32?
    public var ended: Bool
    /// 593 §9: this row comes from the SAVED screen (the sandbox is paused, asleep or hibernated — S5),
    /// not the guest. A shut-down sandbox has no sessions (owner, 2026-09-30).
    public var saved: Bool?
    /// 593 §9: when the session's screen was last saved, and why (`pause`, `sleep`, `hibernate`,
    /// `periodic`) — nil when it has none.
    public var savedAt: Date?
    public var savedReason: String?
    /// 612: what the session's program says it is doing (OSC 7501), when it said anything.
    public var status: SessionStatus?
    /// 635: when the host opened it (`sessions.json`); nil when it did not (or before 0.30.0).
    public var openedAt: Date? = nil
    /// A session on this Mac (`@mac`): the folder it runs in (from its record).
    public var folder: String? = nil
    /// 855: a running session on this Mac whose program is now in another folder than `folder` (a shell that `cd`s): that
    /// folder, read from the process only (`MacSessions.liveFolder`). nil: the same folder, not running, or not readable.
    public var cwd: String? = nil
    /// The argv WHOLE as the host opened it (its record — a sandbox's `sessions.json`, `@mac`'s own), when it did:
    /// `command` is the holder's line, cut at 255 bytes. nil: not opened by this host's doz.
    public var argv: [String]? = nil
    /// A session on this Mac whose own argv bypasses its permissions (Dozable never adds that) — say so wherever it shows.
    public var bypassed: Bool? = nil
    /// A session on this Mac whose holder is gone (the Mac restarted, or the holder was killed): only its record is left —
    /// `doz sessions restart @mac NAME` starts it again.
    public var gone: Bool? = nil
    /// A session on this Mac: whether it runs fenced, and what its fence opens (nil for unfenced and older ones).
    public var fenced: Bool? = nil
    public var fence: MacFenceRow? = nil
    /// 683: a session on this Mac — what it can do, one row per capability (`MacFence.capabilities`; fenced or not).
    public var capabilities: [MacCapability]? = nil
    /// The workspace this session (on this Mac) or its sandbox was adopted into; nil: loose.
    public var workspace: String? = nil
    /// 790a: a session on this Mac that is kept running (restarted when it dies) — its state and counts; nil: not kept.
    public var keep: MacKeepRow? = nil
    /// 790b: it runs in an OLDER login than the daemon's (a lost login left it there): restart it. nil: no.
    public var oldLogin: Bool? = nil
    /// 790b: its standing consent to start at login (nil: none, or not needed); `consentNeeded`: it is kept with No fence and
    /// bypasses its permissions, so it starts by itself only with one.
    public var consent: StartConsent.Record? = nil
    public var consentNeeded: Bool? = nil
    /// 790b: when a consent is needed — the one plain line the person agrees to, and the command's hash it is for (`ifCommand`).
    public var consentQuestion: String? = nil
    public var consentCommand: String? = nil
    /// 790c (F6): what says it is bypassed when its command does not ("bypass: from its settings" / "… its screen").
    public var bypassFrom: String? = nil
    /// 790c: what its screen says, as marks ("login expires in 3 days", "asks whether to trust its folder", "Remote
    /// Control turned back on 09:02", "waiting for you: …"). nil: none, or not a Claude Code agent.
    public var claudeMarks: [String]? = nil
    /// 828: a session on this Mac that `doz hold` made (from its record); nil: another command made it, or an older record.
    public var hold: MacHeld? = nil
    /// 861: the terminal handoff it runs with (who, the names), from its record.
    public var handoff: MacHandoffRef? = nil
    /// 915: a session on this Mac — whether its running program was started (or restarted) with a terminal's handoff
    /// applied (false: started without one — Ctrl-] r from a terminal that hands off restarts it with one). nil: not a
    /// session on this Mac.
    public var startedWithHandoff: Bool? = nil
    /// 942: a running session on this Mac — whether its holder is older than the running doz (and which doz it runs). nil:
    /// not judged (ended, gone, a sandbox's, an older daemon).
    public var holder: MacHolderRow? = nil

    public init(_ s: SessionInfo) {
        name = s.name
        pid = s.pid
        cols = s.size?.cols
        rows = s.size?.rows
        clients = s.clients
        screen = s.screen
        command = s.command
        exitCode = s.exitCode
        ended = s.isEnded
    }

    /// A saved screen as a row (the sandbox is not running).
    public init(saved i: SavedScreenInfo) {
        name = i.session
        pid = i.pid
        cols = i.cols
        rows = i.rows
        clients = 0
        screen = i.screen
        command = i.command
        exitCode = nil
        ended = false                  // only live sessions have a saved screen (owner, 2026-09-30)
        saved = true
        savedAt = i.savedAt
        savedReason = i.reason
    }
}

/// 593 §9 (S5): `session-screen` — a session's last saved screen.
public struct SessionScreen: Codable, Equatable, Sendable {
    public var name: String
    public var session: String
    public var savedAt: Date
    public var reason: String
    public var cols: UInt16?
    public var rows: UInt16?
    public var screen: String?
    public var command: String
    public var truncated: Bool
    /// The screen as plain text (control characters removed): safe to print.
    public var text: String
    /// The SNAPSHOT: VT bytes that redraw the screen on a blank terminal (guest bytes — render them in a
    /// terminal engine, never print them to one).
    public var vt: Data
    /// 648: the screen as cells (inert text), when the capture had one — nil for an older one (paint the text).
    public var grid: ScreenGrid? = nil

    public init(name: String, _ s: SavedScreen) {
        self.name = name
        session = s.info.session
        savedAt = s.info.savedAt
        reason = s.info.reason
        cols = s.info.cols
        rows = s.info.rows
        screen = s.info.screen
        command = s.info.command
        truncated = s.info.truncated
        text = s.text
        vt = s.vt
        grid = s.grid
    }
}

// MARK: 648 — painted thumbnails: `session-grids`

/// One picture asked of `session-grids`: a session of a sandbox and the asker's last gen (0: none).
public struct SessionGridRequest: Codable, Equatable, Sendable {
    public var sandbox: String
    public var session: String
    public var gen: UInt32

    public init(sandbox: String, session: String, gen: UInt32 = 0) {
        self.sandbox = sandbox
        self.session = session
        self.gen = gen
    }
}

/// One answer of `session-grids`, in the order asked.
public struct SessionGridAnswer: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case grid, unchanged, unavailable }
    /// Why there is no picture — a fixed word (`SessionGridAnswer.reasons`).
    public enum Reason: String, Codable, Sendable, CaseIterable {
        /// No such sandbox.
        case notFound = "not-found"
        /// The sandbox is not running (asleep, paused, off…): nothing is woken; its saved screen is the picture.
        case notRunning = "not-running"
        /// The host has no status watcher on the session whose holder announced GRID (an older deckhold, a session
        /// the host does not know yet, one that ended).
        case noWatcher = "no-watcher"
        /// Too many requests for that sandbox right now.
        case busy
        /// The holder did not answer within a second.
        case timeout
        /// The screen is larger than a grid may be (1000×500, 4 MiB).
        case tooLarge = "too-large"
        /// No host runs (said by the web layer; the host never answers it).
        case noHost = "no-host"
        /// Not a session name.
        case invalid
    }

    public var sandbox: String
    public var session: String
    public var state: State
    /// The holder's gen now (`grid` and `unchanged`).
    public var gen: UInt32?
    public var grid: ScreenGrid?
    public var reason: Reason?

    public init(sandbox: String, session: String, state: State, gen: UInt32? = nil, grid: ScreenGrid? = nil, reason: Reason? = nil) {
        self.sandbox = sandbox
        self.session = session
        self.state = state
        self.gen = gen
        self.grid = grid
        self.reason = reason
    }

    public static func unavailable(_ r: SessionGridRequest, _ why: Reason) -> SessionGridAnswer {
        SessionGridAnswer(sandbox: r.sandbox, session: r.session, state: .unavailable, reason: why)
    }
}

/// A lifecycle operation's outcome.
public struct LifecycleResult: Codable, Equatable, Sendable {
    public var name: String
    public var operation: String
    public var phaseBefore: String
    public var phase: String
    /// False when the sandbox already was where the operation leads (nothing done).
    public var changed: Bool
    public var milliseconds: Double
    public var info: SandboxInfo?
}

/// `exec`.
public struct ExecOutput: Codable, Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var milliseconds: Double
    /// 594 W27: what had to happen first — a cold start (the sandbox was off) or a wake/resume — and
    /// how long it took (nil: it was already running).
    public var started: Bool? = nil
    public var woke: Bool? = nil
    public var bootMilliseconds: Double? = nil
    /// 678: the deadline passed (exit code 124): before the command could start, or while it ran (it was killed).
    public var timedOut: Bool? = nil
    /// 678: what was under way then — `waking`, `starting` or `running` (a wake or a start goes on in the background).
    public var timedOutDuring: String? = nil

    /// 678: the answer at the deadline.
    public static func timedOut(during: String, milliseconds: Double) -> ExecOutput {
        var o = ExecOutput(exitCode: DozableExitCode.timedOut, stdout: Data(), stderr: Data(), milliseconds: milliseconds)
        o.timedOut = true
        o.timedOutDuring = during
        return o
    }
}

/// 678: GNU `timeout`'s exit code — `doz exec`'s when its deadline passed (`ExecOutput.timedOut`, the client's watchdog).
public enum DozableExitCode {
    public static let timedOut: Int32 = 124
}

/// 678 B5: `session-send` — deckhold acknowledged the bytes (they are in the program's input buffer).
/// 792: `session-answer`'s result — what the screen showed, what was answered, and whether the question went.
public struct SessionAnswered: Codable, Equatable, Sendable {
    public var session: String
    public var answer: String
    /// The question that showed (`ClaudeScreenSignals.Read.question`).
    public var question: String
    /// The screen no longer shows it, a moment after the answer.
    public var cleared: Bool
    public init(session: String, answer: String, question: String, cleared: Bool) {
        self.session = session; self.answer = answer; self.question = question; self.cleared = cleared
    }
}

public struct SessionSent: Codable, Equatable, Sendable {
    public var sandbox: String
    public var session: String
    public var bytes: Int
    /// It was asleep or hibernated and was woken first.
    public var woke: Bool
    public var milliseconds: Double
}

/// 678 B5: `session-live` — a session's screen now (`live`), or its last saved one (`live: false`, `savedAt`, `reason`).
public struct SessionLive: Codable, Equatable, Sendable {
    public var sandbox: String
    public var session: String
    public var live: Bool
    /// The screen's rows as text (inert).
    public var text: String
    public var cols: UInt16?
    public var rows: UInt16?
    public var cursorX: UInt16?
    public var cursorY: UInt16?
    /// `primary` or `alt`.
    public var screen: String?
    /// The session's status (OSC 7501), when the host has one.
    public var status: SessionStatus?
    public var savedAt: Date?
    public var reason: String?
    /// It was woken first (`--wake`).
    public var woke: Bool?
    /// 685 M1: `reason` `ended` (a session on this Mac whose program exited): its exit code, when it is known.
    public var exitCode: Int32?
    /// 816 (791.B14): a live Claude Code screen's prompt box — what it holds, and whether that is Claude's own dimmed
    /// suggestion rather than text a person typed and has not sent (nil: no prompt box on screen).
    public var input: PromptInput?
    /// 818: a session on this Mac whose program is not running — what an attached terminal's panel shows, as data (the
    /// state, what comes next, the keys it offers): an agent reads this, never the panel's drawing.
    public var notRunning: NotRunning?
}

/// 816 (791.B14): what a Claude Code prompt box holds. `text` is what a person typed and has not sent ("" none) — or,
/// with `suggested`, Claude's suggestion shown dimmed in an empty box. A restart keeps a draft and drops a suggestion.
public struct PromptInput: Codable, Equatable, Sendable {
    public var text: String
    public var suggested: Bool
    public init(text: String, suggested: Bool) {
        self.text = text
        self.suggested = suggested
    }
}

/// `session-wait`'s answer: the state reached, or `timedOut` (the CLI exits 124).
public struct SessionWaited: Codable, Equatable, Sendable {
    public var place: String
    public var session: String
    /// The state reached — or, timed out, the last one seen (nil: none reported).
    public var state: String?
    public var status: SessionStatus?
    public var timedOut: Bool
    public var milliseconds: Double
}

/// `open-session`.
public struct SessionOpened: Codable, Equatable, Sendable {
    public var name: String
    public var session: String
    public var created: Bool
    /// 790a: `@mac` — it is kept running (`--keep`).
    public var kept: Bool? = nil
    /// 594 (W17): the sandbox's default session (what `doz attach NAME` attaches to).
    public var defaultSession: String? = nil
    /// 594 W27: as `ExecOutput` — a cold start or a wake before the session opened.
    public var started: Bool? = nil
    public var woke: Bool? = nil
    public var bootMilliseconds: Double? = nil
    /// 599 (594.B3): the session runs inside tmux (`sessions.tmux`).
    public var tmux: Bool? = nil
    /// 599: something the person should know about how it opened (tmux asked for but not in the image).
    public var notice: String? = nil
    /// A session on this Mac whose argv bypasses its permissions (its own choice — marked).
    public var bypassed: Bool? = nil
    /// A session on this Mac opened FENCED (a host older than fenced sessions never says so — the CLI refuses then),
    /// its one line, and what its fence did not open (said once).
    public var fenced: Bool? = nil
    public var fenceLine: String? = nil
    public var fenceNotes: [String]? = nil
    /// 692: `--secret`: one line per secret given ("secret T → host:port (fp …)") — never a value.
    public var secretLines: [String]? = nil
    /// 861: a session on this Mac — its program's pid (what `doz hold` hands to a terminal's handoff `connect`).
    public var pid: Int? = nil
    /// 861: the terminal handoff it started with (who, the names); nil: none (or a fenced one, which never takes one).
    public var handoff: MacHandoffRef? = nil
}

/// `image ls`.
public struct ImageRow: Codable, Equatable, Sendable {
    public var name: String
    /// `builtin` or `custom`.
    public var kind: String
    public var baked: Bool
    public var key: String?
    public var bakedAt: Date?
    public var allocatedBytes: Int64?
    public var note: String?
    public var fromSandbox: String?
    /// 594: a built-in image is prepared for THIS build (its bake key, the kernel, the guest init
    /// disk) — `baked` also counts an older build's bake. nil for a template.
    public var current: Bool?
    /// 594 (an agent image): the agent version a new sandbox gets now (the newest prepared for this
    /// build, else the newest baked); the setting (`latest` or exact); the registry's latest as last
    /// asked; a newer version the settings want that is not prepared yet, and whether it is being prepared.
    public var version: String?
    public var versionSetting: String?
    public var latest: String?
    public var latestCheckedAt: Date?
    public var available: String?
    public var preparing: Bool?
    /// 594: the agent a sandbox of this image runs (claude-code, pi; a template's: its image's); nil: none.
    public var agent: String?
    /// 596: the image's base (catalogue id or `df-<12 hex>`), "Python · Claude Code", its Dockerfile,
    /// and a newer base than it was made from (offered — never rebuilt by itself).
    public var base: String?
    public var title: String?
    public var dockerfile: String?
    public var baseUpdate: String?
    /// 594 W28: baked by an OLDER doz's recipe — what this doz's adds ("sudo", "package lists", or
    /// "its recipe changed"). nil: this doz's recipe (or not baked). It is used as it is until the user
    /// rebuilds (`doz image bake NAME`) — never rebuilt by itself.
    public var olderRecipe: [String]?

    /// 594 W28: `status` and `standing` filled in (they travel in --json and to the web UI).
    public var status: String?
    public var standing: String?
    public mutating func fillStanding() {
        status = computedStatus
        standing = standingLine
    }

    /// 594 W28: the image's standing in one word — `up to date`, `older recipe`, `update available`,
    /// `not prepared`, `preparing`. W32: never nil — a template (a saved disk, never rebuilt) is `up to date`.
    public var computedStatus: String? {
        guard kind == "builtin" else { return "up to date" }
        if preparing == true { return "preparing" }
        if !baked { return "not prepared" }
        if olderRecipe != nil { return "older recipe" }
        if available != nil { return "update available" }
        return "up to date"
    }

    /// 594 W28: what to say about it — nil when up to date.
    public var standingLine: String? {
        var parts: [String] = []
        if let o = olderRecipe {
            parts.append(o == ["its recipe changed"] ? "prepared by an older doz — its recipe changed"
                                                     : "prepared by an older doz — this doz's image adds: \(o.joined(separator: ", "))")
        }
        if let a = available, let v = version {
            parts.append("\(AgentImages.agentName(name) ?? name) \(a) is available (image has \(v))")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "; ") + " — rebuild when ready: doz image bake \(name) (existing sandboxes keep their disks)"
    }

    /// 594: "claude-code 2.1.227 (2.1.230 available — preparing)", "claude-code 2.1.285 (latest)",
    /// "pi 0.84.1 (pinned: images.pi_version)" — nil for an image with no agent.
    public var versionLine: String? {
        guard versionSetting != nil else { return nil }
        guard let v = version else {
            let what = available ?? (versionSetting == "latest" ? "latest" : versionSetting!)
            return "\(name) \(what) when prepared" + (preparing == true ? " — preparing" : "")
        }
        var s = "\(name) \(v)"
        if let a = available {
            s += " (\(a) available" + (preparing == true ? " — preparing)" : ")")
        } else if versionSetting == "latest" {
            s += v == latest ? " (latest)" : ""
        } else {
            s += " (pinned)"
        }
        return s
    }
}

/// `key ls` (never the secret).
public struct CredentialRow: Codable, Equatable, Sendable {
    public var binding: String
    public var hosts: [String]
    public var set: Bool
    /// `stdin` or `keychain:<service>`, or (588) `account:<name>`.
    public var source: String?
    /// 588: the account behind it, its state, when it expires, the foreign-credential policy, and
    /// every credential the guest used that doz never issued (fingerprints, never values).
    public var account: String?
    public var state: String?
    public var expiresAt: Date?
    public var policy: String?
    public var foreign: [ForeignCredential]?

    public init(binding: String, hosts: [String], set: Bool, source: String?, account: String? = nil, state: String? = nil,
                expiresAt: Date? = nil, policy: String? = nil, foreign: [ForeignCredential]? = nil) {
        self.binding = binding
        self.hosts = hosts
        self.set = set
        self.source = source
        self.account = account
        self.state = state
        self.expiresAt = expiresAt
        self.policy = policy
        self.foreign = foreign
    }
}

/// `ping` / `host status`.
public struct HostStatus: Codable, Equatable, Sendable {
    public var version: String
    public var protocolVersion: Int
    /// 675: which build this host is — `cli` (Homebrew, the release tarball) or `helper` (the build an app carries;
    /// `BuildFlavor.flavourName`). An app's handshake can refuse a host of the other flavour on its store. nil: a host
    /// older than 0.37.41 (always the CLI build).
    public var flavour: String?
    public var pid: Int32
    public var startedAt: Date
    public var store: String
    /// Minutes with nothing running before the host exits (0: never). 693: the EFFECTIVE value — 0 while it is always on,
    /// at most 5 for a daemon whose login keychain is locked.
    public var idleTimeoutMinutes: Double
    /// Sandboxes with a VM in this host (booting, running, paused or asleep).
    public var liveSandboxes: [String]
    public var connections: Int
    /// Seconds the host has been idle, when it is.
    public var idleSeconds: Double?
    /// 591: the program file the host runs from; how it changed since the host started
    /// (`overwritten` | `replaced` | `removed`), and what to do about it. nil: unchanged.
    public var executable: String?
    public var executableChange: String?
    public var executableNote: String?
    /// 593: the host's parent (1 = launchd: fully detached, as every auto-started host must be — never in
    /// a client's process tree), its session id, and whether the launcher started it (false: someone ran
    /// `doz host start --foreground` themselves, on purpose).
    public var parentPid: Int32?
    public var sessionID: Int32?
    public var launchedDetached: Bool?
    /// 678: how macOS schedules the host (doctor warns when it is clamped to background), and whether it left a
    /// background state it inherited from the client that started it.
    public var priority: ProcessPriority?
    public var priorityRestored: Bool?
    /// 788: each running session on this Mac → its program's scheduling priority (`ps -o pri`; 20 = utility QoS, mostly the
    /// efficiency cores). nil: an older daemon.
    public var heldSessionPri: [String: Int32]? = nil
    /// 679 B6: why this host cannot read the login keychain (`ssh`, `no login session`) — it was started from such a
    /// session; nil: it can. Its sandboxes' Mac account is then unreadable.
    public var keychainLocked: String?
    /// EXPERIMENTAL (604): the Mac app macOS asks about the microphone for, for this host's audio sandboxes
    /// (its responsible app).
    public var microphoneApp: String?
    /// 693: whether this daemon stays running with nothing open (`daemon.always_on`, read at each idle look) — false for one
    /// whose login keychain is locked, whatever the setting says. nil: a daemon older than 0.50.4.
    public var alwaysOn: Bool?
    /// 693: the sessions on this Mac kept running by this daemon, which keep it up whatever `alwaysOn` says (none yet:
    /// always 0). nil: a daemon older than 0.50.4.
    public var keepers: Int?
    /// 694: the fenced sessions on this Mac this daemon serves, and the preparations under way — what a replacement would
    /// cost (`LoginStart`: a locked daemon is replaced by the login item only when it runs nothing). nil: an older daemon.
    public var fencedSessions: [String]? = nil
    public var preparations: [String]? = nil
    /// 694: filled by the CLI (`doz daemon status`), never the daemon — the login item (its plist, launchd's word) and the
    /// held marker, read with or without a daemon.
    public var loginItem: LoginItemStatus? = nil
    public var held: Bool? = nil
    /// 695: the Claude login keep-alive of this Mac's login (`mac`): its mode, last try, next try, and — for a daemon whose
    /// login keychain is locked — why it never runs. nil: an older daemon.
    public var keepalive: KeepaliveStatus? = nil
    /// The chat server this daemon runs (`ChatSupervisor`). nil: an older daemon.
    public var chat: ChatServerState? = nil
    /// 790b: the login this daemon was started in — its audit session id (`LoginGeneration`); nil: not known (a guarded run
    /// without its seam, an older daemon).
    public var loginSession: Int32? = nil
    /// 790b: that login now — `live` | `dead` | `background` (934: as last looked at, at most 30 s ago; `freshLogin`: now); `loginDead` is `login == dead`, and
    /// `loginSince` when it was first seen so. nil: an older daemon.
    public var login: String? = nil
    public var loginDead: Bool? = nil
    public var loginSince: Date? = nil
    /// 790b: the last health look ("up means working": its login, DNS, the model's API). nil: none yet, or an older daemon.
    public var health: HealthReport? = nil
    /// 790b: the sessions on this Mac still running in an older login than this daemon's (left there by a lost login).
    public var oldLoginSessions: [String]? = nil
    /// 942: the running sessions on this Mac whose holder is older than this daemon's doz (nil: none, or an older daemon).
    public var outdatedMacSessions: [String]? = nil
    /// 790a-fix (F1): this Mac's own Needs you — what a kept agent with no room needs you for (stopped restarting, waiting for
    /// your consent) and the restarts of the last day with what each lost; the menu bar's needs-you row reads it. nil: none.
    public var needsYou: [FeedNeedsYou]? = nil
    /// 934: what this answer cost, part by part, in milliseconds — `queued` (before its gather began or was joined), each
    /// part (`sandboxes`, `keep-alive`, `program`, `preparations`, `chat`, `sessions` with its `listing`, `fenced`,
    /// `priorities` and `login.old`, `login` with its `login.look` and `login.needsYou`) and `total`; `login.old.records`
    /// is the number of session records looked at — and how many looks at the login (`launchctl` runs) it waited for.
    /// A part answered by an earlier gather still running has no time here. nil: an older daemon.
    public var pingTimings: [String: Double]? = nil
    public var pingLooks: Int? = nil
    /// 934: the parts still being looked at when this answer was sent (each has 250 ms) — shown as last seen, and
    /// `daemon status` says so; doctor counts them as not known. nil: every part answered (or an older daemon).
    public var late: [String]? = nil
    /// 934: a brief answer (`HostRequest.brief`): the daemon's build, pid, store, program and keychain — what the
    /// per-command notes need — answered at once; its `liveSandboxes` is the last gathered. nil: a full answer.
    public var brief: Bool? = nil
}

/// What a `chat-*` request carries.
public struct ChatRequest: Codable, Equatable, Sendable {
    /// chat-sync: the human's name (only before there is one). chat-add/remove/token: the participant.
    public var name: String?
    /// chat-add / chat-token: a token the participant already has (`--from-stdin`); nil: the daemon makes one.
    public var token: String?
    /// chat-sync: try a stopped or failing server again (`doz chat on`).
    public var retry: Bool?
    /// chat-sync: answer once it is ready (or stopped), at most 15 s.
    public var wait: Bool?
    /// chat-add: its kind (`agent`, `claude-session`, `grok-bot`; nil: agent).
    public var kind: String?
    /// chat-add: delivered to by webhook (its entry: `entry`, else its own name).
    public var webhook: Bool?
    /// chat-add with webhook, chat-set with webhook, chat-webhook-*: the entry's name.
    public var entry: String?
    /// chat-add: delivered to by inbox (a running Claude Code session on this Mac).
    public var inbox: Bool?
    /// chat-add / chat-set with inbox: the Claude Code session's name (nil: the participant's own).
    public var session: String?
    /// chat-set: `inbox`, `poll` or `webhook`.
    public var deliver: String?
    /// chat-set: its roles now — `["decider"]`, or `[]` for none (nil: unchanged). Only the owner sends it.
    public var roles: [String]?
    /// chat-webhook-set: the address and the Authorization value (empty: no header). Never logged.
    public var url: String?
    public var authorization: String?
    /// chat-import: the copy (an absolute path), and its two choices.
    public var path: String?
    public var addMissing: Bool?
    public var replace: Bool?
    /// chat-members: the participants added (each gets a new token) and removed, all or nothing, in one change.
    public var add: [ChatMemberAdd]?
    public var remove: [String]?
    public init(name: String? = nil, token: String? = nil, retry: Bool? = nil, wait: Bool? = nil, kind: String? = nil, webhook: Bool? = nil,
                entry: String? = nil, url: String? = nil, authorization: String? = nil, path: String? = nil, addMissing: Bool? = nil,
                replace: Bool? = nil, inbox: Bool? = nil, session: String? = nil, deliver: String? = nil, roles: [String]? = nil) {
        self.inbox = inbox; self.session = session; self.deliver = deliver; self.roles = roles
        self.name = name; self.token = token; self.retry = retry; self.wait = wait
        self.kind = kind; self.webhook = webhook; self.entry = entry; self.url = url; self.authorization = authorization
        self.path = path; self.addMissing = addMissing; self.replace = replace
    }
}

/// One participant `chat-members` adds: what `chat-add` takes, but never a token (the daemon makes each one).
public struct ChatMemberAdd: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String?
    public var webhook: Bool?
    public var entry: String?
    public var inbox: Bool?
    public var session: String?
    public init(name: String, kind: String? = nil, webhook: Bool? = nil, entry: String? = nil, inbox: Bool? = nil, session: String? = nil) {
        self.name = name; self.kind = kind; self.webhook = webhook; self.entry = entry; self.inbox = inbox; self.session = session
    }
}

/// The answer to `chat-members`: each new participant's token (to the command that asked, once — the CLI writes each to
/// its file and never prints it), the names removed, and the server's state.
public struct ChatMembersAnswer: Codable, Equatable, Sendable {
    public struct Added: Codable, Equatable, Sendable {
        public var name: String
        public var token: String
        public init(name: String, token: String) { self.name = name; self.token = token }
    }
    public var added: [Added]
    public var removed: [String]
    public var chat: ChatServerState
    public init(added: [Added], removed: [String], chat: ChatServerState) { self.added = added; self.removed = removed; self.chat = chat }
}

/// The answer to `chat-set`: the participant as it is now, and the server's state.
public struct ChatSetAnswer: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    /// `inbox`, `poll` or `webhook`.
    public var delivery: String
    public var webhookEntry: String?
    public var session: String?
    /// Its roles (`decider`); nil: none.
    public var roles: [String]?
    public var chat: ChatServerState
    public init(name: String, kind: String, delivery: String, webhookEntry: String?, session: String?, roles: [String]? = nil, chat: ChatServerState) {
        self.name = name; self.kind = kind; self.delivery = delivery; self.webhookEntry = webhookEntry; self.session = session; self.roles = roles
        self.chat = chat
    }
}

/// The answer to `chat-add` / `chat-token`: the token, this once.
public struct ChatAnswer: Codable, Equatable, Sendable {
    public var name: String
    public var token: String?
    public var chat: ChatServerState
    public init(name: String, token: String?, chat: ChatServerState) { self.name = name; self.token = token; self.chat = chat }
}

// MARK: workspaces

/// What a `workspace-*` request carries. Folders and references are absolute paths (the CLI resolves them).
public struct WorkspaceRequest: Codable, Equatable, Sendable {
    /// The workspace.
    public var name: String?
    /// rename: its new name.
    public var newName: String?
    /// adopt / release: the agent — a sandbox's name or `@mac/SESSION` (release: also the agent's name); reach: one agent of
    /// the workspace by its name (additive).
    public var agent: String?
    /// adopt: the agent's name in the workspace (default: the sandbox's or the session's).
    public var asName: String?
    /// 771 adopt (`--no-token`): no participant is made — the agent stays off chat. Additive.
    public var noToken: Bool?
    /// new / edit: the brief's text (at most 256 KiB).
    public var brief: String?
    /// new: the references (paths or http(s) addresses); edit: added and removed.
    public var refs: [String]?
    public var addRefs: [String]?
    public var removeRefs: [String]?
    /// new: the folders, the first the main one; edit: added, and removed by path.
    public var folders: [WorkspaceFolder]?
    public var addFolders: [WorkspaceFolder]?
    /// 790a edit: keep these agents running (`--keep-agent NAME`) / stop keeping them (`--no-keep-agent NAME`). Additive.
    public var keepAgents: [String]?
    public var unkeepAgents: [String]?
    /// 803 edit: its No-fence Claude Code workers start with their permissions bypassed (true) or not (false)
    /// (`--worker-bypass on|off`; `defaults.workerBypass`). Additive: an older daemon ignores it.
    public var workerBypass: Bool?
    public var removeFolders: [String]?
    /// new: link this existing room as the main one instead of making one (nothing is posted there).
    public var room: String?
    /// new: no room, even with chat on.
    public var noRoom: Bool?
    /// edit: make the main room now (chat on and ready).
    public var makeRoom: Bool?
    /// new: made from a doz_project.yaml — its path, and its network preset.
    public var project: String?
    public var network: String?
    /// 775 new: sites every agent of the workspace may reach on top of its network preset (`--site HOST`; a preset's own —
    /// remotion-video's remotion.media). Additive.
    public var sites: [String]?
    /// new: agents adopted at once.
    public var adopt: [String]?
    /// ls: only the loose agents.
    public var loose: Bool?
    /// show: the brief's text too.
    public var withBrief: Bool?
    /// new / edit: the bot that manages it (one at most), and its isolation (`fenced` — the default —, `vm`, or `unfenced`,
    /// only when named); edit: `noManager` removes it.
    public var manager: String?
    public var managerIsolation: String?
    public var noManager: Bool?
    /// log: entries at or after.
    public var since: Date?
    /// log: one page, newest first — at most `limit` entries (1–500; 200 when only `before` is given) ending before the line at
    /// `before` (a page's `first`). Either one makes the answer a `WorkspaceLogPage`. Additive: an older daemon ignores them.
    public var before: Int?
    public var limit: Int?
    /// edit: the brief's sha256 as the editor last read it — a brief changed since is refused, nothing written (the
    /// dashboard's Save, `--if-brief SHA`). Additive: an older daemon ignores it.
    public var ifBrief: String?
    /// new: the default isolation of its new workers (`defaults.isolation`): `fenced` or `vm` — never unfenced by default.
    /// Additive.
    public var workerIsolation: String?
    /// new: make `<projects_dir>/NAME` (0700, when it is missing) and use it as the main folder. Additive.
    public var newFolder: Bool?
    /// start: refuse an unfenced manager unless `unfencedConfirmed` — the person confirmed that it acts as them (the
    /// dashboard sets both; the CLI sets neither). Additive: an older daemon ignores them.
    public var confirmRequired: Bool?
    public var unfencedConfirmed: Bool?
    /// lifecycle-plan: the verb looked at (`WorkspaceVerb`). Additive.
    public var verb: String?
    /// stop … delete: the plan's `sha` as the person saw it — a plan changed since is refused, nothing done. Additive.
    public var ifPlan: String?
    /// archive, delete: remove the sandboxes Dozable made for it, a template of each first unless `keepTemplates` is false;
    /// delete: move its folders to the Bin. Nothing on disk goes without them. Additive.
    public var removeSandboxes: Bool?
    public var keepTemplates: Bool?
    public var binFolders: Bool?
    /// archive, delete with `confirmRequired` (the dashboard's): the name as the person typed it — the daemon refuses
    /// another. Additive.
    public var confirm: String?
    /// runs, run-archive: the run (`YYYY-MM-DD-N`). Additive.
    public var run: String?
    /// finish, archive: no evidence archive is written (`--no-archive`). Additive.
    public var noArchive: Bool?
    /// 776, finish (as `doz workspace down W --purge` of a workspace made without a space file): its lasting identities
    /// retired too — each one's kept memory copied into the store's archive and hash-checked, then removed. Additive.
    public var purge: Bool?
    /// run-chat: the room of the run. Additive.
    public var runRoom: String?
    /// state: the reader may not see the sessions on this Mac (another computer while `serve.mac_sessions` is off) — set by
    /// the dashboard's server, never by a browser. Additive.
    public var macSessionsHidden: Bool?
    /// state: an open ask's question is not shown to the reader (another computer while `serve.chat` is off), and asks are
    /// not answered where it is (another computer) — both set by the dashboard's server, never by a browser. Additive.
    public var askTextHidden: Bool?
    public var asksAnsweredElsewhere: Bool?
    /// state (751): the answer also carries each agent's condition (`SpaceState.agentConditions`) — the CLI's `--json`
    /// asks for it; the dashboard does not (its document stays exactly the editor's). Additive.
    public var withConditions: Bool?
    /// space-save: the space file's new text (at most 256 KiB), and the sha256 of the file as the editor read it. Additive.
    public var text: String?
    public var ifMatch: String?
    /// new: workers declared now, each by its task (`--worker TASK`, repeatable) — recorded while it is setting up and started by
    /// `workspace-start` with the workspace's default isolation. Additive: an older daemon ignores it.
    public var workers: [String]?
    /// stop: the manager alone (`doz workspace manager stop W`, the old meaning of stop); nil or false: every agent's process
    /// ends (`doz workspace stop W`). Additive: an older daemon ignores it and stops the manager alone.
    public var managerOnly: Bool?
    /// 765, run: the goal (nil: the brief), what started it (`KIND` or `KIND:REF` — given, brief, run, ask, schedule), the
    /// run it follows, and `noStart` (open the run, start nothing). reopen: `noRun` (up --no-run of a space that is down —
    /// live again, no run opened). Additive: an older daemon ignores them.
    public var goal: String?
    public var source: String?
    public var follows: String?
    public var noStart: Bool?
    public var noRun: Bool?
    /// 766, the work description: an addendum's text (retro --propose, edit --addendum), a proposal's id and `decision`
    /// (`apply` or `decline`). The run is `run`. Additive: an older daemon refuses the operation it does not know.
    public var addendum: String?
    public var proposal: String?
    public var decision: String?
    /// 767, the run journal: what to read, write or follow. Additive: an older daemon refuses the operation it does not know.
    public var journal: WorkspaceJournalRequest?
    /// FEEDS: the routes, a dry run, or the test door's notice (`workspace-feeds`, `-feeds-emit`). Additive.
    public var feeds: FeedsRequest?
    /// 782, new: the room made under another name (nil: the workspace's), and the bots or people invited to it as you when it
    /// is made (`doz workspace new --room-name R --invite NAME`). Additive: an older daemon ignores them.
    public var roomName: String?
    public var invite: [String]?

    public init(name: String? = nil) { self.name = name }
}

/// FEEDS: `doz workspace feeds W` — `dryRun` with `kind` and `severity` (where one notice would go), or `emit` (a notice of
/// that kind from the `test` feed) with `severity`, `dedupe`, `to`, `text` and `actionCommand`.
public struct FeedsRequest: Codable, Equatable, Sendable {
    public var dryRun: Bool?
    public var emit: String?
    public var kind: String?
    public var severity: String?
    public var dedupe: String?
    public var to: String?
    public var text: String?
    public var actionCommand: String?
    public init() {}
}

/// 767: `workspace-journal` (`run`, or `after` + `kind`), `-journal-add` (`kind`, `text`, `data`, `refs`, `attach`,
/// `attachRef`, `supersedes`) and `-journal-follow` (`after` or `afterWseq`, `untilFinish`). Paths are absolute.
public struct WorkspaceJournalRequest: Codable, Equatable, Sendable {
    public var run: String?
    public var kind: String?
    public var text: String?
    public var data: JSONValue?
    public var refs: [String]?
    public var attach: [String]?
    public var attachRef: [String]?
    public var supersedes: Int?
    public var after: String?
    public var afterWseq: Int64?
    public var untilFinish: Bool?
    public init() {}
}

/// `workspace-ls`: each workspace, then every sandbox and session on this Mac in none.
public struct WorkspaceListing: Codable, Equatable, Sendable {
    public var workspaces: [WorkspaceRow]
    public var loose: [LooseAgent]
    public init(workspaces: [WorkspaceRow], loose: [LooseAgent]) { self.workspaces = workspaces; self.loose = loose }
}

public struct WorkspaceRow: Codable, Equatable, Sendable {
    public var name: String
    /// `WorkspaceState`'s words.
    public var state: String
    /// Who drives it: `you`.
    public var driver: String
    public var agents: Int
    /// The main room in the chat server (nil: none).
    public var room: String?
    /// Its manager (nil: none — you drive).
    public var manager: WorkspaceManagerRow?
    /// The agents whose program is working now, by name — from what the daemon already holds (never a guest call); nil when
    /// answered in-process (no daemon: nothing is known). Additive; `--json` only.
    public var working: [String]?
    /// Its folders' paths, the main one first (nil: none). Additive; `--json` only (the dashboard's Home shows them).
    public var folders: [String]?
    /// The places of its agents that have not ended, as a person types them (`wsa`, `@mac/wsu`; nil: none) — so a sandbox's or
    /// a session's page knows its workspace. Additive; `--json` only.
    public var places: [String]?
    /// The space file that made it (its name) and whether it is up — from the record's `space` (the file is never opened;
    /// nil: made without one). Additive; `--json` only (Home and the sidebar draw its picture, or a plain tile with none).
    public var space: WorkspaceRowSpace?
    /// 762 (F1b): how long what it holds lives (`SpaceRecordRef.lifetime(of:)`): `runs` or `standing`. Additive; `--json` only.
    public var lifetime: String?
    /// When its log's last line was written (nil: no log yet) — one block of the log read backwards per workspace, never a
    /// guest call. Additive; `--json` only (the dashboard's Workspaces page shows and sorts by it).
    public var lastAt: Date?
    /// 764: the short form of `state --json`'s conditions — `allocated`, `hot` (its value only), `run`. Additive; `--json` only.
    public var conditions: WorkspaceRowConditions?
    /// 792: the workspace group it is a member of (derived from the groups' records). Additive.
    public var group: String?
    public init(name: String, state: String, driver: String, agents: Int, room: String?, manager: WorkspaceManagerRow? = nil,
                working: [String]? = nil, folders: [String]? = nil, places: [String]? = nil, space: WorkspaceRowSpace? = nil,
                lastAt: Date? = nil) {
        self.name = name; self.state = state; self.driver = driver; self.agents = agents; self.room = room; self.manager = manager
        self.working = working; self.folders = folders; self.places = places; self.space = space; self.lastAt = lastAt
    }
}

/// A workspace row's space file: its name (`sp.space.yaml`) and up (the last up later than the last down).
public struct WorkspaceRowSpace: Codable, Equatable, Sendable {
    public var file: String
    public var up: Bool
    public init(file: String, up: Bool) { self.file = file; self.up = up }
    /// From the record's reference (nil: none, or one that names no file).
    public static func of(_ rec: WorkspaceRecord) -> WorkspaceRowSpace? {
        guard let ref = SpaceRecordRef.of(rec), let file = ref.file else { return nil }
        return WorkspaceRowSpace(file: file, up: ref.isUp)
    }
}

/// A workspace's manager as `ls` shows it: `manager mira (fenced)`, or `(unfenced · acts as you)`.
public struct WorkspaceManagerRow: Codable, Equatable, Sendable {
    public var bot: String
    public var isolation: String
    /// An unfenced manager acts as you — said wherever it shows.
    public var actsAsYou: Bool
    /// Its session's or sandbox's state (`running`, `ended`, `not started`, a phase).
    public var state: String
    public init(bot: String, isolation: String, actsAsYou: Bool, state: String) {
        self.bot = bot; self.isolation = isolation; self.actsAsYou = actsAsYou; self.state = state
    }
    /// `mira (fenced)`, `otto (unfenced · acts as you)`.
    public var words: String { "\(bot) (\(isolation)\(actsAsYou ? " · acts as you" : ""))" }
}

/// A sandbox or a session on this Mac in no workspace.
public struct LooseAgent: Codable, Equatable, Sendable {
    /// As a person types it: the sandbox's name, or `@mac/SESSION`.
    public var name: String
    /// `sandbox` or `mac`.
    public var kind: String
    /// A sandbox's phase, or a session's state (`running`, `ended`, `gone`).
    public var state: String
    public init(name: String, kind: String, state: String) { self.name = name; self.kind = kind; self.state = state }
}

/// One agent of a workspace as it is now.
public struct WorkspaceAgentRow: Codable, Equatable, Sendable {
    public var name: String
    public var role: String
    /// As a person types it: `wsa`, `@mac/wsu`.
    public var place: String
    /// A sandbox's phase; a session's `running`, `ended`, or `gone` (its record was pruned or its sandbox deleted).
    public var state: String
    public var startedAt: Date
    /// The Agent / Bot it is (nil: none), its isolation (a manager's or a worker's), and whether it acts as you (an unfenced
    /// manager or worker).
    public var bot: String?
    public var isolation: String?
    public var actsAsYou: Bool?
    /// A worker's task (nil: not a worker), and what isolates it, as a person reads it (`WorkerLaunch.control`).
    public var task: String?
    public var control: String?
    /// What its program is doing now — `working`, `idle`, `blocked` or `error` (`WorkspaceState.activity`) — from what the
    /// daemon already holds, never a guest call; nil when not running, or answered in-process. Additive; `--json` only.
    public var activity: String?
    /// Who brought it in (`you` or `doz`), and a sandbox place's session (a worker sharing a sandbox; `place` names only the
    /// sandbox). Additive; `--json` only.
    public var startedBy: String?
    public var session: String?
    /// 776: who owns its identity — `workspace` (lasting) or `run`. Additive.
    public var lifetime: String?
    /// 790a: kept running (an agent on this Mac): its state and counts. Additive.
    public var keep: MacKeepRow? = nil
    /// 790b: an agent on this Mac — left in an older login; its start-at-login consent (needed, given, the line and command).
    public var oldLogin: Bool? = nil
    public var consentNeeded: Bool? = nil
    public var consent: StartConsent.Record? = nil
    public var consentQuestion: String? = nil
    public var consentCommand: String? = nil
    /// 792: the helpers it directs (`doz helper promote`). Additive.
    public var directs: [String]? = nil
    /// 803: an agent on this Mac whose session's own argv bypasses its permissions (its session's record) — marked wherever
    /// it shows. Additive.
    public var bypassed: Bool? = nil
    public init(name: String, role: String, place: String, state: String, startedAt: Date, bot: String? = nil, isolation: String? = nil,
                actsAsYou: Bool? = nil, task: String? = nil, control: String? = nil, activity: String? = nil, startedBy: String? = nil,
                session: String? = nil) {
        self.name = name; self.role = role; self.place = place; self.state = state; self.startedAt = startedAt
        self.bot = bot; self.isolation = isolation; self.actsAsYou = actsAsYou; self.task = task; self.control = control
        self.activity = activity; self.startedBy = startedBy; self.session = session
    }
}

/// `workspace-start`: what happened — the brief posted now (`kickedOff`; false on a start after a stop), the manager and
/// its session or sandbox (nil: none — you drive), and what to know next.
public struct WorkspaceStarted: Codable, Equatable, Sendable {
    public var name: String
    public var kickedOff: Bool
    public var manager: String?
    public var isolation: String?
    public var session: String?
    /// The manager was already running (nothing started).
    public var alreadyRunning: Bool?
    public var notes: [String]?
    public var workspace: WorkspaceDetail
    /// The workers declared at `new` this start started, by name (nil: none). Additive.
    public var workers: [String]?
    /// 762 (F2): the agents a stop (or a sleep) had left down that this start brought back, by name (nil: none). Additive.
    public var woke: [String]?
    /// `WorkspaceStarted`, schema 1 (additive: an older daemon's answer has neither).
    public var kind: String?
    public var schema: Int?
    public init(name: String, kickedOff: Bool, manager: String? = nil, isolation: String? = nil, session: String? = nil,
                alreadyRunning: Bool? = nil, notes: [String]? = nil, workspace: WorkspaceDetail) {
        kind = "WorkspaceStarted"; schema = 1
        self.name = name; self.kickedOff = kickedOff; self.manager = manager; self.isolation = isolation; self.session = session
        self.alreadyRunning = alreadyRunning; self.notes = notes; self.workspace = workspace
    }
}

/// `workspace-stop`: whether a manager was stopped (false: nothing was running), and the workspace as it is now.
public struct WorkspaceStopped: Codable, Equatable, Sendable {
    public var name: String
    public var stopped: Bool
    public var manager: String?
    public var notes: [String]?
    public var workspace: WorkspaceDetail
    public init(name: String, stopped: Bool, manager: String? = nil, notes: [String]? = nil, workspace: WorkspaceDetail) {
        self.name = name; self.stopped = stopped; self.manager = manager; self.notes = notes; self.workspace = workspace
    }
}

/// One agent's part of a lifecycle verb: whether it reached its target, and what happened.
public struct WorkspaceAgentResult: Codable, Equatable, Sendable {
    public var name: String
    public var ok: Bool
    public var text: String
    public init(name: String, ok: Bool, text: String) { self.name = name; self.ok = ok; self.text = text }
}

/// A lifecycle verb's answer: each agent's result, what to know, and the workspace as it is now (nil: deleted).
public struct WorkspaceChanged: Codable, Equatable, Sendable {
    public var name: String
    public var verb: String
    public var results: [WorkspaceAgentResult]
    /// Archive and delete with `--remove-sandboxes --keep-templates`: sandbox → the template kept.
    public var templates: [String: String]?
    /// Delete with `--bin-folders`: the folders moved to the Bin.
    public var binned: [String]?
    /// Delete with `--bin-folders`: the folders KEPT, each with why (`WorkspaceLifecycle.binDecision`: only a folder the
    /// workspace made goes). Additive (759).
    public var keptFolders: [WorkspaceLifecycleItem]?
    public var notes: [String]?
    public var workspace: WorkspaceDetail?
    /// Finish, archive: the run closed, its archive (relative to the store) and its manifest's sha256 — or why it could not
    /// be written (the verb still did everything else; `doz workspace runs W --archive RUN` writes it again). Additive.
    public var run: String?
    public var archive: String?
    public var archiveSHA256: String?
    public var archiveProblem: String?
    /// Finish (and down, which is finish): `WorkspaceFinish`, schema 1, with what it removed and what it kept — folders by
    /// their absolute path, rooms `room/NAME`, agents `agent/NAME`, sandboxes `sandbox/NAME` (`WorkspaceFinishInventory`).
    /// Additive.
    public var kind: String?
    public var schema: Int?
    public var removed: [String]?
    public var kept: [String]?
    /// 762 (F7): the person's folders the finish never touched (not its own) — still in `kept` (the `--json` contract), said
    /// apart in the text. Additive.
    public var untouched: [String]?
    /// 776, `down --purge`: the lasting identities retired, their memory removed after its copy verified (`agent/NAME`).
    /// Additive.
    public var purged: [String]?
    public init(name: String, verb: String, results: [WorkspaceAgentResult], templates: [String: String]? = nil, binned: [String]? = nil,
                notes: [String]? = nil, workspace: WorkspaceDetail?) {
        self.name = name; self.verb = verb; self.results = results; self.templates = templates; self.binned = binned; self.notes = notes
        self.workspace = workspace
    }
}

/// `workspace-show` and the answer to every change: the record, its derived state and its agents as they are now.
public struct WorkspaceDetail: Codable, Equatable, Sendable {
    public var name: String
    public var state: String
    public var driver: String
    public var createdAt: Date
    /// 791e: its services (`doz service ls --in W`): name, state, port, health, the folder each runs from. nil: none.
    public var services: [ServiceRow]? = nil
    /// 791f: its schedules (`doz schedule ls --in W`): to whom, when, quiet hours and zone, the last outcome, the next. nil: none.
    public var schedules: [ScheduleRow]? = nil
    public var brief: WorkspaceBrief
    /// The brief's text (`show --brief`, and the answer to new).
    public var briefText: String?
    public var folders: [WorkspaceFolder]
    public var rooms: [WorkspaceRoom]
    public var agents: [WorkspaceAgentRow]
    public var defaults: WorkspaceDefaults
    public var flags: WorkspaceFlags
    public var origin: WorkspaceOrigin
    /// What the person may want to know or do next (a brief not posted, the command to post it, …).
    public var notes: [String]?
    /// FEEDS: the owner's Needs you from the feeds — the last day's critical notices (the daemon's memory). Additive.
    public var needsYou: [FeedNeedsYou]?
    /// `workspace-show` while it is setting up: what the set-up check would refuse now (never reading the keychain — a locked
    /// one shows only at the start). Additive; nil otherwise.
    public var gaps: [WorkspaceSetupCheck.Gap]?
    /// Made by a space file: which, whether it is up, its run and times, and where its brief is. Additive.
    public var space: SpaceShown?
    /// The workers declared at `new` and not started yet (`doz workspace start` starts them; nil: none). Additive.
    public var declaredWorkers: [WorkspaceDeclaredWorker]?
    /// 762 (F1b): how long what it holds lives (`SpaceRecordRef.lifetime(of:)`): a space file's `x-dozable.lifetime` as
    /// recorded at up (`runs` when it says none), `standing` for one made without a space file. Additive.
    public var lifetime: String?
    /// 776: its identities — those with a session (`agents`) and the lasting ones kept with none. Additive.
    public var identities: [WorkspaceIdentityRow]?
    /// `Workspace`, schema 1 (additive: an older daemon's answer has neither).
    public var kind: String?
    public var schema: Int?
    /// `new` / `adopt` with `--request-id`: this is the first answer to that id, given again — nothing was done now. Additive.
    public var replayed: Bool?
    public init(name: String, state: String, driver: String, createdAt: Date, brief: WorkspaceBrief, briefText: String? = nil,
                folders: [WorkspaceFolder], rooms: [WorkspaceRoom], agents: [WorkspaceAgentRow], defaults: WorkspaceDefaults,
                flags: WorkspaceFlags, origin: WorkspaceOrigin, notes: [String]? = nil, gaps: [WorkspaceSetupCheck.Gap]? = nil) {
        kind = "Workspace"; schema = 1
        self.name = name; self.state = state; self.driver = driver; self.createdAt = createdAt; self.brief = brief
        self.briefText = briefText; self.folders = folders; self.rooms = rooms; self.agents = agents; self.defaults = defaults
        self.flags = flags; self.origin = origin; self.notes = notes; self.gaps = gaps
    }
}

// MARK: Agents / Bots

/// What a `bot-*` request carries. Never a token: no CLI option takes one, and a new one is made by the daemon.
public struct BotRequest: Codable, Equatable, Sendable {
    public var name: String?
    /// new / adopt: the agent program (`claude-code`, `codex`, …).
    public var agent: String?
    public var model: String?
    /// An account of the store, or `mac`.
    public var account: String?
    public var avatar: String?
    /// `vm`, `fenced`, `unfenced` or `elsewhere` (new / adopt: fenced when not given).
    public var isolation: String?
    /// `inbox`, `poll` or `webhook` (new: poll when not given; adopt: as the participant is when not given).
    public var deliver: String?
    public var webhookEntry: String?
    public var session: String?
    public var skills: [String]?
    /// The instructions' text (at most 256 KiB, UTF-8) — the CLI reads the file.
    public var instructions: String?
    /// ls: only the retired bots.
    public var retired: Bool?
    /// show: the instructions' text too (`BotDetail.instructionsText`; `doz bot show NAME --instructions`, the dashboard).
    public var withInstructions: Bool?
    /// Only what keeps the token held (the dashboard sets it on every change; the CLI never does): anything that would make a
    /// token to show once — new or adopt elsewhere, a new token for a bot elsewhere, set to or from elsewhere — is refused
    /// before the keychain or the chat server is touched. An older daemon ignores it (the dashboard drops a token anyway).
    public var heldOnly: Bool?

    public init(name: String? = nil) { self.name = name }
}

/// `bot-ls`.
public struct BotListing: Codable, Equatable, Sendable {
    public var bots: [BotRow]
    public init(bots: [BotRow]) { self.bots = bots }
}

public struct BotRow: Codable, Equatable, Sendable {
    public var name: String
    public var agent: String
    public var model: String?
    public var isolation: String
    public var kind: String
    /// How the chat server reaches it: `inbox`, `poll` or `webhook`.
    public var deliver: String
    /// Whether it is a participant in chat now.
    public var inChat: Bool
    /// The workspaces it manages, and the one where its manager runs now (nil: none).
    public var manages: [String]
    public var running: String?
    public var retiredAt: Date?
    /// The workspace it works in now, as a worker (nil: none).
    public var worksIn: String?
    /// Additive: its avatar, its account, and who keeps its token (`dozable`, `elsewhere`, `none`) — never a fingerprint here.
    public var avatar: String?
    public var account: String?
    public var tokenKeeper: String?
    public init(name: String, agent: String, model: String?, isolation: String, kind: String, deliver: String, inChat: Bool, manages: [String],
                running: String? = nil, retiredAt: Date?, worksIn: String? = nil, avatar: String? = nil, account: String? = nil,
                tokenKeeper: String? = nil) {
        self.name = name; self.agent = agent; self.model = model; self.isolation = isolation; self.kind = kind; self.deliver = deliver
        self.inChat = inChat; self.manages = manages; self.running = running; self.retiredAt = retiredAt; self.worksIn = worksIn
        self.avatar = avatar; self.account = account; self.tokenKeeper = tokenKeeper
    }
}

/// `bot-show` and the answer to every change: the record as it is now — its token's state, never the token.
public struct BotDetail: Codable, Equatable, Sendable {
    public var name: String
    public var createdAt: Date
    public var origin: String
    public var agent: String
    public var model: String?
    public var account: String?
    public var avatar: String?
    public var isolation: BotIsolation
    public var kind: String
    public var deliver: String
    public var webhookEntry: String?
    public var session: String?
    public var skills: [String]
    public var instructions: BotInstructions?
    public var token: BotTokenState
    public var retiredAt: Date?
    /// Whether it is a participant in chat now.
    public var inChat: Bool
    /// The workspaces it is an agent of, and the ones it manages.
    public var workspaces: [String]
    public var manages: [String]
    /// The workspace where its manager runs now (nil: none).
    public var running: String?
    /// The workspace it works in now, as a worker (nil: none).
    public var worksIn: String?
    /// Its rooms, as the chat server says them (the CLI asks over your socket while chat runs; nil: not asked).
    public var rooms: [String]?
    /// What the person may want to know or do next.
    public var notes: [String]?
    /// The instructions' text (UTF-8, at most 256 KiB), only when asked (`BotRequest.withInstructions`). Your prose — never a
    /// credential.
    public var instructionsText: String?
    /// Its ceiling: per permission the most it may ever be (`ask` or `never`; nil: none set — `doz bot ceiling`). Additive.
    public var ceilingAnswers: [String: String]?
    /// Its role in each workspace it is a live agent of (the workspace's record gives it: `manager`, `worker`). Additive.
    public var roles: [String: String]?
    /// 791n: where it was continued from (`origin` `continued`). Additive.
    public var continuedFrom: BotContinuedFrom?
    /// 791n: its newest move into Dozable (`doz agent new NAME --from …`) — live while it runs. Additive.
    public var move: AgentMove?

    public init(_ r: BotRecord, inChat: Bool, workspaces: [String], manages: [String], notes: [String]? = nil) {
        name = r.name; createdAt = r.createdAt; origin = r.origin; agent = r.agent; model = r.model; account = r.account; avatar = r.avatar
        isolation = r.isolation; kind = r.kind; deliver = r.deliver; webhookEntry = r.webhookEntry; session = r.session; skills = r.skills
        instructions = r.instructions; token = r.token; retiredAt = r.retiredAt; ceilingAnswers = r.ceilingAnswers; continuedFrom = r.continuedFrom
        self.inChat = inChat; self.workspaces = workspaces; self.manages = manages; self.notes = notes
    }
}

/// The answer to `bot-new`, `-set`, `-retire`, `-adopt` and `-token`. `oneTimeToken`: a bot elsewhere's new token, this
/// once, over the daemon's socket only — the CLI writes it to the terminal or a new file and drops it before any `--json`.
public struct BotChange: Codable, Equatable, Sendable {
    public var bot: BotDetail
    public var oneTimeToken: String?
    public init(bot: BotDetail, oneTimeToken: String? = nil) { self.bot = bot; self.oneTimeToken = oneTimeToken }
}

// MARK: workers

/// What a `worker-*` request carries. Never a token: a worker's is made by the daemon (or is its bot's own).
public struct WorkerRequest: Codable, Equatable, Sendable {
    /// The workspace.
    public var workspace: String?
    /// add: its name (nil: the first free `botN`, or the bot's); end: the worker.
    public var name: String?
    /// add: the agent program (`claude-code` — the default — or `codex`); not with `fromBot`.
    public var agent: String?
    /// add: what it is to do (its START; the record keeps it).
    public var task: String?
    /// add: `fenced` (the default), `vm`, or `unfenced` (only when named).
    public var isolation: String?
    /// add: a running sandbox of this workspace to run in (an adopted agent's or another worker's — never the manager's).
    public var sandbox: String?
    /// add: its session's name on this Mac (default `W-NAME`).
    public var session: String?
    /// add: a new sandbox's size (vm only).
    public var cpus: Int?
    public var memory: String?
    /// add: the bot it is (its identity, token and skills).
    public var fromBot: String?
    /// add: other rooms of the workspace it is invited to, by label (it is always in the main room).
    public var rooms: [String]?
    /// add: more tools a fenced Claude Code worker may use without asking.
    public var allowTools: [String]?
    /// add: `standard` (nil: as today) or `bypass` — its own argv bypasses its permissions, marked wherever it shows. Additive.
    public var permissionMode: String?
    /// add: a new sandbox's name (vm only; default `W-NAME`) — a space file's `<space>-<sandbox>`. Additive.
    public var newSandbox: String?
    /// add: 774: the declared place it runs in (a space file's place, by name) — recorded on the agent. Additive.
    public var placeName: String?
    /// 790a add: keep it running — its program on this Mac is restarted when it dies (not for a Sandbox). Additive.
    public var keep: Bool?
    /// 821 add: Chrome may run in its fence (`--chrome`; a fenced worker only). Additive.
    public var chrome: Bool?
    /// 822 add: any port of this Mac's loopback but Dozable's own (`--any-local-port`; a fenced worker only). Additive.
    public var anyLocalPort: Bool?
    /// 928 add: its space file's `remote_control` (a worker on this Mac): recorded on the agent, it wins over the settings at
    /// each start. nil: the settings decide. Additive.
    public var remoteControl: Bool?
    /// end: delete its place too (its session's record, or its own sandbox).
    public var rm: Bool?
    /// ls: ended workers too.
    public var all: Bool?

    public init(workspace: String? = nil, name: String? = nil) { self.workspace = workspace; self.name = name }
}

/// One agent of a workspace as `doz worker ls` shows it.
public struct WorkerRow: Codable, Equatable, Sendable {
    public var name: String
    /// `manager`, `adopted` or `worker`.
    public var role: String
    public var bot: String?
    /// As a person types it: a sandbox's name, `@mac/SESSION`.
    public var place: String
    /// `fenced`, `vm`, `unfenced` (nil: an adopted agent's is its own).
    public var isolation: String?
    /// What isolates it: `proxy · placeholders · guard`, … (`WorkerLaunch.control`).
    public var control: String
    /// Its network permissions (a preset's name, or `—`).
    public var network: String
    /// `running`, `starting`, `ended`, a sandbox's phase, …
    public var state: String
    public var task: String?
    public var actsAsYou: Bool?
    /// The sandbox it shares with other agents of the workspace (they can read each other's placeholders).
    public var shares: String?
    /// Its condition as `doz workspace state --json` gives it (`AgentCondition.all`: `running`, `not-started`, …; `unknown`
    /// with no daemon). Additive.
    public var condition: String?
    /// Declared at `doz workspace new --worker` and not started yet: `doz workspace start` starts it. Additive.
    public var declared: Bool?
    /// 776: who owns its identity — `workspace` (lasting) or `run`. Additive.
    public var lifetime: String?
    public init(name: String, role: String, bot: String?, place: String, isolation: String?, control: String, network: String, state: String,
                task: String?, actsAsYou: Bool?, shares: String?, condition: String? = nil, declared: Bool? = nil) {
        self.name = name; self.role = role; self.bot = bot; self.place = place; self.isolation = isolation; self.control = control
        self.network = network; self.state = state; self.task = task; self.actsAsYou = actsAsYou; self.shares = shares
        self.condition = condition; self.declared = declared
    }
}

/// `worker-ls`: every agent of the workspace (ended workers only when asked), then the workers declared at `new` and not
/// started yet.
public struct WorkerListing: Codable, Equatable, Sendable {
    /// `WorkerListing`, schema 1 (additive: an older daemon's answer has neither).
    public var kind: String?
    public var schema: Int?
    public var workspace: String
    public var agents: [WorkerRow]
    /// 776: every identity of the workspace — those with a session (the rows above) and the lasting ones whose session
    /// ended (kept, with their memory). Additive.
    public var identities: [WorkspaceIdentityRow]?
    public init(workspace: String, agents: [WorkerRow]) {
        kind = "WorkerListing"; schema = 1
        self.workspace = workspace; self.agents = agents
    }
}

/// `worker-add`: the worker as it runs now, and what to know.
public struct WorkerAdded: Codable, Equatable, Sendable {
    public var workspace: String
    public var worker: WorkerRow
    /// Its session (on this Mac, or in its sandbox) and its sandbox (nil: on this Mac).
    public var session: String
    public var sandbox: String?
    public var notes: [String]?
    /// `--request-id`: the first answer to that id, given again — nothing was added now. Additive.
    public var replayed: Bool?
    /// 776: the identity it runs as — who owns it (`lifetime`), its memory and when its token was issued. Additive.
    public var identity: WorkspaceIdentityRow?
    public init(workspace: String, worker: WorkerRow, session: String, sandbox: String?, notes: [String]?) {
        self.workspace = workspace; self.worker = worker; self.session = session; self.sandbox = sandbox; self.notes = notes
    }
}

/// `worker-end`: what was ended and what was kept.
public struct WorkerEnded: Codable, Equatable, Sendable {
    public var workspace: String
    public var name: String
    /// Its place was deleted (`--rm`).
    public var removed: Bool
    public var notes: [String]?
    public init(workspace: String, name: String, removed: Bool, notes: [String]?) {
        self.workspace = workspace; self.name = name; self.removed = removed; self.notes = notes
    }
}

/// `chat-room-*`'s arguments.
/// An ask's answer to one question (`chat-decide`'s `answers`).
public struct ChatAskAnswerItem: Codable, Equatable, Sendable {
    public var questionId: String
    public var options: [String]?
    public var text: String?
    public var skipped: Bool?
    public init(questionId: String, options: [String]? = nil, text: String? = nil, skipped: Bool? = nil) {
        self.questionId = questionId; self.options = options; self.text = text; self.skipped = skipped
    }
}

/// `chat-ask`, `chat-decide`, `chat-withdraw`, `chat-asks`. `ask`: `#N`, or the start of its msg_id. A decision is exactly
/// one of `answers`, `decline` (with `text` as the reason), `option` (with `text`: the reference's 0.15 form) or `reply`
/// (a person's words: an option, its letter or label, decline, or a free-text answer — `ChatAskReply`). `actionID` (a
/// lower-case v4 UUID; made when missing) makes the change once: the ask's msg_id, a decision's `X-Chat-Id`.
public struct ChatAskRequest: Codable, Equatable, Sendable {
    public var room: String?
    public var ask: String?
    /// `chat-ask`: the question (the ask's title, and the question of a one-question ask) and the ask object as the
    /// protocol takes it (`questions`, `deciders`, `reason`, `expires_at`, `about`, …) — checked by the chat server.
    public var question: String?
    public var spec: JSONValue?
    public var answers: [ChatAskAnswerItem]?
    public var decline: Bool?
    public var text: String?
    public var option: String?
    public var reply: String?
    public var actionID: String?
    public init(room: String? = nil, ask: String? = nil) { self.room = room; self.ask = ask }
}

/// What `chat-ask`, `chat-decide` and `chat-withdraw` did. `state`: asked, decided, withdrawn, or duplicate (the same
/// `actionID` again: nothing new done). `summary`: the decision in one line. Never the server's raw message.
public struct ChatAskOutcome: Codable, Equatable, Sendable {
    public var room: String
    /// `#N`, or the first 8 of its msg_id.
    public var ask: String
    public var msgId: String
    public var state: String
    public var deciders: [String]?
    public var askState: String?
    public var summary: String?
    public var decidedBy: String?
    public init(room: String, ask: String, msgId: String, state: String) { self.room = room; self.ask = ask; self.msgId = msgId; self.state = state }
}

/// One open ask, as `chat-asks` lists it.
public struct OpenAsk: Codable, Equatable, Sendable {
    public var room: String
    public var msgId: String
    public var number: Int?
    public var from: String
    /// Seconds since 1970.
    public var at: Double
    public var title: String
    /// The one question's text, or the title for several questions.
    public var question: String
    public var reason: String?
    /// The one question's option labels ([] for several questions or several options at once).
    public var options: [String]
    public var questions: Int
    public var multi: Bool
    public var freeText: Bool
    public var deciders: [String]
    public var expiresAt: String?
    public var noDecider: Bool?
    public init(room: String, msgId: String, from: String, at: Double, title: String, question: String, options: [String], questions: Int,
                multi: Bool, freeText: Bool, deciders: [String]) {
        self.room = room; self.msgId = msgId; self.from = from; self.at = at; self.title = title; self.question = question
        self.options = options; self.questions = questions; self.multi = multi; self.freeText = freeText; self.deciders = deciders
    }
    /// `#N`, or the first 8 of its msg_id.
    public var label: String { (number ?? 0) > 0 ? "#\(number!)" : String(msgId.prefix(8)) }
}

public struct ChatAsksListing: Codable, Equatable, Sendable {
    public var asks: [OpenAsk]
    public init(asks: [OpenAsk]) { self.asks = asks }
}

public struct ChatRoomRequest: Codable, Equatable, Sendable {
    public var room: String
    /// plan: `archive` or `rm`.
    public var verb: String?
    /// The plan's sha as the person saw it: changed since → refused, nothing done.
    public var ifPlan: String?
    /// rm: the name as the person typed it (the daemon checks it).
    public var confirm: String?
    /// A room no workspace owns or links (the CLI only).
    public var loose: Bool?
    public init(room: String, verb: String? = nil) { self.room = room; self.verb = verb }
}

/// What archiving or removing a room would do, and everything that keeps it from being done.
public struct ChatRoomPlan: Codable, Equatable, Sendable {
    public var room: String
    public var verb: String
    public var id: String?
    /// `open`, `closed`, `archived`, `gone` (`RoomState`).
    public var state: String
    /// The workspace that made it (nil: none — a loose room).
    public var owner: String?
    /// Workspaces that link it (never removed while one does).
    public var linkedBy: [String] = []
    /// Its newest seq (nil: not known — no daemon, or chat not ready).
    public var lastSeq: Int64?
    public var messages: Int?
    /// Where its archive goes (archive) or the copy rm relies on: relative to the store, and whether it verifies now.
    public var archive: String?
    public var archiveVerified: Bool?
    /// The run whose archive covers it (rm, when that is the copy).
    public var run: String?
    public var refusals: [String] = []
    public var refusalCode: String?
    /// `yes` (archive) or `typed` (rm: the name).
    public var confirm: String
    public var confirmName: String?
    public var notes: [String] = []
    public var command: String
    public var sha: String = ""
    public init(room: String, verb: String, state: String, confirm: String, command: String) {
        self.room = room; self.verb = verb; self.state = state; self.confirm = confirm; self.command = command
    }
}

/// `chat-room-archive` / `chat-room-rm`'s answer.
public struct ChatRoomChanged: Codable, Equatable, Sendable {
    public var room: String
    public var verb: String
    public var id: String?
    public var archive: String?
    public var tombstone: ChatRoomIndex.Tombstone?
    public var notes: [String] = []
    public init(room: String, verb: String) { self.room = room; self.verb = verb }
}

/// `workspace-run-chat`'s answer: one room's archived messages of a run (oldest first; at most `limit` ending before
/// `before`), and its timesheet.
public struct WorkspaceRunChat: Codable, Equatable, Sendable {
    public struct Message: Codable, Equatable, Sendable {
        public var seq: Int64
        public var from: String
        public var content: String
        public var at: Double?
        /// A recorded change (an archive line, a join); empty: an ordinary message.
        public var kind: String?
    }
    public var workspace: String
    public var run: String
    public var room: String
    public var messages: [Message]
    public var more: Bool
    public var timesheet: String?
}

/// A workspace a space file made, as `show --space` and its page say it: "Defined by FILE" and up or down.
public struct SpaceShown: Codable, Equatable, Sendable {
    /// The space file's name and its path as shown (`~`); the brief's file name and where it is (shown the same way).
    public var file: String
    public var shownPath: String?
    public var up: Bool
    /// The open run, when up.
    public var run: String?
    public var runSince: Date?
    public var upAt: Date?
    public var downAt: Date?
    public var purgedAt: Date?
    public var brief: String?
    public var briefShownPath: String?
    public init(file: String, up: Bool) { self.file = file; self.up = up }

    public static func of(_ rec: WorkspaceRecord) -> SpaceShown? {
        guard let ref = SpaceRecordRef.of(rec) else { return nil }
        var s = SpaceShown(file: ref.file ?? "space file", up: rec.openRun != nil && rec.flags.finishedAt == nil)
        s.shownPath = ref.path.map { DisplayPath.tilde($0) }
        s.run = s.up ? rec.openRun?.id : nil
        s.runSince = s.up ? rec.openRun?.startedAt : nil
        s.upAt = ref.upAt; s.downAt = ref.downAt; s.purgedAt = ref.purgedAt
        if let p = ref.brief?.path, !p.isEmpty {
            s.brief = (p as NSString).lastPathComponent
            s.briefShownPath = DisplayPath.tilde(p)
        }
        return s
    }
}

// MARK: 776 — identities and sessions

/// One identity of a workspace as `doz workspace state W --json` (`identities[]`), `worker add --json` (`identity`) and
/// `worker ls` show it: who an agent is — never its token, never its memory's content.
public struct WorkspaceIdentityRow: Codable, Equatable, Sendable {
    public var name: String
    public var id: String
    /// `manager`, `worker` or `adopted`.
    public var role: String
    /// `claude-code`, `codex`, … (nil: not known).
    public var kind: String?
    /// `workspace` (lasting: kept through its session's end and `down`) or `run` (gone at its session's end or its run's finish).
    public var lifetime: String
    /// Its Agent / Bot (nil: a participant the daemon made for it).
    public var bot: String?
    /// Its default place, as a person types it (`@mac/SESSION`, a sandbox).
    public var place: String
    public var memory: WorkspaceIdentityMemory
    /// When its chat token was issued, and revoked (nil: none issued — an adopted agent's, or a bot's own is the bot's).
    public var token: WorkspaceIdentityToken?
    /// It has a session now (pending, running, stopped or asleep — not ended).
    public var hasSession: Bool
    public init(name: String, id: String, role: String, kind: String?, lifetime: String, bot: String?, place: String,
                memory: WorkspaceIdentityMemory, token: WorkspaceIdentityToken?, hasSession: Bool) {
        self.name = name; self.id = id; self.role = role; self.kind = kind; self.lifetime = lifetime; self.bot = bot; self.place = place
        self.memory = memory; self.token = token; self.hasSession = hasSession
    }
}

/// An identity's kept memory: whether the store holds a copy, how many files and bytes, and where (absolute) — never content.
public struct WorkspaceIdentityMemory: Codable, Equatable, Sendable {
    public var present: Bool
    public var files: Int
    public var bytes: Int
    public var path: String?
    public init(present: Bool = false, files: Int = 0, bytes: Int = 0, path: String? = nil) {
        self.present = present; self.files = files; self.bytes = bytes; self.path = path
    }
}

/// When an identity's token was issued (and revoked) — a time, never the token.
public struct WorkspaceIdentityToken: Codable, Equatable, Sendable {
    public var issuedAt: String
    public var revokedAt: String?
    /// `you`: you took it (`doz chat token NAME --new`) — Dozable no longer rotates or revokes it. nil: Dozable's.
    public var heldBy: String?
    public init(issuedAt: String, revokedAt: String? = nil, heldBy: String? = nil) { self.issuedAt = issuedAt; self.revokedAt = revokedAt; self.heldBy = heldBy }
}

/// One session of a workspace (`sessions[]`): an identity's program in a place, its state and since when.
public struct WorkspaceSessionRow: Codable, Equatable, Sendable {
    public var identity: String
    public var place: String
    /// The agent's condition (`running`, `asleep`, `stopped`, `crashed`, `not-started`, `unknown`), or `pending`/`ended`.
    public var state: String
    public var since: String
    public init(identity: String, place: String, state: String, since: String) {
        self.identity = identity; self.place = place; self.state = state; self.since = since
    }
}
