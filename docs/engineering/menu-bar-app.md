# The menu bar app — Dozable.app

Part of the engineering guide; the cross-cutting rules are in [CLAUDE.md](../../CLAUDE.md). The person's page is
[the manual's chapter](../manual/35-the-menu-bar-app.md); the release side is in [updates-and-release.md](updates-and-release.md).

The app shows the daemon's state in the menu bar, starts, stops and restarts it, opens the dashboard, and — on the
person's click — starts the daemon (and itself) at login ("Start at Login", below). It is a
**client of the `doz` command** — never of the daemon's socket, never of the engine — so every rule the commands keep
(looking never starts the daemon, the held marker, the locked-Keychain refusal, the double spawn that keeps the daemon
out of a client's tree) is the app's too, and an app built today keeps working after every `doz upgrade` (doz's `--json`
only gains fields).

## Where its code lives

| Path | What |
|---|---|
| `Sources/DozableMenuBarCore/` — `DashboardWindow.swift` (791: the window's pages, routing, sign-in decision, `MenuJobGate`), `DozStatus.swift`, `MenuModel.swift`, `SnapshotSource.swift`, `DozLocator.swift`, `CommandRunner.swift`, `Version.swift`, `LoginItem.swift`, `LaunchAgent.swift`, `Flavour.swift` (the dev flavour: `MenuBarFlavour`, `RefusingLoginItemService` — below) | the target `DozableMenuBarCore` (Foundation, Security and os only): the app's own all-optional types for `doz daemon status --json` and `doz app status --json`, the menu as a pure function (`MenuModel.items(for:)`, `loginItem(for:)`, `icon(for:)` → `MenuIcon`, `header(for:)`), the refresh and the actions (`SnapshotSource`), finding doz (`DozLocator`, `FileIdentity`, `MenuBarSeams`; the team check `DozSignature`), running it (`CommandRunner`, `DozCommand`), versions (`DozVersion`), Start at Login without SMAppService (`AgentPlist`, the `LoginItemService` protocol, `RecordingLoginItemService`, `LaunchdLook`, `LoginItemFlow`, `LoginPlace`), the login agent's mode (`LaunchAgent`), the constants (`MenuBarApp.minimumDoz` 0.50.5, `minimumDozForLogin` 0.50.8, `minimumDozForWorkspaces` 0.60.8, `workspaceCap` 10, 879: `minimumDozForSessions` 0.60.71, `sessionCap` 10); `workspace ls --json` read for name and state only (`DozWorkspaceListing`, `WorkspaceEntry`, `WorkspaceName`); 879: `Sessions.swift` — `doz attach --json` read for place, session, state and words (`DozSessionListing`, `SessionEntry`, `SessionRef`) and the terminal's script (`TerminalLaunch`) |
| `Sources/DozableMenuBar/` — `main.swift`, `MenuBarController.swift`, `StatusIcon.swift` (802: the icon's images), `DashboardWindowController.swift` (791: the WebKit window, the only WebKit import), `LoginService.swift` | the executable target `DozableMenuBar`, product `Dozable` (AppKit + Core): the modes, `NSStatusItem` + `NSMenu` drawing the model, the timers, the Stop question; `LoginService.swift` is the ONE file that imports ServiceManagement (`SystemLoginItemService`: `SMAppService.agent(plistName:)` + `SMAppService.mainApp`) |
| `Resources/MenuBar/Info.plist`, `Resources/MenuBar/com.dozable.app.daemon.plist`, `Resources/MenuBar/AppIcon.icns` + `StatusIcons/` + `PROVENANCE.md` (802), `Scripts/assemble-app.sh`, `Scripts/check-agent-plist.py` | the bundle's Info.plist template, the login agent's plist (copied as is to `Contents/Library/LaunchAgents/`), the app icon and the menu bar icon's images (copied to `Contents/Resources/`; "The icon" below), the assembly (no signing; every Info.plist value checked with `plutil -extract`, the agent plist with `check-agent-plist.py`: exactly its keys, its label doz's reserved one) |
| `Sources/DozableCLI/AppCommands.swift` | `doz app install|status|uninstall` (`MenuBarAppInstall`: the bundled copy, the destination, verify, the swap, the running copies, the open seam); `doz uninstall` lists and removes an installed copy (`UninstallCommand.swift`) |
| `Tests/DozableMenuBarTests/` | `StatusModelTests` (fixtures captured from a real doz), `MenuModelTests` (the state table; no secret shown; Quit runs nothing), `LoginItemStateTests` (the login row: SMAppService's status × doz's owner × doz's version × where the app runs; the flow's order; the recording service; a test run never reaches SMAppService or launchctl), `AgentPlistTests` (the plist's exact keys; the script agrees), `DozLocatorTests` (+ the team check with an injected verifier), `CommandRunnerTests` (argv, no shell, stdin, cap, timeout, the log line, the dashboard's output never read), `SnapshotSourceTests`, `VersionTests` — Core only, so `make test` stays headless |
| `Tests/DozableCLITests/AppInstallTests.swift`, `TestSafetyTests`, `DaemonLoginItemTests` | the install's decisions and an install end to end into a scratch folder; the Applications folders refused in a guarded run; doz's side of the hand-over (the agent plist's label is `DaemonLoginItem.appLabel`; an SMAppService-shaped job counts while the app is installed) |
| `Sources/doz-vmtest/CLIAppSuite.swift` (`make test-cli-app`) | the app with no screen, end to end (below) |

`Package.swift`: neither target depends on DozableKit, DozableHost, DozableCLI or any package (size: no containerization or
NIO in the app; and no UI framework near the engine). `Scripts/audit.sh` step 1c holds it: AppKit only under
`Sources/DozableMenuBar/`, ServiceManagement only in its `LoginService.swift`; Core imports only Foundation, Security and
os; the app imports nothing of the engine; no other target imports AppKit, SwiftUI or ServiceManagement; the manifest's
dependencies of both targets.

## How it talks to doz

- **doz by absolute path, an argv array, never a shell**; stdin `/dev/null`; stdout read up to 1 MB (the rest drained and
  dropped); stderr to `/dev/null`; a timeout per command (SIGTERM, SIGKILL 2 s later): status, version and app status
  10 s, start 100 s, stop and restart 300 s, the dashboard 30 s, the app update 60 s; `workspace ls` 10 s, a workspace's page
  30 s, its sleep and wake 300 s.
- **Which doz** (`DozLocator`, a `stat` at every refresh): `/opt/homebrew/bin/doz`, `/usr/local/bin/doz`,
  `~/.local/bin/doz` — the path kept as is (a `bin/doz` link is not resolved, so a `brew upgrade` that re-points it is
  followed). Its version (`doz --version`) and the bundled app's (`doz app status --json`) are asked again only when the
  resolved file or the VERSION beside it is a different file (`FileIdentity`: inode, device, size, time) — the steady
  state is ONE process per refresh.
- **The refreshes are not the person's commands**: `daemon status` and `app status` carry
  `--no-send-anonymous-usage-stats` (an official build counts commands; a 60-second poll would count 1,440 a day). The
  person's clicks (start, stop, restart, the dashboard, the update) are counted like typed commands.
- **The dashboard's own window** (791, DASH-WINDOW; `DashboardWindowController`, the one file that imports WebKit —
  audit step 1c; its decisions pure in Core's `DashboardWindow.swift`): with a doz of `minimumDozForWindow` (0.60.10) or
  later, Open Dashboard and "agents need you ▸ Open" (Home), a workspace's Open (`#/w/NAME`) and All Workspaces…
  (`#/workspaces`) navigate ONE `WKWebView` window, reused and brought forward (the app is `.regular` — in the Dock —
  while it is open, `.accessory` again when it closes; closing it unloads the page, so `doz ui open` never points a
  hidden one). The steps: `doz ui status --json` (not counted) → when none runs, `doz ui --detach --no-open -q` (both
  outputs unread) and a look until it answers — the app then counts it as ITS dashboard; one it found running is
  someone else's → load `ORIGIN/#/PAGE` → look at the page's session from the page (`GET /api/v1/session`): 200 shows
  it; 401 gets ONE new link, `doz ui link --to-app` → load `LINK&to=PAGE` (the bootstrap's allow-list), look again for
  a few seconds; still signed out, or anything else → the window's own page says why (`DashboardSignIn.next`). The
  link: `--to-app` writes it only into a pipe (`fstat` FIFO: never a terminal, a file or `--json` — exit 64), the app
  takes it only as one line `ORIGIN/#cap=KEY` of the dashboard's own origin (`DashboardRouting.link`), loads it and
  keeps nothing — the page's bootstrap replaces it in the address and the history before anything else, and the log
  line names the command words only. The cookie lives in the flavour's own persistent `WKWebsiteDataStore`
  (`forIdentifier:` a fixed UUID per flavour — the dev app never shares the release app's). Navigation outside the
  dashboard's origin (`DashboardRouting.staysInWindow`: same scheme, host and port; `about:`) opens in the default
  browser (http, https, mailto only); a same-origin `window.open` (the chat window) gets a window of its own on the
  same store. The window's frame is autosaved; Cmd-W, Cmd-Q (Quit Dashboard: closes the dashboard's windows, the app stays; 848), the Edit commands and Reload come from a small main menu.
  **Every way the app starts a dashboard says it is for the app** (W-F2: Open Dashboard, Open in Browser, a workspace's
  Open, Needs you ▸ Open, All Workspaces): `--for-app PID` (hidden; this process's pid, `SnapshotSource.appPid` — never
  from `--run-action`, whose process exits at once; a doz older than `minimumDozForAppWatch` 0.60.10 is never given it).
  The dashboard records the app (`startedFor`: name, pid, executable path — `WebAppOwner`) and looks every 2 s whether
  that process still runs with that executable; once it is gone — a quit, a kill, a crash — it sets
  `stopWhenUnused` itself. A relaunched app ADOPTS a dashboard started for an app (at launch, `adoptDashboardAtLaunch`,
  and at its window): `--for-app` its own pid against the running one sends `adopt-app PID`, which moves the watch and
  lifts an earlier stop-when-unused; one started by hand (no `startedFor`) is never adopted nor stopped.
  At quit — a belt — the app's own dashboard (`startedFor` this pid, or with an older doz the origin this run started;
  never one someone started) is handed to its
  own idle stop, `doz ui stop --when-unused -q` (`stopDashboardIfOurs`; W-F2): the control line `stop-when-unused` sets
  `DozableWebServer.stopWhenUnused`, and `doz ui` stops itself once `isIdle` has held `UIRunner.unusedGrace` (10 s) — at
  once when no page is open, else when the last one closes (its streams pinged meanwhile, so a closed browser is seen
  within seconds; a terminal counts only while attached; `doz ui status` says what it waits for — web.md). One copy at a time (W-F1, `SingleInstance`): a second launch
  (`open -n`) activates the running copy and exits; Restart to Update opens the new copy with `DOZ_MENUBAR_REPLACING` =
  its own pid, and the new one waits up to 15 s for it to quit (never two). `DashboardWindowTests`,
  A load is answered only by the navigation it started (W-F4, `DashboardLoadOutcome`): the "Opening the dashboard…"
  page replaced by the real load, and the one-use link's own redirect, end a navigation with -999 (or WebKit's 102),
  which is never the page failing; an awaited load that is replaced is answered by the next navigation to end, and
  any load gives up after 25 s. `DashboardLoadOutcomeTests`,
  `make test-cli-app` 7b and 7c (w1–w5: a stand-in killed with no page → it stops; a page keeps it until closed; Open in
  Browser's; a relaunch adopts; one started by hand never stopped), `WebAppOwnerTests`. The window itself — sign-in, layout, links, size — is a person's look.
- **Open in Browser** (and Open Dashboard with an older doz) runs `doz ui --detach --open -q` with BOTH outputs to
  `/dev/null` — never read, never logged — and never `--print-url`; doz opens the one-use link through LaunchServices
  itself.
- **One job at a time, never stuck** (791.B3: Open Dashboard did nothing after an earlier action — a refresh and a click
  shared one in-flight flag, and a click during the 2-second refresh was dropped silently while the items still looked
  enabled). A refresh runs on its own queue and never blocks a click; a person's action runs on another, through
  `MenuJobGate`: a click while one runs beeps and says "… — wait for it to finish"; every job has a deadline (its
  command's timeout, the snapshot after it and a margin; 90 s for the window) after which the menu is free again and
  says what did not finish; a late answer of an expired job is never shown over what came after.
- **A workspace's page** is opened the same way: `doz ui open NAME -q` (All Workspaces…: `doz ui open
  --workspaces -q`), both outputs to `/dev/null`. `doz ui open` (`UIOpen`, UICommand.swift) is `doz try --ui`'s
  `showDashboardPage` with the page `w/NAME` or `workspaces`: doz ui started in the background when none runs; an open page
  pointed there by `ui.sock`'s `show` line (`WebControl.showPage` allows `try[/AGENT]`, `workspaces`, `w/NAME` and nothing
  else; the page's SSE `show` handler the same, never over a modal); else a browser still signed in gets
  `origin/#/w/NAME`, or a new one-use link with `&to=w/NAME` (the bootstrap's allow-list likewise). A NAME is checked
  against the store's rule (`WorkspaceName.isValid`, `^[a-z0-9][a-z0-9-]{0,39}$`) before it goes into an argv — a row
  whose name is not one is not shown, and an action with one runs nothing.
- **The log** (os_log, subsystem `com.dozable.app`, category `doz`, level notice): `doz <command words> → exit N in M ms`
  — never an output, a value or a path. `log show --predicate 'subsystem == "com.dozable.app"' --last 1h` reads it.
- **Nothing secret is shown**: the app's types have no field for argv, an environment or a session's screen (a later
  doz's fields are ignored); the Stop question names running sandboxes only.

## The menu (`MenuModel.items(for:)`)

| state | header (disabled) | lines (disabled) | enabled actions |
|---|---|---|---|
| no doz | doz is not installed | — | How to Install doz… (the manual's install page), Quit |
| status unreadable | Cannot read Dozable's state | why (no answer in 10 s, a failure, an answer it cannot read) | Start, Open Dashboard, Quit |
| stopped | Dozable is stopped | — | Start, Open Dashboard |
| held (`doz daemon stop` while always on) | Dozable is stopped until a doz command starts it (… or your next login, when a login item exists) | — | Start, Open Dashboard |
| running | Dozable is running · VERSION | Always on / Stops when idle · N sandboxes running | Stop… (asks when sandboxes run: they hibernate; sessions on this Mac keep running), Restart, Open Dashboard |
| started from ssh / without a login session (`keychainLocked`) | Dozable was started from ssh — it cannot read your Keychain | as running | as running — Restart is the remedy |
| an older build runs (`executableChange`, or its version ≠ `doz --version`) | Dozable runs an older build (V) — Restart to update | as running | as running |
| doz older than `MinimumDoz` (0.50.5) | the state above | doz V is older than this app needs (0.50.5 or later) — upgrade doz | everything that works on it: status, Start/Stop/Restart, the dashboard |
| doz older than `minimumDozForWorkspaces` (0.60.8) | the state above | — | everything above; no workspace section, `workspace ls` never run |
| doz older than `minimumDozForSessions` (0.60.71) | the state above | — | everything above; no Sessions section, `attach --json` never run |
| an action under way | Starting… / Stopping… / Restarting… / Opening the dashboard… / Updating the menu bar app… | — | Quit only |

Between Restart and Open Dashboard (separators around it): the Start at Login row (below). After Open Dashboard and the
update rows: the workspace section ("Workspaces", below). Always: the last action's failure (doz's own `--json` message, one line) until the next action; "Update Menu Bar App (X → Y)"
when the copy that came with doz is newer than the running app (it runs `doz app install --open`); "Restart to Update (X →
Y)" instead when the copy ON DISK at the app's own place is already newer than the running one (an install swapped it in
under it — `AppOnDisk.version` reads its Info.plist again at each refresh): it runs no doz command, opens that copy as a
new instance (`NSWorkspace.openApplication`, `createsNewApplicationInstance`) and quits this one; "Quit Dozable Menu"
quits the app only — never the daemon. The icon: see "The icon" below. 790c: right under the header, ONE row when agents
need you — `daemon status --json` `needsYou` entries of kind `health.stopped-restarting`, `health.waiting-consent`,
`account.trouble` or `claude.question` (`DozStatus.NeedsYou.needsPerson`; "1 agent needs you —
TITLE ▸ Open", "N agents need you ▸ Open"): its action is Open Dashboard; information-only entries (a restart, a Remote
Control nudge) add none. The app reads the field only (`DozStatus.needsYou`: kind, title, text). `MenuModelTests.testAgentsThatNeedYouAreOneRow`.

## The icon (`MenuModel.icon(for:)`, 802)

Dozable's own menu bar icon — the toy bulldozer seen side on, its rear wheel the coloured light — one image per state,
COLOURED, so not a template image (macOS repaints a template in one ink). `MenuModel.icon(for:)` (Core, no AppKit) returns
a `MenuIcon`; its raw value names the files and is `--dump-menu`'s `icon`:

| `MenuIcon` | when (the first that holds, top down) | the image | before 802 |
|---|---|---|---|
| `problem` | no doz; the state cannot be read; a Restart is due (`needsRestart`: an older build runs, ssh / outside the login, a locked keychain) | red wheel | `cube.transparent` (no doz), `exclamationmark.triangle` |
| `needsYou` (`needs-you`) | the daemon runs and a `needsYou` entry needs the person (`agentsNeedingYou` — the same entries as the "agents need you" row: stopped restarting, waiting for consent, account trouble, a question only you can answer) | amber wheel | — (new) |
| `running` | the daemon runs | green wheel | `cube.fill` |
| `stopped` | the daemon is stopped (or held) | grey wheel, the icon dimmed — in the file | `cube` |
| `normal` | nothing read yet (the first moment after launch) | the icon alone | `cube` |

The AppKit side (`Sources/DozableMenuBar/StatusIcon.swift`, `StatusIconImages`; drawn by `MenuBarController.drawIcon`):
the status item is `NSStatusItem.variableLength` (the image is wider than tall — 26 × 18 pt today; the size is read
from the @2x file, pixels ÷ 2, never a constant); the files are `Contents/Resources/StatusIcons/<state>-<dark|light>.png`
and `@2x`, loaded as ONE `NSImage` with both representations (cached), `isTemplate = false`; `-dark` when
`button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])` is dark, else `-light`, and the icon is redrawn when
that changes (KVO on the button's `effectiveAppearance`). Never `appearsDisabled` — stopped's dimming is in its file.
VoiceOver: "Dozable: running" etc. (`MenuIcon.accessibilityWords`, set on the image and the button). Without the
bundle's files (the bare executable) it falls back to `template.png` (one colour), then to the old SF Symbols.

The files: `Resources/MenuBar/StatusIcons/` (5 states × dark/light × @1x/@2x + `template`, 22) and
`Resources/MenuBar/AppIcon.icns` (the app icon, every size 16–1024), copied byte for byte from the icon set and
recorded in `Resources/MenuBar/PROVENANCE.md` (source commit, sha256 — `AssembleAppTests.testTheIconsAreTheRecordedCopies`).
`Scripts/assemble-app.sh` copies both into every bundle it makes — `make app`, `make app-dev`, `make install-cli`'s and
`Scripts/release.sh`'s — and fails without them (`AssembleAppTests`). The dashboard's icons are the same set
(web.md, "The installable dashboard").

## Workspaces (`MenuModel.workspaceItems(for:)`)

Only with a doz of `minimumDozForWorkspaces` (0.60.8 — the first with `doz ui open`) or later whose version reads, and a
listing that answered; otherwise no section at all (the rest of the menu as before) and `workspace ls` is never run.

```
──────────────
Workspaces                         (header, disabled)
alpha · waiting on you          ▸  Open | ── | Sleep
beta · asleep                   ▸  Open | ── | Wake
All Workspaces…                    (the Workspaces page)
──────────────
Quit Dozable Menu
```

- **The rows**: `doz workspace ls --json` (`--no-send-anonymous-usage-stats`: a refresh's look; answered in-process with no
  daemon — looking never starts one), name and state only. The state in the dashboard's words (`workspacePill`: the raw
  value with `-` → space: `waiting on you`, `setting up`). Order: the dashboard's `STATE_ORDER` (waiting on you, working,
  starting, idle, setting up, asleep, stopped, finished, archived; an unknown state after), then by name; the first 10
  (`workspaceCap`), the rest on the Workspaces page. None: "No workspaces yet" (the dashboard's words) and no All
  Workspaces….
- **No Needs you count**: `workspace ls --json` carries none (a workspace's needs-you items are `workspace show`'s, one
  call each). A workspace waiting on you says so by its state, with no number.
- **Under each row**: Open (its page), then the one of Sleep and Wake its state offers — the dashboard's `primaryVerb`
  restricted to those two: idle, working, waiting on you, starting → Sleep; asleep, stopped → Wake; setting up, finished,
  archived → neither. They run `doz workspace sleep|wake NAME --json` (they ask nothing, as in the dashboard; a refusal
  of the plan is doz's message, one line). While one runs its row reads the dashboard's transitional word ("sleeping…",
  "waking…"), the header stays the daemon's, and every action but Quit waits.
- **Refresh**: the listing is asked only while the menu is open (at `menuWillOpen`, its 2 s ticks) and after an action; a
  closed-menu refresh keeps the last one (nothing shows it then) — the closed steady state stays one process.
- **Drawing**: `MenuItem.submenu` → an `NSMenu` per row, updated in place like the top level (`sameShape` recurses);
  `MenuItem.workspace` rides with the action (`representedObject` = `[action, workspace]`).

## Sessions (`MenuModel.sessionItems(for:)`, 879)

Only with a doz of `minimumDozForSessions` (0.60.71 — the first with the session picker) or later whose version reads,
and a listing that answered; otherwise no section and the list is never asked for. Drawn after Open Dashboard, before
Workspaces.

```
──────────────
Sessions                                     (header, disabled)
claude · lab · waiting on you · permission ▸  Open in Terminal
my-app · @mac · your turn                  ▸  Open in Terminal
Sessions…                                    (a terminal on the picker)
```

- **The rows**: `doz attach --json --no-send-anonymous-usage-stats` (a refresh's look; no daemon started, nothing woken)
  — the picker's own list in the picker's order (`MenuPanel.ordered`, sessions.md "The session picker"), so the menu
  orders nothing itself. Read for place, session, state and words only (`DozSessionListing`, `SessionEntry`); a row whose
  place is not `@mac` or a name starting with a letter or digit, or whose session is not 1–64 of `[A-Za-z0-9._-]`
  (`SessionRef.isValid`), is left out. The first 10 (`sessionCap`), then "N more in Sessions…". None: "No sessions" —
  Sessions… stays (the picker offers to start one). Asked for like the workspaces: while the menu is open and after an
  action.
- **Open in Terminal / Sessions…** (`MenuAction.openSession` with `MenuItem.session`, `.sessionPicker`): no doz command of
  the menu's own (`command` nil, not a job — nothing waits on the terminal). `SnapshotSource.terminalScript` writes a
  `.command` script (`TerminalLaunch`) into the temporary folder, 0700, named `dozable-attach-<uuid>.command`: it removes
  itself, exports the flavour's child variables (`MenuBarFlavour.childEnvironment` — the dev app's `XDG_CONFIG_HOME`,
  `DOZ_STORE`, `DO_NOT_TRACK`; none for the release app), then `exec`s THIS menu's doz by its absolute path:
  `attach -- PLACE SESSION` or `attach` alone. Every word single-quoted (`shellQuote`), `--` so a name is never an
  option. The AppKit layer opens it with `NSWorkspace.open` — the app that opens `.command` files, Terminal unless the
  person chose another (no Apple Events, no Automation consent); a failure is the menu's error line.
  `representedObject` = `[action, workspace, place, session]`. `SessionMenuTests` (the section, the cap, the version
  gate, the listing's filter, the quoting, the script run with a stand-in doz in a scratch folder).

## Start at Login

ONE switch (the owner's choice: the daemon AND the menu). It registers, only on the person's click — never at a first
launch, never by itself (791.B4's Open Menu at Login is the one exception, and it registers the app alone — below):

- **the agent `com.dozable.app.daemon`** — `SMAppService.agent(plistName: "com.dozable.app.daemon.plist")`, its plist at
  `Contents/Library/LaunchAgents/` inside the bundle, SEALED by the signature. Exactly these keys and no others (the same
  as doz's own item but the program): `Label com.dozable.app.daemon` (doz's reserved `DaemonLoginItem.appLabel`),
  `BundleProgram Contents/MacOS/Dozable`, `ProgramArguments ["Dozable", "--launch-daemon"]`, `RunAtLoad`, `StartInterval
  900`, `LimitLoadToSessionType Aqua`, `AbandonProcessGroup`, `ProcessType Interactive` (not `Standard`: a Standard agent's daemon and its held sessions ran at
  utility QoS). Never `KeepAlive`, `Sockets` or
  `MachServices`. Why the app's own executable and not doz: a sealed plist cannot name where doz is installed (Homebrew
  on either prefix, any channel, or `~/.local`).
- **the app itself** — `SMAppService.mainApp`: the menu comes back at login.

**`Dozable --launch-daemon`** (what launchd runs; `LaunchAgent`): no NSApplication, Core only. It finds doz with the
standard candidates, and in a RELEASE build (`swift build -c release` — `--self-config` says `requireTeam: true`)
accepts only one whose signature satisfies `anchor apple generic and certificate leaf[subject.OU] = "KJ8QMLWB97"`
(`SecStaticCodeCheckValidity`, strict; a link followed to its file). Then it `execv`s `doz daemon start --login-item` —
the agent's process BECOMES doz's login job, which starts the daemon the usual way (the double spawn: parent launchd,
never this job) and exits (≤ 300 ms with a daemon up). No doz, or one refused: one os_log line (category `login`) and
exit 0 — never a failing job every 15 minutes. It runs the default store only (launchd gives no `DOZ_STORE` or
`XDG_CONFIG_HOME`).

**The order** (`LoginItemFlow`). ON: register the agent, then the app (each skipped when SMAppService says it is
registered already) → SMAppService must say `.enabled` → `launchctl print gui/<uid>/com.dozable.app.daemon` must show the
job loaded (polled ≤ 10 s; the app's ONLY launchctl verb, a look) → THEN `doz config set daemon.login_item on --json`,
whose sync sees the app's job and removes doz's own item (owner `app`). Never two login items: doz is not told before the
job is loaded. `.requiresApproval` (the person switched Dozable off in System Settings): stop there — the row says so and
opens System Settings › Login Items (`SMAppService.openSystemSettingsLoginItems()`). OFF: unregister both, then
`doz config set daemon.login_item off`.

**The row** (`MenuModel.loginItem(for:)`), in this order:

| state | title | click |
|---|---|---|
| doz older than 0.50.8 (`minimumDozForLogin`: the first doz that sees an SMAppService job as the owner) | Start at Login — needs doz 0.50.8 (disabled) | — |
| either service `.requiresApproval` | Start at Login — needs approval: Open System Settings… | opens System Settings › Login Items |
| the agent `.enabled` | ✓ Start at Login | off |
| this copy is not directly in /Applications or ~/Applications (`LoginPlace`) | Start at Login — open the copy in Applications (doz app install) (disabled) | — |
| doz holds its own item (`loginItem.owner == doz`, installed) | ✓ Start at Login (set by doz) | on (the hand-over) |
| otherwise | Start at Login | on |

**Why Applications only.** Background Task Management records the bundle's path; a Homebrew keg's path changes with every
upgrade and a translocated copy has none. And doz must be able to tell the app's job is real: launchd's `print` of an
SMAppService job names no absolute program (`path = (submitted by smd.N)`, `arguments` starting with the bare
`Dozable`), so doz counts it while an installed copy is in its place (`MenuBarAppPlaces`) — the same places the app
requires.

**doz's side** (`DaemonLoginItem.appJob`, decision 13): the app's job is loaded AND its program exists — an absolute
program is checked as itself; a plist path inside a bundle checks that bundle's executable; the SMAppService shape counts
while `/Applications/Dozable.app` or `~/Applications/Dozable.app` (identifier `com.dozable.app`, an executable
`Contents/MacOS/Dozable`) is there. An app deleted without unregistering is ABSENT, so `doz daemon login-item on` adds
doz's own again (a daemon's start never adds one).

**Removal.** `doz app uninstall` and `doz uninstall` run the installed copy's `Dozable --unregister` first (an argv, ≤ 15 s;
SMAppService takes back only what that app registered; an older copy without the mode changes nothing) and say when it
held one; `daemon.login_item` stays as it was, and `doz daemon login-item on` starts the daemon at login again.

**Test runs** (`MenuBarSeams.testRun`: `DOZ_TEST_GUARD=1`, or even `DOZ_TEST_REAL_MAC=1`) never reach SMAppService or
`/bin/launchctl`: the service is `RecordingLoginItemService` — it appends `would register agent com.dozable.app.daemon` /
`would register mainApp` / `would unregister …` to `DOZ_TEST_LOGIN_ITEM_LOG` and keeps its state in
`DOZ_TEST_LOGIN_ITEM_STATE` (`DOZ_TEST_LOGIN_ITEM_RESULT=requiresApproval` makes a registration wait for approval); the
look runs `DOZ_TEST_LAUNCHCTL` only (none: not loaded). `Scripts/fake-launchctl.py` shows the app's job, in the
SMAppService shape, once that state says the agent is registered. `DOZ_TEST_MENUBAR_REQUIRE_TEAM=1` (guarded) makes a
development build require the team.


### Open Menu at Login (791.B4)

The menu comes back at login by default. At its launch (`applicationDidFinishLaunching` → `SnapshotSource.openAtLoginAtLaunch`,
`OpenAtLogin.atLaunch`, pure): a release copy in Applications (`LoginPlace.isStable`) with no choice kept registers
`SMAppService.mainApp` ALONE (`LoginItemService.registerApp`; never the agent — the daemon's Start at Login stays a
click) and keeps "on" in its own preferences (`DozableOpenAtLogin`, `UserDefaultsOpenAtLogin`); registered already → "on"
kept; kept "on" but no longer registered (removed in System Settings) → "off" kept, never registered again by itself;
"off" → nothing. The row "Open Menu at Login" (✓ while `mainApp` is registered) registers or unregisters the app alone
and keeps the choice; Start at Login's off (both unregistered) registers the app again while the choice is "on". The
dev flavour (the refusing service, no preference) and any test run (the recording service, no preference) never do it.
`OpenAtLoginTests`.

## Refresh

With the menu closed: `doz daemon status --json` every 60 s (never faster: the command asks launchctl 2–3 times), at
wake (`NSWorkspace.didWakeNotification`) and after every action. `menuWillOpen`: at once, then every 2 s on a timer in
the common run-loop modes (it ticks while the menu tracks) until `menuDidClose`. ONE command at a time on a serial
queue; a tick that comes while one runs is skipped. Items update in place while the menu is open (rebuilt only when the
shape changes).

## Edge cases

- **No doz**: the problem icon, the header and How to Install. A doz installed later is found at the next refresh.
- **doz older than 0.50.5**: its `daemon status --json` with no daemon is only `{"running": false}`; the menu says the
  daemon is stopped and that doz is older, and offers everything those versions have.
- **doz upgraded under the app**: the next refresh runs the new file (a new inode → its version asked again). A daemon
  of the older build says so in the header until restarted (an always-on daemon restarts itself in place when idle).
  The copy of the app that came with the new doz is offered as "Update Menu Bar App".
- **The app replaced by `doz app install`**: the running copy keeps its files (its inode) until it is opened again;
  `--open` quits it (`osascript … tell application id "com.dozable.app" to quit` — release id only, never run in a guarded test run — then SIGTERM after a short wait, to this user's processes whose program is inside the bundle, or under the staged name a swapped-away copy keeps — 891: the kernel reports that name for a copy whose bundle an earlier install replaced, which the old matcher did not count) and opens the new one. A copy
  whose program file is gone — an earlier install swapped the bundle and removed the old one, so `proc_pidpath` fails
  (ENOENT; lsof names the staged `.Dozable.app.new`) — is found by how it was started (KERN_PROCARGS2's executable path or
  argv[0], under the bundle or under the staged name: `MenuBarAppInstall.isCopy`, `ProcessArguments.startedAs`); before
  this, it was not quit and `open` only activated the old app. Never another user's process (`owner(of:)`). Without
  `--open` and with a copy running, install says the running copy must be restarted (Restart to Update, or `--open`).
  792 (U-F2): an installed copy older than the bundled one is said — `MenuBarAppInstall.staleLine`/`staleLineNow`: once
  per doz version after a command at a terminal (`UpdateHook.menuBarAppNotice`, recorded as `menuBarAppNoticeFor` in
  updates.json), and every time in `doz app status` and doctor's "menu bar app" row. Never updated automatically: the
  install quits and reopens the person's app, so it stays their command (`doz app install --open`, or the menu's Update).
  792 (U-F1): `--open` also quits a release copy running from ANY place (`runningCopies(anywhere:)`: the program's bundle
  `bundle(ofExecutable:)` whose Info.plist names `com.dozable.app` — never the dev flavour's), waits up to 8 s, and when
  one is left it opens nothing (`Installed.stillRunning`) and says so with its pid — single instance would only bring the
  old app forward (the peer's 0.60.10 upgrade: "opened it" while the old copy stayed).
  `AppInstallTests` (the pure rule; a stand-in whose file was replaced by rename found and quit), `MenuModelTests`,
  `make test-cli-app` row 9.

## `doz app install|status|uninstall`

- **The bundled copy** is `Dozable.app` beside the RESOLVED doz (`libexec/doz/Dozable.app`; `make app` puts one beside
  `.build/debug/doz`). Install verifies it — `codesign --verify --strict`, identifier `com.dozable.app`, Dozable's team
  (`Distribution.teamID`) when this doz is a release (its `RELEASE` marker; a guarded test may say ad hoc is fine with
  `DOZ_TEST_UPDATE_ALLOW_ADHOC=1`), its version = doz's — `ditto`s it to `DIR/.Dozable.app.new`, removes the quarantine
  mark, verifies the copy again, then ONE rename: `renamex_np(RENAME_SWAP)` over an installed copy (removed only after
  the swap) or a plain rename. A `Dozable.app` there with another identifier is never replaced.
- **Where**: `--dest DIR`, else `/Applications` when writable, else `~/Applications`. A guarded run: only `--dest` or
  `DOZ_TEST_APPLICATIONS_DIR` (the Makefile sets a scratch one for every test target); `TestSafety.applicationsViolation`
  STOPS one that would reach the real `/Applications` or `~/Applications`. Status and uninstall look only there too.
- **`--open`** in a guarded run writes `open <path>` to `DOZ_TEST_APP_OPEN_LOG` and opens nothing; WITHOUT that seam it is
  stopped before anything is installed (`TestSafety.appOpenViolation`). A test never asks macOS to open an app and never
  runs a program inside a scratch bundle that is not the whole, signed app: LaunchServices registers what it opens and
  Gatekeeper judges it — a stand-in inside a bundle claiming `com.dozable.app` broke its seal and put "“Dozable” is
  damaged and can't be opened" on a person's screen. A "running copy" in a guarded run is ONLY a process running the
  stand-in file `DOZ_TEST_APP_STANDIN` (outside any bundle); the `osascript` polite quit is skipped in a guarded run. Running the real app's modes in a test is fine: a whole,
  signed copy is allowed by Gatekeeper without a word.
- `doz uninstall` lists an installed copy, runs its `--unregister`, quits it and removes it with the rest; so does
  `doz app uninstall`.

## The dev flavour — Dozable Dev.app

A contributor's tool, never shipped: a second menu bar app that runs BESIDE an installed release Dozable.app and talks
only to a development doz install (the private workspace's doz-dev: `~/.local/doz-dev`, its own store and settings), so a
person can watch an unreleased build next to the release one and tell them apart at a glance.

- **Chosen at assembly, never at run time.** `make app-dev` → `Scripts/assemble-app.sh --dev` → `.build/debug/Dozable
  Dev.app`: `CFBundleIdentifier` `com.dozable.app.dev` (its own preferences, LaunchServices entry and signature
  identifier), `CFBundleName`/`CFBundleDisplayName` "Dozable Dev", and the keys the app reads (`MenuBarFlavour.from(info:)`):
  `DozableFlavour = dev`; `DozableDevDoz`, the dev doz's absolute path (default `~/.local/doz-dev/bin/doz`, expanded by the
  script; `DEV_DOZ=` overrides); `DozableDevConfigHome`, its `XDG_CONFIG_HOME` (default `~/.local/doz-dev/config`;
  `DEV_CONFIG_HOME=`); `DozableDevStore`, its `DOZ_STORE` (default `~/doz-dev-store`; `DEV_STORE=`);
  `DozableDevCommit`, the commit it was built from. The script's `plutil` checks cover both flavours;
  the release assembly is byte-for-byte what it was (`AssembleAppTests.testTheReleaseBundleIsUnchanged`).
- **Its ONE doz is `DozableDevDoz`**, used only when it is an executable regular file (a link followed) AND the settings
  and store keys are there too: never a standard place, never a PATH search, never on the default store — so it can never
  drive the release daemon by mistake. Missing → "doz is not installed".
  A guarded test run still uses only the seam `DOZ_MENUBAR_DOZ`, whatever the flavour.
- **Its doz runs with the dev settings and store**: `CommandRunner.extraEnvironment` = `MenuBarFlavour.childEnvironment`
  adds `XDG_CONFIG_HOME = DozableDevConfigHome`, `DOZ_STORE = DozableDevStore` and `DO_NOT_TRACK=1` over the inherited
  environment (in a guarded run only the seams `DOZ_MENUBAR_CONFIG_HOME` / `DOZ_MENUBAR_STORE`). The store must be named:
  the dev install keeps its store by `DOZ_STORE`, not in its settings, so the settings alone would leave the dev doz on
  the default store — the release app's daemon (seen on the first real run). Still an absolute path and an argv.
- **It registers nothing with the system.** No Start at Login (the row reads "Start at Login — not in the dev build",
  disabled; `SnapshotSource.performLogin` refuses before any step; the login service is `RefusingLoginItemService` in
  every run, and `SystemLoginItemService` refuses too if ever reached), no login agent (the bundle carries no
  `Contents/Library/LaunchAgents`; `--launch-daemon` starts nothing: `LaunchAgent.decide(_:flavour:)`), no
  `doz app install` ("Update Menu Bar App — not in the dev build"; `perform(.updateApp)` refuses). Why: a second
  holder of Start at Login, or an install over /Applications, would collide with the release app the person relies on.
- **Told apart at a glance**: the status item draws "DEV" as a small heavy title beside the icon (the menu bar
  draws the title in its own label colour, so it reads in light and dark menu bars and when highlighted); the menu's first
  line is "Dozable Dev"; `--dump-menu` carries `flavour` and `badge`; `--self-config` the dev keys.
- **Signature**: ad hoc, as `make app`; the login agent's team requirement only ever applied to a release build's agent,
  and the dev build has none.

`MenuBarFlavourTests`, `AssembleAppTests`, `make test-cli-app` (11).

## The modes (no NSApplication, nothing drawn)

`Dozable --dump-menu` (the model as JSON, with SMAppService's states under `loginItem` — also useful over ssh),
`--self-config` (identifier, version, the doz it needs, `requireTeam`, the agent's label — the release's check),
`--login-status` (SMAppService's two states, whether launchd has the job loaded, the bundle and whether it is in a place
that may hold it — a look), `--launch-daemon` (launchd's job, above), `--unregister` (doz's uninstall), `--version`,
`--help`; `--run-action start|stop|restart|dashboard|login-on|login-off|all-workspaces|open-workspace NAME|sleep-workspace NAME|wake-workspace NAME` is a TEST seam (guarded runs only — there is no
way to register Start at Login without the click). With no argument it is the menu — and a guarded run (`DOZ_TEST_GUARD=1`) refuses that (exit 70): a test never
shows anything on screen. `DOZ_MENUBAR_DOZ` (guarded only) is the ONE doz a test run uses — without it a test finds none,
never this Mac's own.

## `make test-cli-app`

`CLIAppSuite`, no VM, no GUI, a scratch store, settings, LaunchAgents and Applications folder: (1) no doz, then the real
doz on a fresh store — nothing started, nothing registered, the menu itself refused; (2) `--run-action start` in a
process group of its own → a daemon with parent 1 in neither its group nor its session, alive after the group is
killed; (3) stop → held; (4) `--launch-daemon`: a fake doz exec'd in the same process with exactly
`daemon start --login-item`, no doz and a refused doz → exit 0 and nothing run, the real doz held → nothing, after a
"reboot" → a daemon with parent 1, a second run < 300 ms with the same pid; (5) a FAKE old doz → the too-old line, what still works, the argv it was run with; (7) the
dashboard through `DOZ_TEST_BROWSER_LOG` → one `open http://127.0.0.1:N`, no link anywhere (the os_log lines too, when
`log show` can read them); (8) doz replaced by rename in a scratch prefix → the next dump, and a newer bundled copy →
"Update Menu Bar App"; (6) a FAKE new doz (0.60.8) answering `workspace ls --json` with two workspaces → the section
(the order, the words, Open + Sleep / Open + Wake), the argv of Open, Sleep, Wake and All Workspaces… (`ui open NAME -q`, `workspace sleep|wake NAME --json`, `ui open --workspaces -q`), a name that is not a workspace's refused before
anything runs, an empty listing → "No workspaces yet", a failing one → no section; row 5's old doz is never asked
`workspace ls`; then the real doz: a fresh store → "No workspaces yet", and Open through the browser seam → one
`open http://127.0.0.1:N  page w/NAME` line, no link anywhere; (9) `doz app install|status|uninstall --dest` (verified, quarantine gone, a running copy quit and
swapped by rename, opened through the seam, a tampered copy refused, no destination refused) and `doz uninstall`; (10)
Start at Login through the recording service and the fake launchctl: doz's own item → the hand-over offered; login-on →
"would register" agent + mainApp, the job loaded, THEN `daemon.login_item on` (doz's plist gone, owner app); login-off;
needs approval (doz not told); `doz app uninstall` running `--unregister`; (11) the DEV app (`--dev-app`, `make app-dev`)
against a fake doz: its identifier and no agent in the bundle, "Dozable Dev" first and the DEV badge, the two rows
"not in the dev build", every doz call with the dev `XDG_CONFIG_HOME` and `DOZ_STORE` seams, no seam → no doz, login-on refused with the
service never asked, `--launch-daemon` starting nothing, `--unregister` holding nothing, the menu refused (exit 70).
`make test-cli-daemon` row 12 checks doz's side with the SMAppService-shaped job.

**Only a person at the screen can verify**: the menu itself, the icon in light and dark, the Stop question, Gatekeeper's
first open of the notarised app, that Open Dashboard lands signed in — and everything SMAppService does for real: the
"Login Item Added" notice, Dozable's row in System Settings › General › Login Items & Extensions and its switch, the exact
shape of `launchctl print` for the real job, and a login after a reboot (the test Mac). Over ssh:
`launchctl print gui/$(id -u)/com.dozable.app.daemon`, `doz daemon status --json | jq .loginItem`,
`/Applications/Dozable.app/Contents/MacOS/Dozable --login-status`, `log show --predicate 'subsystem == "com.dozable.app"'`.
