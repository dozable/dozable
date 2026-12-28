# The engine and the daemon

Part of the engineering guide; the cross-cutting rules are in [CLAUDE.md](../../CLAUDE.md).

The daemon is the code's "host": `HostServer`, `HostCore`, `HostClient`, `HostLauncher` and the `DozableHost` target keep that name.

## Where its code lives

A bare file name is in `Sources/DozableKit/`.

| Path | What |
|---|---|
| `Sources/DozableKit/Sandbox.swift` | The `Sandbox` actor: boot (images, golden-disk bake, APFS clone, VM), lifecycle via the planner, exec, sessions/attach |
| `Phase.swift` | `Phase` and `LifecyclePlanner` — each operation's steps as DATA (incl. stop / resetToImage / delete), so the invariants are unit tests |
| `VirtualMachine.swift` | Direct VZ ops; `PinnedIdentity` (machine id + MAC); `DozableVMM`, `AdoptingInstance`, `AdoptingAgent` — restore into a new process |
| `SessionConnection.swift` | One viewer's connection: HELLO/DATA/RESIZE out, SNAPSHOT/DATA/EXIT in; never delivers or sends after close |
| `DeckholdSocket.swift` | The same frames straight on a holder's unix socket (attach, watch, query, dump, send, capture, list) — the transport of the sessions on this Mac; the library knows nothing else of them |
| `Sources/DozableHost/MacSessions.swift`, `MacPlace.swift`, `HostCore+Mac.swift` | `@mac`: sessions held on THIS Mac by `deckhold-mac` — never a sandbox; fenced by default (`MacFence*`: a Seatbelt profile per session, its own proxy, folder and agent config — `--unfenced` opts out; a record keeps its mode across restart and adoption). See sessions.md, "Sessions on this Mac" |
| `DeckholdProtocol.swift` | Frame codec, `deckhold ls` parser, `GuestCommand` (every guest argv; the share re-mount script) |
| `StoreLayout.swift` | Storage layout under `storeRoot`; `PersistedSandbox` (what a new process needs to restore) |
| `DeckholdBinary.swift` | Finds the resource without `Bundle.module` |
| `EXT4Inspector.swift` | an ext4 image FILE read on the daemon — `has_journal`, clean state, the free-block bitmaps (== `dumpe2fs`'s list) |
| `DiskAccounting.swift` | per-disk unique / shared-with-parent / garbage / extents from APFS's extent map (`F_LOG2PHYS_EXT`), PRIVATESIZE cross-check; range helpers |
| `Maintenance.swift` | `reclaim()`, `rederive()`, `maintenanceAdvice()` (586's thresholds), `checkDisks()` — stopped sandboxes only |
| `RestorePoints.swift`, `FsckHelper.swift` | Restore points, custom images; e2fsck of a running-taken copy in a helper VM (on the file, over virtio-fs) |
| `KernelProvider.swift` | The pinned Linux kernel (`KernelArtifact.recommended`): override → verified cache → byte-identical seed (675: the copy a release carries in `libexec/doz/kernels/` first, then Apple's `container` copy) → download + verify archive + extract + verify kernel |
| `Resources/deckhold` | The committed static aarch64-linux-musl guest binary — see `Guest/deckhold/PROVENANCE.md` |
| `Guest/deckhold/` | deckhold's C source, `build.sh` (pinned Zig 0.16.0 + ghostty `b988efc`), `PROVENANCE.md` |
| `Sources/doz-vmtest/` | The VM integration suite (entitled executable); `NetworkSuite.swift` is `network`; `CLISuite.swift` is `cli` (`make test-cli`); `ClaudeSuite.swift` is `claude` (`make test-vm-claude`) |
| `Sources/DozableHost/HostProtocol.swift` | the daemon protocol (JSON lines, `HostOp`, results) — fields only ever added, except at a version step: 3 (0.51) renamed `workspace`→`folder` and a request's `workdir`→`cwd`/`folder`, and each side refuses the other's protocol (`HostProtocol.refusal`; `ping` and `host-stop` excepted, so either doz can see and stop the other's daemon; the CLI says `HostProtocol.skewMessage`). On-disk records keep their old keys (`doz.json` `workspace`, `sessions.json` `workdir`). |
| `Sources/DozableHost/HostCore.swift` | the daemon's model — every sandbox as a `Sandbox`, every operation, crash recovery, metrics rows; also used read-only in-process |
| `Sources/DozableHost/HostServer.swift` | `doz daemon` — the lock, the socket, the attach relay (held clients), streams, the idle loop (exit, restart in place, hand-over), quit = Hibernate |
| `Sources/DozableHost/PingStatus.swift`, `PingTimings.swift`, `HostCore+Ping.swift` | 934: a ping's answer — one gather for every ping at once, its parts concurrent with a deadline each, timed; the parts' cheap reads (one listing of the socket folder) |
| `Sources/DozableHost/ChatSupervisor.swift`, `ChatDirectory.swift`, `ChatOwnerClient.swift` | the chat server the daemon runs as its child while `chat.enabled` (stopped before the lock is let go; chat on keeps the daemon up and follows an upgrade) — [chat.md, "Under the daemon"](chat.md#under-the-daemon) |
| `Sources/DozableHost/IdleDecision.swift`, `StableExecutable.swift`, `ExecutableIdentity.swift` | 693: what an idle daemon does at each look (pure); the path a new daemon is started from (a keg's `opt` link); which program file the daemon runs and how it changed |
| `Sources/DozableHost/HostClient.swift`, `UnixSocket.swift` | the detached-child launcher, the client, socket plumbing, `ClientWire` (SandboxLab's attach wire) |
| `Sources/DozableHost/DaemonLoginItem.swift`, `LoginStart.swift`, `Launchctl.swift`; `Sources/DozableCLI/LoginItemCommands.swift` | 694: the daemon's login item — the plist, the install rule and its sync, status; the job `daemon start --login-item`, the held marker, `DaemonStarter` (a locked client kickstarts the item); launchctl and the LaunchAgents folder behind their seams; `doz daemon login-item`, the once-notice |
| `Sources/DozableHost/DaemonProcesses.swift` | 840: the launched daemon processes of this user by their argv — what `doz daemon stop` and `status` add when the store's lock says no daemon (see "The hold") |
| `Sources/DozableHost/DozableStore.swift`, `Metrics.swift` | the CLI store's files, `SandboxConfig` (`doz.json`), images → specs; the metrics DB (SandboxLab's schema) |
| `Sources/DozableCLI/` | the commands (ArgumentParser), the attach client, `doctor`; `UICommand.swift` (`doz ui`, `ui link`); `HelpExitCodes.swift` (`doz help exit-codes`, taken by `DozableEntry` before ArgumentParser, which owns `help`) |
| `Sources/DozableHost/ExitCodes.swift` | THE exit-code contract: the table (exit → name → meaning → error codes), `exit(for:)`, `ErrorAnswer` (`{"error":{"code","message","exit"}}`), `PartialAnswer` |
| `Sources/DozableHost/Settings.swift`, `TOML.swift`; `Sources/DozableCLI/ConfigCommands.swift`; `Sources/DozableWeb/WebSettings.swift` | 591 settings: the CLOSED schema (`DozableSettings.schema`), `${XDG_CONFIG_HOME:-~/.config}/doz/doz.toml` generated from it, our own strict TOML subset (no dependency), precedence flag > env > file > default with a source per value; `doz config`; the UI's Settings page route (`GET`/`POST /api/v1/settings`). 678 (`SettingsRest.swift`): a read checks Dozable's own keys at once against `coreIndexed` (no recipe read) and settles every other line — a recipe's key, a 0.37 name, an unknown key, a `defaults.image` naming a recipe agent — the first time one is asked for (`FileValues`' subscript of a core key, `resolve` of one, never do); `SettingsLazySchemaTests` pins that the result equals the eager read |
| `Tests/DozableKitTests/` | Unit tests — no VM |

## Rules that each cost a bug to learn here

- **A thread the daemon keeps drains an autorelease pool per item** (885): a `Thread.detachNewThread` that loops for
  the daemon's life has no pool of its own that ever drains, so whatever Foundation autoreleases in it — a
  `FileHandle.availableData` buffer, `JSONSerialization`'s strings and dictionaries — is kept forever. The fence's
  refusals reader (`MacFenceDenials`, one `log stream` child while a fenced session lives) leaked ~18 KB a line this way,
  ~4 lines a second from any program's sandbox refusals: 14 GB in under three days. It now reads with `read(2)` into one
  buffer, splits lines with a cursor (`LineSplitter`), handles each read (`consume`) and each line (`take`) inside
  `autoreleasepool`, and asks `log` only for the kernel's Sandbox lines that carry a fence tag (`predicate`: `processID
  == 0 AND sender == "Sandbox" AND eventMessage CONTAINS "doz-fence:"` — ANDs only, so it never drops a line `parse`
  would keep; `parse` still decides). `MacFenceDenialsTests.testPerLineMemoryStaysFlat` (malloc'd bytes over 4000 lines,
  fails without the pools), `testThePredicateIsNarrowButLosesNothing`, `testTheLineSplitter`. Any new long-lived
  reader thread gets the same pool.
- **A wire date never builds a formatter** (885): `HostWire`'s encoder and decoder used a new `ISO8601DateFormatter`
  per date — ICU under a global lock, ~0.3 ms a date, most of the daemon's CPU. The encoder uses ONE configured
  formatter (`isoFormatter()`; byte-identical: `…T00:23:30.117Z`); the decoder parses with `Date.ISO8601FormatStyle`
  first, then exactly the two formatters it used before (fractions, then none), so everything read before is read.
  `HostWireDateTests` (byte-identical output over 2000 dates, a round trip, every form read before, many threads).

- **The container's PID 1 reaps** (775): `GuestCommand.reapingInit` — `/bin/sh -c 'while :; do sleep infinity & wait $!; done'`
  — not a bare `sleep infinity`, which never reaped: what an exec or a session left behind (re-parented to PID 1) stayed
  `<defunct>` (a render killed at its deadline left 20 zombie browsers). Every shell's `wait` reaps any child while it waits.
  Not a VM input: a cold boot starts it; a restore adopts the PID 1 it had (a sandbox booted before keeps the old one until
  its next cold start). The bake and the e2fsck helper keep `sleep infinity` (short-lived). `make test-cli-exectimeout`.

- **Exit codes are ONE table, frozen** (`ExitCodes`, DozableHost): every command's exit comes from `ExitCodes.exit(for:)`
  of its error's code (`DozableExit` only names them; `fail(_:_:)` prints `ErrorAnswer`, whose `exit` is the exit the
  process takes) — no command maps a code locally. A code keeps its meaning; a new outcome gets a new `HostError.Code`,
  and the switch in `exit(for:)` is exhaustive, so it does not compile unplaced. 2 is not found only (`not-found`,
  `ambiguous`); 64 is usage (ArgumentParser's own errors, `usage`, `unclear-request`); every `invalid` value or document
  is 65 (a space file's errors: `invalid-document`); 3 carries distinct codes (`plan-changed` for a stale `ifPlan`,
  `file-changed` for a stale `ifMatch`/`ifBrief`); 75 is a partial result (`workspace up`/`down`: `partial` {done,
  remaining, retry}). Codes are only added — an older client decodes an unknown one as `failed`. A HostError no
  command caught exits through the table too (`DozableEntry`). Outside it, by design: the program's own code from
  `exec`/`run`/`attach`, `doz upgrade --check`'s 10, `doz chat ask --wait`'s 10/11/12 and the chat server process's own
  (chat.md). `ExitCodesTests`, `make test-cli` (the exit-code rows).

- **`session-transcripts` only reads** (`HostOp.isReadOnly`): `doz sessions @mac --transcripts S [--export DIR]` and the
  forget's `--dry-run` (`session-forget` with `dryRun`) answer in-process with no daemon and never start one; forgetting
  itself needs the daemon (`MacForgetTests`).

- **Every `doz exec` deadline is counted from process start and enforced by the daemon** (678: a `--timeout 3` exec
  once ran 40 s — the clock started after the client's start-up and the wake, and the guest program outlived it).
  `ExecDeadline` (DozableHost): `ProcessStart.date` is the kernel's `p_starttime`; `DozableEntry.main`'s FIRST line arms
  a watchdog THREAD (never GCD or Swift concurrency — a starved pool cannot hold it back) that `_exit(124)`s 2 s after
  the deadline. The client sends `HostRequest.deadline` (and `timeoutSeconds`, the time left, for an older daemon);
  `HostCore.exec` races the whole operation against it (`race(until:)`): at the deadline it answers
  `ExecOutput.timedOut(during: waking|starting|running)` — a wake or start under way is NEVER cancelled (it finishes in
  the background, its events gated off), the guest command is never started after the deadline, and a running one
  is killed then deleted (`Sandbox.exec`: a failed wait kills). Exit code 124 (`DozableExit.timedOut`); `--json`'s
  `timedOut` tells it from a program's own 124. `ExecDeadlineTests`, `make test-cli-exectimeout`.
- **One stuck guest never holds the daemon's answers** (678 B7: a starved guest made every exec time out, and `doz ls`
  and `doz down` hung behind it). `HostCore.guestRead` bounds a listing's guest read (`ls`'s session count,
  `sessions`) by 3 s; a guest that missed it is `unresponsive` (`SandboxInfo.unresponsive`, `ls` shows it, one note)
  and not asked again for 30 s (a lifecycle request asks again at once), and its balloon is given back. The dashboard
  says it too (`WebSandboxRow.unresponsive`: All sandboxes' "not answering" line, the sandbox page's callout). A graceful
  stop (`.stopContainer`) waits at most 30 s, then stops the VM at the VZ level and says so — the container goes to
  the Graveyard (never deallocated unclosed). `GuestReadTests`, `BalloonPressureTests`.
- **A ping never waits on a slow look.** In 934, `doz daemon status` and the "another build" note took ~4 s on a Mac with
  64 session records (44 from an older login), and pings queued behind each other. Fifteen restored tabs took ~58 s to
  attach.
  - **The cause:** `oldLoginSessions` judged every record, ended and gone ones too, and `holderLogin` ran its own
    `launchctl managername` for each record from another login. That was 44 runs a ping, on the HostCore actor.
  - **No spawn and no dial per record.** `holderLogin` takes the daemon's login state, the same for every record.
    `oldLoginSessions(running:state:)`, the fenced sessions and the programs' priorities all come from ONE listing of the
    socket folder (`HostCore+Ping.swift`).
  - **The login look is cached, off the actor.** `lookAtLogin` runs launchctl on a thread of its own
    (`LoginGeneration.stateOffThread`). There is one look at a time, every caller during it shares it, and what it saw
    is applied after it. A ping answers from the last look (`cachedLogin`, at most 30 s old); the daemon looks every
    10 s (`runLoginLooks`). `HostRequest.freshLogin` asks for a look made now: the login item's check of a surviving
    daemon and doctor send it, and an older daemon always looks anyway.
  - **`Launchctl.run` never calls `waitUntilExit` on a process that has exited.** That call costs ~70 ms even then: a
    7 ms launchctl took 75.
  - **Chat comes from its snapshot.** `ChatSupervisor.statusSnapshot` is written under a lock after every call on its
    queue, so a ping never waits on that queue.
  - **The executable is looked at once per status** (`executableStatus`).
  - **One flight with deadlines** (`PingStatus`). Pings that arrive during a gather join it, so 15 at once make one.
    - The parts run at the same time, each timed in `pingTimings`. Each has 250 ms.
    - A part that misses it keeps its last value, is named in `late` and finishes in the background. The next gather
      waits on that same run.
    - `daemon status` says "still looking at: …". Doctor asks once more, then calls the part not known, never fine.
    - The daemon's own facts (build, pid, store, program, keychain) come from the server with no actor.
  - **The per-command notes send a brief ping** (`HostRequest.brief`: `noteHostBuild`, `rawCall`'s protocol refusal,
    `hostKeychainNote`). It is answered at once on the connection's thread. `version` is the running daemon's own, so
    the note follows a rename-install, a brew relink and an in-place overwrite. An older daemon ignores `brief` and sends
    its full status. `leaveNoHost`, `busyReason`, `daemon status`, doctor and the dashboard keep the full ping.
  - **A ping of 250 ms or more leaves one line in the daemon's log**, naming its slowest parts.
  - **Tests:** `make test-cli-ping` (run by `make test-cli-startup`) uses 60 records, 45 from an older login, through
    the login seams and the fake launchctl. `daemon status --json` must take ≤ 100 ms, the ping itself ≤ 50 ms, with no
    look, and `sessions ls @mac` without `-q` must be within 50 ms of `-q`, 15 at once included. Also `HolderLoginTests`,
    `LoginLookCacheTests`, `PingStatusTests`, `ChatStatusSnapshotTests`, `LaunchctlTests` and `MacSessionsTests`.
- **A daemon never keeps a background priority it inherited** (678: a 69 s hibernate from a daemon that a background
  agent worker had autostarted — Darwin's background state passes to every child). `HostServer.run` of a LAUNCHED daemon
  calls `ProcessPriority.liftInheritedBackground()` (`setpriority(PRIO_DARWIN_PROCESS, 0, 0)`; `daemon status`
  `priorityRestored`), and both launcher spawns ask for `QOS_CLASS_USER_INITIATED`; a person's `--foreground` daemon
  keeps what they chose. `doz doctor` warns (`priority`, `daemon priority`) when doz or its daemon is clamped
  (`ProcessPriority`: the Darwin background state, the background QoS, `pti_priority`). `ProcessPriorityTests`,
  `make test-cli-startup`.
  **Nor a utility QoS, and neither do its sessions** (788: a launchd `ProcessType Standard` daemon ran at utility, pri 20 —
  mostly the efficiency cores — and every session on this Mac it held inherited it; a terminal's ran at 31). The login
  items run as `ProcessType Interactive`; a launched daemon also calls `ProcessPriority.liftInheritedUtility()` (its
  thread asks for user-initiated: a no-op under a clamp); `MacSessions.spawnAndWait` spawns the holder at
  `QOS_CLASS_USER_INITIATED` (a clamp on the daemon still wins). `doz doctor` warns separately — `clamped` keeps its
  meaning — when the daemon runs at utility (`daemon priority`, `ProcessPriority.belowNormal`) and when a session's
  program does (`session QoS`, from `daemon status`'s `heldSessionPri`: each running session → its `pti_priority`).

- **The daemon is always on, and an update still reaches it** (693, owner: "yes always on (a new setting - default on).
  change timeout default to 0 (never times out)"). `daemon.always_on` (default on, `$DOZ_DAEMON_ALWAYS_ON`, applies now —
  the idle loop re-reads it at each look) keeps a daemon with nothing open; `daemon.idle_timeout_minutes` (default 5 —
  700; 0 disables it; listed right after `always_on`) is used only when it is off. `HostServer.idleLoop` gathers the inputs and `IdleDecision` (pure,
  `IdleDecisionTests`) decides, in order: a stopping daemon does nothing; its program changed (`ExecutableIdentity`) or
  a newer recipe catalogue waits, with NOTHING live and NO client connected → fenced (or kept) sessions on this Mac:
  `handOver`; always on and started by the launcher: `restartInPlace` (a person's `--foreground` daemon exits); else
  exit; idle past the effective timeout → exit. The loop never skips its look (it used to skip everything — the
  program-change exit included — when the timeout was 0: an always-on daemon would have run an old build forever). It
  looks every 5 s when it never idles out.
  - **A daemon whose login keychain is locked is NEVER always on** (one started over ssh cannot read the Mac's Claude
    login): it exits after at most 5 minutes with nothing live, whatever the settings say, and on a program change it
    exits rather than restart where the keychain is locked. `make test-cli-keychainlocked` rows 5.
  - **Restart in place keeps one owner.** It re-checks under the server's lock that no client connected (one that did
    cancels it), closes and unlinks the socket first (so the new daemon never takes it for a live one), spawns the new
    daemon through `HostLauncher.spawn` (detached, parent launchd — never this process's child) from the STABLE path,
    removes the pid file and releases the locks as its last act; the new daemon waits for the lock as every daemon does.
    A client arriving in between autostarts a daemon of its own, which gives up once the first answers (`takeLock`).
  - **The stable path** (`StableExecutable.path`): a Homebrew keg `…/Cellar/<formula>/<ver>/libexec/doz/doz` → the
    formula's `…/opt/<formula>/libexec/doz/doz` (doz, doz-beta, doz-canary; when it exists); a tarball or install-cli
    `<prefix>/libexec/doz/doz` stays itself (that folder is swapped in place); anything else its resolved path.
    `handOver` and `restartInPlace` start the new daemon from it (`brew cleanup` deletes the old keg), and a different
    file there counts as the program `replaced` (`ExecutableIdentity.change(now:stableNow:)`) — `brew upgrade` without
    a cleanup leaves the old keg in place, so by its own path alone the daemon saw no change. `StableExecutableTests`.
    `homebrewKeg`, `formula` and `installation` live there too (`doz uninstall` uses them).
  - **Status:** `HostStatus.alwaysOn` (effective — false for a locked daemon), `keepers` (sessions on this Mac kept
    running, which keep the daemon up whatever `alwaysOn` says — 790a: `MacSessions.keptCount(store:)`, this store's
    records only: kept, not stopped, not ended by you; sessions.md, "Kept agents"), and `idleTimeoutMinutes`
    is the EFFECTIVE timeout (0 while always on). `doz daemon status` says it in one line; `doctor` says "always on".
    One warning, `DozableSettings.daemonIdleWarning` (nil unless always-on is off AND the timeout is 0: nothing then
    switches the daemon off by idling), in the same words in `doz config show` / `config set|unset` (of either key or
    `login_item`), under both rows of the Settings page (`SettingRow.warning`), in `doz daemon status` and as a doctor
    `.warn`. The defaults earn none.
  - **Tests never leave a daemon behind:** the Makefile's guarded environment sets `DOZ_DAEMON_ALWAYS_ON=off` (forced) and
    `DOZ_DAEMON_IDLE=5` (unless the run sets one) for every test target; a suite that tests always-on sets it on for its
    own daemons. `make test-cli-alwayson` (in `make test-cli` too): the default keeps a daemon up past 5× its timeout;
    `config set daemon.always_on off` makes the running one exit; a program renamed over it restarts it in place (one
    daemon, a new pid, parent launchd, the new file, no command typed). `make test-vm-upgrade` part F: the previous
    release's idle daemon and this build installed by rename (a release that predates the restart exits by itself), then
    this build's always-on daemon replaced by rename → it restarts in place; 694: its scratch LaunchAgents folder stays empty.

- **The login item: launchd never runs the daemon, and nothing is written without consent** (694; the owner approved ONE
  per-user login agent per store as the exception to "no launchd agent"). `daemon.login_item` (`ask` | `on` | `off`,
  default `ask`, NO environment variable — consent is never an environment value) — only `on` ever writes a plist; the
  default and an upgrade write nothing. `DaemonLoginItem` (pure `render` + `decide`, effectful `sync` / `status` /
  `remove`):
  - **The plist** `~/Library/LaunchAgents/com.dozable.daemon.<8 hex>.plist` (the store path's hash, as its socket folder —
    `MacPlace.storeHash`; doz-dev's store never collides), 0644, written atomically, an XML comment naming the store and
    how to remove it. `ProgramArguments = [<stable doz>, daemon, start, --login-item, --store, <store>]` (doz itself, never
    `sh`), `RunAtLoad`, `StartInterval 900`, `LimitLoadToSessionType Aqua`, `AbandonProcessGroup`, `ProcessType Interactive` (788: under `Standard` the daemon and every session it held ran at
    utility QoS, pri 20 — mostly the efficiency cores),
    `StandardOutPath`/`StandardErrorPath` = `<store>/login-item.log` (cut back above 256 KiB), `EnvironmentVariables
    {XDG_CONFIG_HOME}` only when set and not the default. Never `KeepAlive`, `Sockets` or `MachServices`.
    `DaemonLoginItemTests` round-trips it through `PropertyListSerialization`.
  - **The rule**: present ⇔ `login_item == on` AND (`always_on` OR ≥ 1 kept session — `HostServer.keepers`; 790a: a keep,
    unkeep, end or stop re-runs the rule with `mode: .command`, so a kept agent installs the item and the last one gone
    removes it) AND no app-owned job (`com.dozable.app.daemon`, the menu bar app's SMAppService agent; loaded AND its program
    still on disk — one whose program is gone counts as absent. Its program is the app's own executable named RELATIVE
    to the bundle (`BundleProgram`), so `print` shows no absolute path: then it counts while a plist path in a bundle that
    `print` names, or an installed `Dozable.app` in /Applications or ~/Applications (`MenuBarAppPlaces`; a test run: the
    seam), is there — `DaemonLoginItem.appJob`, menu-bar-app.md "Start at Login"). `sync` is called by `doz daemon login-item on|off`,
    `doz config set|unset` of the daemon's settings, the web settings route (`daemon.always_on` only: `daemon.login_item` is `ui: false` — consent is given on the Mac, never
    from the dashboard, where under `doz ui --lan` another device could ask; the route refuses it and the Settings page
    shows it read-only; `ServeRulesTests.testTheWebUIRefusesTheLoginItem`),
    onboarding's answer, and each daemon's start — which ONLY rewrites a stale program path or removes (`Mode.daemonStart`;
    with no plist it looks at nothing). Load: `launchctl bootstrap gui/<uid> <plist>` (best effort: from ssh the file is
    still written and "it loads at your next login" said); unload: `bootout gui/<uid>/<label>`, then unlink.
  - **The job** (`LoginStart`, `doz daemon start --login-item`, hidden): (a) `<store>/daemon.held` newer than
    `kern.boottime` AND written in this login (790b: the marker records its login's asid; a hold from a login that has
    ended is no hold — the 28 Nov outage's "kickstart started nothing while held"; a marker without one keeps the boot
    rule) → nothing; (e) 790b, a SURVIVOR: a daemon answers whose `HostStatus.login` is `dead` or `background` while this
    job's login is `live` and not the same (`loginSession` differs, or either is unknown) → `daemon-handover` (reason
    `dead-login`; a live daemon refuses it): the old daemon stops its keeper, reads each running kept agent's
    conversation, marks it `MacKeep.loginResume` and ends its holder (never "ended by you"), hibernates its sandboxes
    (`shutdown(prepare: true)`, the guarded test end skipped), answers and exits; the job waits ≤ 120 s for it to go, logs
    `replace-survivor`, then (d). The new daemon's keeper resumes each kept agent with `loginResume`, `waiting: login`, or
    a record of an older login whose program is gone (a reboot) — `keeperLoginStart`: a No-fence bypass agent needs a
    standing consent (`StartConsent`; else `waiting: consent`), then `macReopen` from the record (`--resume ID`, the same
    flags), `KeepPolicy.resumedAtLogin` (`lastRestartBy login`, never in the streak); running agents that were not kept
    are listed (`SessionRow.oldLogin`, `HostStatus.oldLoginSessions`, a `health.old-login` notice once) — never
    restarted — when their login ENDED; 797 (D-F10): one in a background login that did not end (the survivor was a
    daemon over ssh) is no lost login — an unfenced Claude Code agent is restarted into the desktop login, the rest
    adopted (sessions.md, "Another login is not an ended login"). Only this store's socket is asked: another store's daemon is never a survivor (13h); (b) a daemon answers → nothing, unless it cannot read the login keychain and runs nothing
    (no sandbox, preparation, fenced or kept session — `HostStatus.fencedSessions`/`preparations`) while this session can:
    it is asked to stop, then (d); (c) always on off and nothing kept → nothing; (d) `HostLauncher.spawn` from the stable
    path, wait ≤ 90 s for the socket. One line in `login-item.log` per action (the app's job has no StandardOutPath, so doz
    writes its own); always exit 0; ≤ 300 ms when nothing is to do. `LoginStartTests`.
  - **The hold** (decision 7; 840: always, and FIRST): every `doz daemon stop` writes `daemon.held` before it asks the
    daemon to stop, whatever `daemon.always_on` says; the job starts nothing until the next boot, or until any daemon
    starts (`HostServer.run` and `DaemonStarter.start` remove it). The answer says "it stays stopped until a doz command
    or your next login" while always on is on (with it off the line is not said; the marker is written all the same).
    840 (#741): a client that LOST its daemon respects it too (`LoginStart.isHeld`, `HostClient.connect(respectStop:)`):
    `doz attach`'s reconnect loop (`ReconnectRule`) starts no daemon while a stop holds, and never one for a session that
    has ended (818's panel — nothing it shows needs a daemon); its FIRST connection is the person's command and starts
    one as before. A stop whose daemon was replaced as it let go (an older doz's client still autostarts) stops the
    successor too, at most twice, and says so; `stopHostShowingProgress` stops waiting once another pid holds the store.
    With no lock held, stop looks in the process table (`DaemonProcesses`: this user's `daemon start --foreground
    --launched --store S` argv only) — this store's (starting before it takes the lock, exiting after it let go) are sent
    SIGTERM, another store's are named with `doz daemon stop --store S`. `doz daemon status` only looks (`autostart:
    false` throughout; a daemon that holds the lock but does not answer is reported as starting or stopping, never an
    error) and names the same processes (`unlocked`, `otherStores`, `stopping` in `--json`); it exits 0 either way, as
    every status command does. `DaemonStopStatusTests`.
  - **What "locked" means** (790c F8): `HostSessionKind.lockedReason` takes the session's attributes as a first look
    only — a tool shell with no tty in the live desktop login (how agents drive doz) carries no graphic-access bit —
    and decides by the login (`LoginGeneration`: Aqua plus the user lookup) and the keychain's own unlock state
    (`SecKeychainGetStatus`): live and unlocked is never "ssh" (`HostSessionKindTests.testAToolShellInTheLiveLoginIsNotSSH`).
  - **The locked-Keychain guard** (decision 8, `DaemonStarter`): a client that would autostart a daemon from a session
    where the login keychain is locked (ssh), while a login item is LOADED (`launchctl print` = 0: this store's, or the
    app's), runs `launchctl kickstart gui/<uid>/<label>` instead, waits 15 s for the socket and says in one line "doz: this
    is a background login (ssh): the daemon was started in your desktop login instead (its login item)"; on failure today's
    start with today's warning. 795 (D-F8: after `brew upgrade` the first `doz` came over ssh and the new daemon started
    there): this store's item WRITTEN but not loaded (an upgrade's rewrite from ssh, which launchd refused) is first loaded
    into the desktop login — `launchctl bootstrap gui/<uid> PLIST` (`DaemonStarter.bootstrappedItem`; never one switched
    off in System Settings, never the app's SMAppService job; it fails harmlessly when nobody is at the desktop) — then
    kickstarted (said: "loaded there now"). `DaemonLoginItemTests.testFromABackgroundLoginTheDaemonStartsInTheDesktopLogin`
    (a fake launchctl and a scratch LaunchAgents folder — the real ones are never touched). `doz daemon restart` from
    such a session while the running daemon can read the keychain and no item is loaded (or loadable) is REFUSED
    (`HostRestart.lockedRefusal`); `stop` is allowed.
  - **Status, without a daemon too:** `doz daemon status --json` carries `loginItem` (`LoginItemStatus`: setting, owner
    doz|app|none, label, path, program, installed, loaded, disabled — `print-disabled` —, stale, wanted, note) and `held`,
    filled by the CLI (never the daemon's ping); with no daemon it is `{running: false, store, held, alwaysOn, loginItem}`.
    `doctor`'s "login item" row: not set up, missing, not loaded, switched off, stale, a locked daemon. All read only.
  - **The login generation** (790b, `LoginGeneration.swift`, `AgentHealth.swift`): the daemon records its audit session
    id (`SessionGetInfo`'s session id = `getaudit_addr`'s `ai_asid`) in `HostStatus.loginSession`, each holder it starts in
    `MacSessionRecord.loginSession`. Live/dead is decided by `launchctl managername` run BY the daemon (`Aqua` = live; a
    Terminal of a live login counts) plus `getpwuid_r` of its own uid: both failing is `dead` (the outage: "Could not get
    manager name." exit 6, `id -un` the bare uid); anything else not `Aqua` is `background` (ssh). The asid never decides
    alone (the same asid = the same login: never a survivor; unknown: the probes decide). 934: it looks every 10 s, off
    its actor (`runLoginLooks`; a ping answers from the last look, `freshLogin` asks for one made now — see "A ping never
    waits on a slow look"), and every 5 minutes (`runHealth`) again with DNS (`getaddrinfo`, 3 s, its own thread) and one credential-less HEAD of the model's
    API (ANY HTTP status is up): in a live login their failure is "network trouble" — said (`health`, the health feed),
    nothing restarted. A daemon whose login is not live restarts no kept agent (`waiting: login`). `daemon status`:
    `login: live|dead (since …)`; doctor's "live login" row, and an "older login" row naming Dozable's own programs and
    Claude Code's background host started before the running WindowServer (`StrandedProcesses`; not looked at in a test).
    Each automatic restart's note says what it lost (`lostWords`: the turn in progress, the child programs with their
    listening ports from the keeper's 15 s tick — `ChildProgram` —, anything scheduled inside its session).
  - **The seams** (`Launchctl.swift`): `Launchctl` is `/bin/launchctl`, or `DOZ_TEST_LAUNCHCTL` in a test run;
    `LaunchAgentsFolder` is the real folder, or `DOZ_TEST_LAUNCH_AGENTS_DIR`; `DOZ_TEST_BOOT_TIME` stands in for the boot;
    790b: `DOZ_TEST_LOGIN_SESSION` (the asid; with it `managername` asks the launchctl seam — the fake answers
    `FAKE_LAUNCHCTL_MANAGERNAME`, `fail` = exit 6), `DOZ_TEST_HEALTH_USER=fail`, `DOZ_TEST_HEALTH_DNS=ok|fail`,
    `DOZ_TEST_HEALTH_API` (a loopback URL), `DOZ_TEST_HEALTH_INTERVAL`; a guarded run without them looks at nothing of the
    real login (no asid, live).
    `TestSafety` STOPS a guarded process that would run the real launchctl or touch the real folder; a LOOK with no seam
    (`forLooking`) looks at nothing. The Makefile sets a scratch folder and `Scripts/launchctl-refuse.sh` for every test
    target; `make test-cli-daemon` (`CLIDaemonSuite`, `Scripts/fake-launchctl.py`: records argv, keeps a state, runs a
    kickstarted job without `DOZ_TEST_KEYCHAIN_LOCKED`) checks rows 1–13 (13: a simulated dead login — `CLIDaemonLoginRows.swift`). Uninstall and nuke boot out and remove THIS
    store's item (listed in what they remove) and list other stores' read-only.
- **A daemon stop shows its progress** (`HostStop.swift`): `host-stop` streams, per sandbox, a
  `started` "hibernating X" and a `step` "hibernated X (snapshot …)" / `failed` (why + "shut down
  instead") — `HostEvent.startedAs` ties an end to its differently-worded start — then the daemon's own
  last step, and answers `HostStopResult` (rows; an older daemon answers the string "stopped", still
  read). `Sandbox.prepareForExit` returns its `ExitOutcome`. Every stopping client uses
  `stopHostShowingProgress` (the CLI's progress view: animated on a tty, plain lines else) or, in the
  UI, Restart daemon's operation (`WebOperation.lines`). A daemon that dies mid-stop: the client reports
  what it saw (`HostStopView.seen`), never hangs. `make test-cli-hoststop` (in `test-cli` too).
- **A guarded stop ends its store's sessions** (751). The sessions on this Mac are NOT the daemon's to stop: their holders
  (`deckhold-mac serve`) daemonise and outlive it by design (sessions.md, "The holder"), so a person's `@mac` sessions —
  a workspace's fenced manager among them — keep running across `doz daemon stop`, an update and a restart, and the next
  daemon adopts them. A test that forgets `workspace finish` used to leak those holders on the runner. So in a guarded test
  run only, and only for a store that is not the default one (`TestSafety.endsHeldSessionsAtStop`: `guarded` and no
  `storeViolation`), `HostServer.shutdown` first ends every running session THIS store holds (`HostCore.macEndHeldAtTestStop`
  → `MacSessions.end`: by its record and the pid its own holder names on this store's socket folder — HUP, TERM, KILL to
  that group only, the requested end so no crash line — never a process found by name), and the holders exit with their
  programs; the log says "a guarded test run: ended N session(s) on this Mac this store held". Outside a test nothing
  changes. A test that proves the survival itself keeps them with `DOZ_TEST_KEEP_MAC_SESSIONS=1` in the daemon's
  environment (`TestSafety.keepMacSessionsVariable`): `make test-cli`'s harness (`CLIHarness`) sets it by default, since
  its suites check exactly that (e.g. `make test-cli-workspace` row 22, the fence's daemon-stop rows); its T9 row starts a
  daemon without it. `TestSafetyTests.testOnlyAGuardedStopOfAScratchStoreEndsItsHeldSessions`, `make test-cli-workspace` T9.
- **The sandbox follows the Mac's time zone**: `GuestTimeZone` — the zone's TZif bytes from
  THIS Mac's `/usr/share/zoneinfo` (portable to glibc and musl; the Alpine lab has no tzdata) — written to
  `/etc/localtime` (+ `/etc/timezone`) by `prepareGuest` at every fresh boot and by `.resyncClock` at
  every wake (best effort; no new planner step). The daemon sets it (`HostCore.guestTimeZone`: the setting
  `sandbox.timezone` = `mac`, read NOW with `NSTimeZone.resetSystemTimeZone()`, or a zone) at adopt,
  every named request and every `ensureRunning`. The facts say it (`sandbox.timezone`).
  `DOZ_TEST_MAC_TIMEZONE` (a name, or a file holding one, read at each look) stubs the Mac's zone;
  `make test-cli-timezone`.

## A sandbox's conversations for a run's archive

At finish, while a sandbox agent's VM still runs (`SandboxTranscriptExport`, the daemon's `DaemonSandboxTranscripts`): an exec
lists the regular `<uuid>.jsonl` files of `~/.claude/projects/<slug of /workspace>/` with their times, and each one modified
since the run began is read as a one-member tar on the guest stream (the `copy` operation's way; a link or anything but a
regular file is refused), then checked on the Mac by `TranscriptCopy`'s content rules. A sandbox not running is never woken
("not running: its conversations stay on its disk"); nothing in a VM is ever discarded.
