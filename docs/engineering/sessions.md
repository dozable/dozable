# Sessions: saved screens, boot logs, bridges, status

Part of the engineering guide; the cross-cutting rules are in [CLAUDE.md](../../CLAUDE.md).

## Where its code lives

| Path | What |
|---|---|
| `Sources/DozableKit/SavedScreens.swift`; `Sources/DozableHost/TerminalLayout.swift`; `Sources/DozableWeb/WebSessionMemory.swift` | 593 §9: the sessions' saved screens (`<sandbox>/screens/NAME.{vt,txt,json}`; the capture is `Sandbox.captureScreensLocked`, the `.captureScreens` step); the web UI's terminal layout kept by the daemon (`terminal-layout.json`); their web projections and the layout's strict decoder |
| `Sources/DozableHost/BootLogs.swift`, `BuildLogs.swift`; `Sources/DozableWeb/WebBootLogs.swift` | each sandbox's kept boots (`<sandbox>/boots/`), the recorder, the one renderer; 617: each image's last build log (`<store>/build-logs/`); the web's Boot log and build log projections |
| `Guest/deckhold/deckhold.c` (`ps_*`), `Sources/DozableKit/ProgramStatus.swift`; `Sources/DozableHost/SessionStatus.swift`, `HostCore+Status.swift`; `Sources/DozableWeb/WebSource/app/components/agent-status.js`; `Sources/doz-vmtest/StatusSuite.swift` | 612: what the agent is doing (OSC 7501) — deckhold's consumer (answers the query, keeps the records, WATCH/STATUS), the parsed record, the daemon's model + watchers + events, the page's chips and notices; `make test-vm-status`, `make deckhold-status-check` |
| `Sources/DozableHost/MacKeep.swift`, `HostCore+Keep.swift`; `Sources/DozableCLI/SessionKeepCommands.swift`; `Sources/DozableWeb/WebSource/app/components/keep-running.js`; `Tests/DozableCLITests/KeepPolicyTests.swift`; `Sources/doz-vmtest/CLIHostKeepRows.swift` | 790a: kept agents — the record (`MacKeep`), the pure policy (`KeepPolicy`), the keeper (the exit hook, the backstop tick, the restart, "stopped restarting" and its Ask, the workspaces' policies, the login item), `doz sessions keep|unkeep`, the dashboard's chip, line and Keep running switch; `make test-cli-host` KR1–KR9 |
| `Sources/DozableHost/Schedules.swift`, `HostCore+Schedules.swift`; `Sources/DozableCLI/ScheduleCommands.swift`; `Sources/DozableWeb/WebSource/app/components/ws-schedules.js`; `Tests/DozableCLITests/ScheduleTests.swift`; `Sources/doz-vmtest/CLIHostScheduleRows.swift` | 791f: schedules — the record and the pure policy (due times, quiet hours, a tick's outcome), the daemon's tick and typing, `doz schedule`, the Schedules table; `make test-cli-host` SC1–SC8 |
| `Guest/deckhold/deckhold.c` (`send_grid`), `Sources/DozableKit/ScreenGrid.swift`; `Sources/DozableHost/HostCore+Grids.swift`; `Sources/DozableWeb/WebGrids.swift`; `Sources/doz-vmtest/GridsSuite.swift` | 648: painted thumbnails — deckhold's GRID (the screen as cells, from libghostty-vt's render state), its decoder and the contract (`ScreenGrid`, inert text), the daemon op `session-grids`, `POST /api/v1/grids`; `make deckhold-grid-check`, `make test-cli-grids` |
| `Sources/DozableTUI/TerminalFrameFilter.swift` (`TerminalFrameFilter`, `CursorReplyTaker`); `Sources/DozableCLI/TerminalFrame.swift`, `AttachClient.swift`; `HostServer.AttachState` (`watch`, `admit`); `Tests/DozableCLITests/TerminalFrameTests.swift` | 823: the terminal frame (`ui.terminal_frame`, `doz attach --frame`) and watching (`--watch`, the menu's w / c) — see "The terminal frame and watching" |
| `Guest/deckhold/deckhold.c` (`ctrlz_*`, `F_CONTINUE`); `Sources/DozableKit/DeckholdProtocol.swift` (`continueRequest`, `cont`), `SessionConnection.swift` (`.continued`); `Sources/DozableHost/HostCore+Mac.swift` (`macFg`), `HostCore+SessionInput.swift` (`sessionFg`), `HostCore+Status.swift` (`sessionContinued`), `HostServer.startContinuedPush`; `Sources/DozableCLI/SessionCommands.swift` (`SessionsFg`), `MenuPanel.swift` (`z`); `Tests/DozableCLITests/SessionFgTests.swift`; `Sources/doz-vmtest/CLIHostSuspendRows.swift` | 865: Ctrl-Z in a held session — see "Ctrl-Z in a held session"; `make test-cli-suspend` SZ1–SZ6, `make deckhold-mac-check` |
| `Sources/DozableHost/SessionReference.swift`; `Sources/DozableCLI/SessionRefCommand.swift`, `CopyOut.swift`; `MacSessions.processFolder`/`liveFolder` (`SessionRow.cwd`); `Tests/DozableCLITests/SessionReferenceTests.swift`; `Sources/doz-vmtest/CLIHostRefRows.swift` | 855: a session's reference (`doz sessions ref`, Ctrl-] y, a click on the frame's name), its folder in the frame, the live folder — see "A session's reference" under "The terminal frame and watching" |

## Typing into a session and its screen now (`doz sessions send` / `screen`)

`Sources/DozableKit/SessionInput.swift` (keys, frames, receipt, `LiveScreen`), `Sandbox.sendInput` / `liveScreen`,
`Sources/DozableHost/HostCore+SessionInput.swift` (ops `session-send`, `session-live`), `SessionsSend` / `SessionsScreen`
in `SessionCommands.swift`; `SessionInputTests`, `SessionsSendCommandTests`, `make test-cli-sessionsend` (also run by
`make test-cli-sessions`).

- **The acknowledgement needs no deckhold change.** deckhold handles one client's frames IN ORDER (`client_frames`):
  DATA goes to the program's input buffer, QUERY is answered with one INFO line. So a send is ONE `deckhold pipe` with
  DATA frames (≤ 16 KiB each, ≤ 64 KiB in all) then QUERY, its stdin KEPT OPEN until the INFO frame arrives
  (`pipe_mode` stops relaying at stdin's EOF) — the INFO frame proves every byte before it is in the buffer.
  NOSESSION → no such session (exit 2), EXIT → it ended (exit 2). It proves arrival, not that a TUI acted on it:
  `--then-screen[=MS]` reads the screen back in the same call.
- **The text, each key and Enter are separate writes** (`SessionInput.pieces`, `HostRequest.inputPieces`; the daemon
  splits an older client's trailing CR off too), `SessionInput.settle` apart (60 ms + 4 ms a KiB, ≤ 0.5 s), one QUERY at
  the end. In one burst a TUI takes everything as a paste: Claude Code kept the CR of `--text <236 bytes> --enter` inside
  its input box and never submitted. `test-cli-host` and `test-cli-sessionsend` check it with a raw-mode program that
  prints the size of each read (the Enter must be a read of its own; a CR inside `--text` is the control).
- **A send wakes, never cold-starts** (an off sandbox has no sessions: exit 3; `--no-wake` on a sleeping one: exit 3),
  waits for the wake's background steps (`afterWakeSettled`) and gives the memory balloon back first (input is work).
- **`screen` is read-only**: answered in-process with no daemon (the saved screen), never wakes unless `--wake` (then it
  needs the daemon). Running: `deckhold dump`, bounded like every listing read (`guestRead`: an unresponsive guest gets
  its saved screen, `reason: unresponsive`). Plain output is the rows only — the dump's `cursor=… size=… screen=…`
  line is parsed into `--json`'s `cursorX/cursorY`, `cols/rows`, `screen` (`primary`/`alt`), with the daemon's status.

- **`doz sessions wait`** (`session-wait`, `HostCore+SessionWait.swift`) opens a WATCH connection of its own (the
  holder answers with the status now, then each change) and returns at the first state in `--until`; done/error that
  outlive the program count (the daemon's kept status); the program ending first is exit 2; the timeout (at most a day,
  whatever is asked — a client that left must not leave a watcher) answers `timedOut`, exit 124. Never wakes.

- **A session's `command` is the holder's line, cut at 255 bytes** (deckhold's fixed buffer — mid-argument for a long
  `--append-system-prompt`): it stays for the people and older readers, and `sessions --json` adds `argv`, WHOLE, from
  the daemon's record (`SessionRecords`, `HostCore.withOpenedAt`; nil for a session this daemon's doz did not open).

## Sessions on this Mac (`@mac`)

`Sources/DozableHost/MacPlace.swift` (the name, refusals, the socket folder's rules), `MacSessions.swift` (records,
open, end, adopt, screens), `MacSessionsEnvironment.swift` (the allowlist), `HostCore+Mac.swift` (routing),
`HostServer.attachMac`, `Sources/DozableKit/DeckholdSocket.swift` (the transport), `Sources/DozableCLI/MacCommands.swift`;
`MacPlaceTests`, `MacSessionsEnvironmentTests`, `MacSessionsRecordTests`, `DeckholdSocketTests`, `make test-cli-host`.

- **A place, never a sandbox.** `HostCore.perform` routes `@mac` to `performMac` FIRST — no `Managed`, no `Sandbox`;
  a proxy and placeholders exist ONLY inside the fence (below), per session; `MacPlace.operations` are the session ops
  (and `net` for a fenced session); everything else is `MacPlace.refusal` (daemon side) and `MacCLI.refusal` (the CLI's
  entry, for a command that names `@mac` before `--`).
- **The mode** is decided once, by the CLI, for a NEW session: `--fenced`/`--unfenced` (a fenced-only flag means
  fenced) > `DOZ_MAC_FENCE` > `mac.fence` > `on` (`Run.fencedOnMac`; the default flipped from off in 683 M6). A fenced
  open carries `macFence`; the daemon never reads the setting. The record keeps the mode (`MacSessionRecord.fence`, nil =
  unfenced — every record written before the fence existed): restart, `resume`, adoption and a gone session's restart
  open from the record, never from the setting. `make test-cli-fence` ("M6" rows) checks the default, the precedence
  and an unfenced record restarted and adopted under the fenced default; `make test-cli-host` is the unfenced session
  as before, every open with `--unfenced`.
- **The holder is `deckhold-mac serve`** (`MacDeckhold.locate`), started by `posix_spawn` (SETSID, CLOEXEC_DEFAULT,
  signals default, stdin /dev/null, stdout+stderr `<store>/mac-sessions/NAME.log`, cwd `--folder`) — never `sh -c`.
  `serve` daemonises (its child's parent becomes launchd) and returns once its socket listens: holders outlive the
  daemon by design. No session keeps the daemon alive.
- **The socket folder** is `confstr(_CS_DARWIN_USER_TEMP_DIR)` + `dh-<8 hex of sha256(store path)>` (never `$TMPDIR`):
  made 0700 and `lstat`-checked on every use (a folder, not a link, ours, 0700 — else nothing is read or made). Names
  ≤ 32, every path < 104 bytes. `Workspace.refusal` refuses it (and anything holding it) as a workspace. It is made
  only where a session or a fence is (`open`, `prepareFence`) — working out a fence's places (`fencePlaces`) makes
  nothing. It lives OUTSIDE the store and is named by the store's path, so a store deleted and made again at that path
  finds the old one's ended sessions: an ended session with no record in THIS store is not listed (`rows`) and its files
  go at adoption (`MacSessionsRecordTests.testAnEndedSessionWithNoRecordIsAnotherStoresAndGoes`).
- **The DeckholdSocket transport** speaks the frame protocol straight on the socket: one reader thread, a writer task,
  the descriptor closed ONCE by the reader after the writer let go. A socket that is gone answers as `deckhold pipe`:
  EXIT from `NAME.exit`, else NOSESSION.
- **Records** (`<store>/mac-sessions/sessions.json`, 0600; on-disk keys kept — `workdir` is the session's folder, shown as `folder` in `doz sessions --json`): argv, workdir, environment NAMES, openedAt, holder sha256,
  pid, `bypassed`, `fence`, `claudeSessionID` (the learned conversation), `claudeSessionIDs` (every conversation it was
  seen holding, oldest first, at most 64 — `macLearnClaudeID` appends; a restart keeps them; the export copies exactly
  these), `size` — fields only ever added. A daemon start ADOPTS (`MacSessions.adopt`): a live socket is watched (statuses, `session-status`
  events under the place name `@mac`); a socket nothing answers is unlinked (only our own socket, in our folder); a
  record with no socket is ended (its `.exit`) or **gone** (rebooted, holder killed). Looking reads the folder
  in-process — no daemon.
- **`sessions.json` is decoded once per version of the file** (885, `MacSessionRecordsCache`, process-wide): an entry is
  the file's device, inode, size and mtime (ns) and what it decoded to; every `records()` (and `keptCount(store:)`)
  `stat`s the path and decodes again only when one differs — another process's write (an atomic rename, a new inode) is
  read at once. `writeRecords` puts in what it WROTE, decoded from the written bytes (never the writer's own values —
  dates are milliseconds on disk), keyed by the written file's own `fstat` before the rename
  (`SavedScreens.writePrivate(_:to:written:)`): the writer is never served the version before its write. A lock; the
  records handed out are values. A request no longer decodes the file 3–5 times. `MacSessionRecordsCacheTests`.
- **`sessions @mac` with `session` set** answers that one session's row alone (only its socket dialled); with none,
  every row. `MacSessionsOneRowTests`, `DeckholdSocketTests.test_list_only`.
- **The environment is an allowlist** (`MacSessionsEnvironment.build`), never the daemon's passed on; `PATH` from the
  login shell once (a guarded run never runs it: `DOZ_TEST_MAC_PATH`, else path_helper's list); `-e` refuses only
  `CLAUDECODE` / `CLAUDE_CODE_*`. `DOZ_TTY` in a session is deckhold's own.
- **`doz run`'s exit code** (687): the client returns the code of the ended notice (`ClientWire.Ending.exited`). A
  program that ended BEFORE the attach (`sh -c 'exit 3'`) used to be refused by `attachMac` (not running → exit 2, the
  code lost); now `attachMac` answers an `.ended(code)` session as a sandbox's pipe answers one — attached, its last
  screen (`endedScreen`'s VT), then the ended notice with its code. A signal death is the holder's 128+N; a detach 0;
  `-d` returns at start. A sandbox's `doz run` already had this (deckhold's pipe answers EXIT). `make test-cli-host`,
  `make test-cli-fence` (the 687 rows).
- **End** is HUP → TERM → KILL of the program's group (the pid its holder names, still that group). **Restart** opens
  again from the record (it keeps the argv as opened) — `HostCore.macRestart`, then `macReopen`. For `claude`
  (685 M1) the argv is rewritten by the pure `MacPlace.restartArgv` (`MacPlaceTests`' table and its generated-argv
  invariant: **never `--continue` beside `--session-id`** — Claude refuses it and exits at once, the bug seen on a real
  Mac): every conversation choice is taken out (`--session-id`, `--continue`/`-c`, `--resume [X]`/`-r`/`--resume=`, a bare
  picker, `--fork-session`; a value is never read as a flag) and ONE is put back where the first was — the id Claude
  holds NOW (`<claude config>/sessions/<pid>.json`, read before the program ends), else the record's learned
  `claudeSessionID`, else the argv's `--session-id`/`--resume` id: `--resume ID` when `<projects>/<folder>/ID.jsonl`
  exists, else `--session-id ID` (it never talked); no id → `--continue` when the folder has a conversation, else
  nothing (said). `--fresh` adds nothing. A private fenced session reads its own `agent/sessions` and `agent/projects`.
  **The learned id**: `macLearnClaudeID` reads ONLY `<sessions>/<pid>.json` (a regular file, no link, ≤ 64 KiB, a UUID
  `sessionId`, lower-cased — `MacPlace.claudeHeldSessionID`) 10 s after an open, when the session turns idle after
  working (≤ once a minute: `/clear`, `/resume` move it) and before a restart or end; guarded runs read the sibling of
  `DOZ_TEST_CLAUDE_PROJECTS` (`MacPlace.claudeSessions`). **Exited at once**: after a reopen the daemon polls QUERY every
  100 ms for 2 s; a program that ended in that window is an ERROR — "session S on this Mac exited at once (exit N) — its
  last lines: …" (the last 5 non-empty rows) — and its last screen becomes the session's saved screen; one that comes
  up has the screen of the run before removed. `make test-cli-host` (the fake claude carries Claude's real refusals).
- **Bypass**: allowed only when the session's own argv asks (`MacPlace.bypassesPermissions`), recorded and marked; never
  added.
- **Bridges** (unfenced): OSC 52 as for any session; the open-URL and open-file markers are dropped (`HostCore.bridge`) — a fenced session's are below.
- **Saved screens** in `<store>/mac-sessions/screens` (`SavedScreens`' directory variants): the periodic capture and a
  daemon stop; a gone one keeps its last — what `screen` shows, said "gone". **An ended one keeps its LAST screen**
  (685 M1): the holder runs with `serve --final` (deckhold.c, `__APPLE__` only — the guest's bytes are unchanged,
  `make deckhold-verify`) and, after its last read of the program's output, writes `NAME.final.vt` (a SNAPSHOT) and
  `NAME.final` (the DUMP text), 0600, in the socket folder, BEFORE `NAME.exit`; a new holder under the name removes
  them. The capture turns them into the saved screen (reason `exit`, `MacSessions.keepFinalScreen`) and drops an older
  screen of an ended session; `session-live`/`session-screen` of an ended session answer that last screen (`reason:
  "ended"`, `exitCode`) — a daemon-less look reads `NAME.final` where it lies, writing nothing (`endedScreen`); `forget`
  removes them. An older holder writes none: "no last screen (it was started by an older doz)".
- **The dashboard**: Sessions (`#/sessions`, every session with every sandbox's — web.md, "Sessions — every session in one
  list"), its own routes and `serve.mac_sessions` — web.md, "This Mac". A session's pane may show framed by its workspace
  (`#/w/NAME/agent/AGENT` — web.md, "An agent's screen").
- **Daemon stop / uninstall / nuke**: stop says how many keep running (`HostStopResult.macSessions`); uninstall asks
  whether to end them; nuke ends them and removes the socket folder.

### Holding a program here (`doz hold`, 828)

`Sources/DozableHost/Hold.swift` (pure: `HoldNaming`, `HoldDefault`, `HoldConfigs`, `HoldCommand`, `HoldDecision`),
`Sources/DozableCLI/HoldCommand.swift`; `HoldTests`.

- **No path of its own.** Starting is `doz run @mac`'s open (`Run.open`: the same request, refusals and lines) with
  `--folder` always sent (an unfenced hold never runs in the home folder) and `--session`; attaching is
  `doz attach @mac`'s (`AttachClient.run`, `stay: true`: the not-running panel). The fence is `hold.fence` (default
  off; flags first) — `mac.fence` is `doz run @mac`'s only.
- **The mark.** `MacSessionRecord.hold` (`MacHeld`: what decided its command) is set by the daemon on a NEW open whose
  request carries `hold` (`HostProtocol.holdVersion`, 5: an older daemon refuses rather than opening an unmarked
  session) and cleared on every other new open (`markHold` — a same-name record never lends its mark); a restart keeps
  it (`MacSessions.open`'s `previous`). nil decodes from every older record. `SessionRow.hold` carries it.
- **The decision is one pure function** (`HoldDecision.decide`): no session of the name → start; hold's own in the
  same folder (compared by `realpath`) → attach (running; a different command asked now is said, not used) or the
  panel (ended or gone); a session hold did not make → refused, naming its owner; the name in another folder →
  `<parent>-<folder>[-NAME]`, else refused (`conflict`, exit 3 — the exit table's "not possible now"; 2 is "not found"
  only). `--session` has no fallback.
- **Names**: `HoldNaming.slug` is the dashboard's `workspaceNameFrom` rule; too long → `ManagerLaunch.sessionName`'s
  form (start + `-` + 4 hex of sha256), the `-NAME` suffix never cut.
- **What a bare hold runs** is ONE resolver, `HoldDefault.resolve(folder:)`, an ordered list of sources (v1: the
  login shell) — a later source (the folder's project file, its workspace, a per-user default) goes ahead of it.
- **One `--settings` (928).** A built-in whose own argv carries an inline `--settings` JSON (agy's) takes the words after
  `--` with every inline `--settings JSON` / `--settings=JSON` merged INTO its own, the person's keys winning
  (`HoldCommand.joiningSettings`): two would leave agy's launch merge with neither (no full screen, no pre-trust). A
  `--settings` that is not inline JSON is refused, naming `doz hold NAME -- agy --settings FILE …` (your command, as given).
- **`--restart-built-in` (928).** A session of a built-in that runs its program WITHOUT the built-in's own flags (a plain
  `agy` from `doz hold agy -- agy` before agy was a built-in, or `doz hold --session S -- agy`) is never upgraded silently:
  `HoldBuiltIn.line(asked:name:fact:)` (pure) gives, without the flag, one line naming it in place of the generic "runs X
  — not the command given now" (running or ended; nothing restarts); with it, the restart (`session-restart` with
  `builtIn`, `HostProtocol.builtInVersion` 7: an older daemon refuses it, "version"), "nothing to add" (already the
  built-in's — not restarted), or a refusal (not hold's, another program — naming `doz unhold`, a `--settings` file). It is
  refused with `--list`, with `--restart-connected` (one restart, then the other) and with a NAME that is not a built-in;
  `-d`/`--json` fill `HoldAnswer.restarted` and `note`. The daemon's side is in "Vendor adapters".

### A terminal's handoff (`AGENT_HOST_HANDOFF`, 861)

`Sources/DozableHost/TerminalHandoff.swift` (`TerminalHandoff`, `MacHandoffRef`, `TerminalHandoffFile`),
`Sources/DozableCLI/TerminalHandoffRunner.swift` (`TerminalHandoffRunner`, `HoldHandoff`, `AttachHandoff`);
`TerminalHandoffTests`.

A program `doz hold` holds runs OUTSIDE the terminal it was started from (its holder's parent is launchd), so an app that
lets its own terminals' programs reach it — by asking the kernel who its caller descends from — refuses it. The
convention lets such an app hand the program what it needs, and register it, without Dozable naming any app:

- **The terminal** carries `AGENT_HOST_HANDOFF=<an executable>`. The CLI runs it only when it is absolute, a regular
  file (no link), yours, executable and not writable by others, in a folder that is yours or root's and writable by no
  one else unless sticky (else it could be swapped); argv only (never a shell), stdin `/dev/null`, its environment the
  terminal's, in a process group of its own, at most 5 s and 64 KiB — at the deadline the whole group is killed, and
  output not read to its end is a failure (`posix_spawn` with `POSIX_SPAWN_SETPGROUP`). Verbs: `prepare --session S --program P --folder DIR -- ARGS`
  (before a start; P is `claude`, `agy` or `codex` — other programs start as before), `connect --session S --pid N`
  (after a start and at each attach), `release --pid N`. Each prints ONE JSON object:
  `{"v":1,"label","env":{…},"path":[…],"prompt","promptInjectedVariable","argv":[],"connected","session"}`.
- **Checked whole by the daemon** (`TerminalHandoff.validated`): names `^[A-Z][A-Z0-9_]{0,63}$`, never one the session
  is built from or a hook that runs code or chooses what runs (`TerminalHandoff.refusal(name:)`: `PATH`, `HOME`,
  `SHELL`, `USER`, `TMPDIR`, `LANG`, `LC_*`, `TERM`, `SSH_AUTH_SOCK`, `DOZ_*`, `AGENT_HOST_*`, `XDG_*`, `DYLD_*`, `LD_*`,
  `CLAUDECODE`/`CLAUDE_*`, `ANTHROPIC_*`, proxies; the shells' (`BASH_ENV`, `ENV`, `ZDOTDIR`, `SHELLOPTS`, `CDPATH`,
  `FPATH`, …), the interpreters' (`NODE_*`, `PYTHON*`, `PERL5*`, `RUBY*`, `GEM_*`, `JAVA_TOOL_OPTIONS`, …), git's
  (`GIT_CONFIG*`, `GIT_ASKPASS`, `GIT_SSH*`, …), askpass, pagers, editors and compilers (`CC`, `CXX`, `RUSTC_WRAPPER`));
  ≤ 32 variables, 16 KiB, 4 KiB a value, no control bytes; `path` absolute folders (≤ 8, no `:` or `..`) that EXIST as
  folders (no link), yours or root's, writable by no one else; the prompt ≤ 32 KiB; `argv` empty or `--model NAME`.
  Anything else refuses the whole handoff, and a refused handoff — or a file that could not be written — never fails a
  start or a restart: it runs without it, said (`HostCore.takeHandoff`). **What the list is:** a denylist against a
  careless app, not an attacker — the handoff program is already the person's own code, run with their rights, so it
  could do anything a variable could. It is kept a denylist (an app's own variables are open-ended).
- **The prompt is argv** (`--append-system-prompt`): any process of the person's can read it (`ps`). An app must never
  put a secret in it — a secret goes in a variable, or behind the file.
- **Applied** (unfenced only — a fenced session never takes one, said as "fenced: not connected to …"; setting
  `mac.terminal_handoff`, default on): `MacSessionsEnvironment.build`'s `handoff` layer (after the vendor's, before the
  carried and the person's `-e`), `path` in front of the PATH, `AGENT_HOST_HANDOFF_FILE` (the file below), the prompt in
  Claude Code's ONE `--append-system-prompt` (`MacAgentPrompt.argv(_:facts:hostPrompt:)`: the facts, the handoff's, the
  person's) with `promptInjectedVariable=1` only when it went in (never for a subcommand, `--system-prompt*` or a
  prompt file), and `--model` only for Claude Code with none of its own. The record keeps `handoff: MacHandoffRef`
  (label, NAMES, when) — never a value; the argv recorded is the person's.
- **The file** `<store>/mac-sessions/handoff/<session>.json` (0600 in 0700, written by temp and rename) holds the checked
  handoff. An OPEN (not a restart) records exactly its own handoff — none when it brought none, and then the file of an
  earlier session of that name is removed (`MacSessions.HandoffOnOpen`; a restart `.preserve`s). A restart (the keeper's, a command's) applies it again from there (`macReopenHandoff`); a restart from the
  attach menu (Ctrl-] r, the panel's r) in a terminal that hands off takes THAT terminal's (`AttachHandoff.sendRestart`;
  an older daemon's "version" retried without), then connects the new pid. An attach from such a terminal connects the
  running program there and carries the answer, and the daemon rewrites the file (`macAttachHandoff`): the program's
  `deck`-style tool reads the file and follows the terminal it was last attached from. Forgetting removes it.
- **The re-attach hint** (`TerminalHandoffRunner.reattachEnvironment`, `connect` only): in the handoff program's
  environment, `AGENT_HOST_REATTACH` = this doz's absolute program (`StableExecutable.path()`, so an upgrade keeps it)
  and `AGENT_HOST_REATTACH_ENV` = `DOZ_STORE` / `XDG_CONFIG_HOME` as `NAME=VALUE` lines (absolute values only; a doz
  that runs with another store or settings, e.g. a dev copy, is re-attached to the same one). Variables, not
  arguments, so an app's handoff program that predates them is unchanged. The app may then, after it restarts, run
  `<program> attach @mac <session>` in the tab the session was attached in — the arguments are its own, never ours. An
  attach adds a viewer (deckhold serves several at once); it never takes the session from another.
- **Trust is the app's, not ours.** `connect` only tells the app a pid; the app checks the caller (a terminal of its own),
  the process and its start time itself. A session started without a handoff is said at attach ("Ctrl-] r restarts it
  connected") and is still connected (915: the app shows the agent, and can say it lacks the handoff) — but that attach
  carries no answer (`HoldHandoff.attachPlan`), and the daemon rewrites a session's file only when its RUNNING program
  started with one (`macAttachHandoff`), so it stays "without" until Ctrl-] r. Detaching changes nothing.
  `doz hold NAME --restart-connected` (916) is Ctrl-] r as a flag, for an app that starts the attach itself: on the
  session `HoldDecision` found it sends the same `session-restart` carrying this terminal's handoff when
  `HoldHandoff.restartConnectedPlan` says so (this terminal hands off; the session unfenced, an agent's, and its
  running program started without one — or not running), then attaches (with `-d`/`--json` it connects the new pid
  itself); otherwise it attaches and says why in one line (`HoldAnswer.restarted`/`.note` under `--json`). No session:
  it starts one, as plain hold does. `make test-cli-host` HO14–HO15.
- **`startedWithHandoff`** (915; `SessionRow`, `SessionWatchRow`): whether the running program was started or restarted
  with a handoff applied — `MacSessionRecord.handoffApplied`, set at every open (a restart that could not read its file
  back keeps the record's `handoff` but runs without it: false). A record from before reads `handoff != nil`. Every
  session on this Mac carries it; a sandbox session never. 916: also on `doz hold --list --json` rows
  (`HoldListRow`, from `HoldSessionFact`; HO13).
- **Protocol**: `HostRequest.terminalHandoff`; an open or restart carrying it is `HostProtocol.handoffVersion` (6) —
  an older daemon refuses it whole and `Run.open` starts it without (said); an attach carries it at its usual version
  (an older daemon drops it). `SessionOpened.pid`/`.handoff`, `SessionRow.handoff` and `.startedWithHandoff` are additive.

### Watching the sessions (`doz sessions watch`, 883)

`Sources/DozableHost/SessionsWatch.swift` (`SessionWatchRow`, `SessionWatchEvent`, `SessionWatchDiff`, `SessionsWatchHub`,
`SessionWatchReconnect`), `HostCore+SessionsWatch.swift`, `HostServer` (`.sessionsWatch`),
`Sources/DozableCLI/SessionsWatchCommand.swift`; `SessionsWatchTests`.

An app that shows its terminals' held agents (the handoff's other half) used to run `doz sessions ls @mac --json` every
few seconds per window — a whole doz process and a full `.sessions` each time. The watch replaces that poll with ONE
long-lived child per app: `doz sessions watch @mac --json`. A public, versioned convention, like the handoff:

- **The wire** (one JSON object per line, written whole and at once): `{"v":1,"type":T,…}`. `snapshot` — `place`, `rows`
  (every session, by name): it REPLACES what the client knew; first on every subscription, so after each reconnect.
  `changed` — `row`, the whole row (new or changed). `removed` — `name`. `daemon` — `state` `stopped` (no daemon answers)
  or `unsupported` (an older daemon cannot serve it): the CLI's own, never the daemon's, said once per outage. A row is
  `sessions ls @mac --json`'s names and types — `name`, `pid` (live only), `ended`, `gone`, `status` (`session`, `state`,
  `kind`, `app` = the agent, `updatedAt`, `attention` with `state`/`reason`/`error`/`since`), `startedWithHandoff` — so
  one parser reads both.
  NOT carried: the program's `message`, `title` and `progress` (its own text changes as it works; `sessions status` has
  it). Fields are only added; a new `type` is skipped by a client that does not know it; a change of meaning is `v` 2.
- **The daemon** (`sessions-watch`, a stream like `events`: each socket line a `HostMessage` whose `result` is the
  event; `@mac` only; classified Dozable's own — the owner's, read-only, never an agent's): every subscriber reads the
  ONE `SessionsWatchHub` (`HostCore.sessionsWatch`). The rows are worked out ONCE per change and each event encoded once,
  whatever the number of subscribers; the hub's loop runs only while one subscribes (the first starts it with one
  computation and a snapshot; a later one gets the current snapshot with none; the last one's leaving stops it and
  forgets the rows). Fed by: `setStatus` and `refreshAttention` (a report, an attention debounce, a look) — applied to
  the row at once, no computation (`status(_:_:)`, numbered so a computation that already has it does not re-apply it);
  a program's end (`statusWatchEnded`) and every `sessions.json` write (`MacSessions.recordsWritten`: open, end, keep,
  restart, forget) — a computation (`poke`, coalesced). The safety net: a computation every 5 s while subscribed, sending
  only differences (`SessionWatchDiff`: report times within 1.5 s are the same — a listing dates a report from its age
  in whole seconds). A computation (`sessionWatchRows`) is one holder listing, `sessions.json` through its cache and the
  statuses from memory (a watched session's is its watcher's) — no capabilities, live folders or workspaces — and it opens
  a status watcher for each live session, as `sessions` does.
- **A subscriber that falls behind is dropped (890).** Each subscriber's queue holds at most
  `SessionsWatchHub.defaultMaxPending` (256) events — never unbounded. The hub only ever does a non-blocking `yield`
  into it under its lock; a subscriber whose queue is full is removed, its stream finished and `onDrop` run (off the
  lock, on its own task), which makes `HostServer` shut the connection's socket down — that also frees a writer blocked
  in `conn.write` on a client that stopped reading without hanging up. A stuck client therefore never grows the
  daemon's memory nor delays the other subscribers. It loses nothing: the CLI sees the stream end, reconnects
  (`SessionWatchReconnect`) and is sent a fresh `snapshot`, which replaces what it knew.
- **The CLI** never starts a daemon (looking never does) and sends no build-comparing ping. `SessionWatchReconnect` (pure):
  no daemon → `stopped` once, a try every 2 s; a subscription that ended (a restart, an upgrade) → 4 quick tries at
  0.5 s before `stopped`; a refusal by an older daemon (`invalid`/`version`) → `unsupported` once, tries on. It exits on
  stdin EOF when stdin is a pipe, socket or terminal (never `/dev/null`), on SIGTERM (default action), on a write to a
  closed stdout, and when re-parented (`WatchExit.orphaned`, checked every 2 s) — an orphan never runs on. An open
  subscription counts as a connection: it keeps an idle daemon up, as `events` and `attach` do.

### Kept agents (`--keep`, 790a)

A kept session is one the daemon restarts when its program dies — any exit, `/exit`'s 0 included — and never when it is
quiet (manual: "Keep an agent running").

- **The record**: `MacSessionRecord.keep: MacKeep?` (additive; nil = not kept): `since`, the streak's `restarts`,
  `total`, `lastExit`/`lastExitAt`, `lastRestartAt`/`lastRestartBy` (`keeper`, `person`; 790b adds `login`), `upSince`
  (the current run's start), `nextAt` (a restart due), `stoppedAt`/`stoppedWhy`, `waiting` (790b/c), `endedByYou`,
  `handledPid` (the program whose exit was handled: one exit, one decision), `workspace` (a workspace's agent: the
  daemon writes and clears this one from the identity's policy), `askID`/`askRoom` (the "stopped restarting" Ask),
  `atLogin` (held, recorded only). `MacSessions.open` takes `KeepOnOpen`: a restart PRESERVES the record's keep (the
  keeper's and a person's), a new open (`doz run`) SETS what it asked. `SessionRow.keep` (`MacKeepRow`) is how it shows;
  `MacCLI.state` adds `kept · restarted 2× (last 09:02, after exit 137)`.
- **The policy** (`KeepPolicy`, pure, `KeepPolicyTests`): backoff 2/10/60/300 s per restart of a streak; a run of 10
  minutes (`resetAfter`) ends the streak; the streak's sixth death (5 automatic restarts, `cap`) stops it with "stopped
  restarting after N restarts in M min" (each restart of a long Claude conversation costs quota, so the words say how
  many). Your end (`endedByYou`) and a stopped or waiting one are never restarted; your restart (`startedByPerson`)
  clears the streak, the stop and the Ask, and is not counted. `DOZ_TEST_KEEP_BACKOFF=0.2,0.4,…` in a guarded run only.
  792: keeping is consenting for the bypass screen too — `HostCore.acceptsBypass` (kept now: `.set` non-nil, or a
  restart's record kept and not ended by you; and its argv bypasses) → `MacAgentConfig.prepare(acceptBypass:)` writes
  `bypassPermissionsModeAccepted` into the private first-run `.claude.json` and `skipDangerousModePermissionPrompt` into
  its clean `settings.json` (rewritten at every open, so an unkeep drops it; never the shared folder). Who may keep it so
  is `keepRefusal`'s rule 2, checked first (`MacAgentConfigTests.testAKeptBypassedAgentsHomeAcceptsTheBypass`).
  792 (K-F1): a death in the system's own shutdown is no death — `keeperSawExit` asks `KeepPolicy.diedInShutdown`: the
  daemon is stopping (`HostCore.daemonStopping`, set first thing in `HostServer.shutdown`), or the exit was a SIGTERM
  (143) and the daemon was stopping within `shutdownGrace` (3 s; `DOZ_TEST_KEEP_SHUTDOWN_GRACE`, guarded) — and records
  `endedInShutdown`: handled, nothing counted, nothing scheduled, `waiting = "login"` for the next live daemon.
- **The keeper** (`HostCore+Keep`): `macProgramEnded` (the status watcher saw the program end, no end asked) hands EVERY
  exit of a kept session to `keeperSawExit`; a 15 s backstop (`runKeeper` → `keeperTick`) catches an exit nobody handled
  (`.ended`/`.noSession`, or a socket nothing answers whose pid is gone — a busy holder or a slow resume is never a
  death) and a restart due that no task holds (a new daemon). One decision per exit: `keeperBusy`, `keeperPending`,
  `handledPid`. The restart re-checks first (kept, active, still due, not running): a loose session is `macReopen` under
  the session gate (the conversation resumed, the fence and grants kept — what `doz sessions restart` does), a
  workspace's agent the workspace's own wake of that one agent (`wakeChange`) under its gate, only while it is a running
  agent of a workspace not changing, finished or archived. `macReopen` knows the keeper's restart by the task-local
  `HostCore.keeperRestarting`; every other reopen is a person's. A restart that did not come up is the next exit.
- **You ending it**: `macEnd` marks `endedByYou` BEFORE the program ends (so no watcher or tick can take that exit for a
  death) and says "it stays kept"; every workspace stop, sleep and finish goes through `macEnd`. 818: through the
  `session-end` HostOp itself (`macEnd(cancelPending: true)`: `doz sessions end`, the attached panel's `e`), a kept session
  whose program is NOT running but whose restart is pending (due, under way, undecided or waiting — not stopped, exited
  cleanly, suspended or already ended by you) is marked `endedByYou` too and its record kept (`how` `not-running`, a
  notice saying the restart is cancelled) — before 818 that end forgot the record. An end of a session that is not kept,
  or of one with nothing pending, forgets it as before; the daemon's own callers (a worker's end and `--rm`, a manager's
  stop, a workspace's lifecycle) are unchanged.
- **A terminal that stays (818)**: see "An attached terminal when the program is not running" below.
- **Stopped restarting**: the daemon's log; for a workspace's agent the health feed's `health.stopped-restarting` notice
  and Dozable's own Ask in the main room (`systemAsk`: Restart again / Leave it stopped), whose outcome is read after a
  `chat-decide` and at each tick (`keeperAsksAnswered`): Restart again is a person's restart. A loose agent has no room:
  `doz sessions restart @mac S`. `feedAgentCrashed` says "restarting in N s" for a kept one.
- **Who keeps the daemon up**: `HostServer.keepers` = `MacSessions.keptCount(store:)` — THIS store's record file only
  (kept, not stopped, not ended by you, not waiting). It feeds `IdleDecision` (no idle exit) and the login item's rule;
  `syncLoginItemForKeepers` runs `DaemonLoginItem.sync(mode: .command)` when the count changes (a keep, an unkeep, an end,
  a stop), so with `daemon.login_item on` a kept agent installs the item and the last one gone removes it. Two stores on
  one Mac never see each other's kept agents (`KeepPolicyTests.testTheKeptCountIsOneStoresOwnRecords`, KR7).
- **The ways in**: `doz run @mac --keep` (`open-session` `keep`), `doz sessions keep|unkeep @mac S` (`session-keep`; a
  workspace's agent too — its identity's policy), `doz worker add --keep`, `doz workspace edit --keep-agent|--no-keep-agent`,
  a space file's `restart: on-failure` or held `x-dozable.keep` (workspaces.md, "The keeper"), the dashboard's Keep
  running switch (`agent-keep`, this Mac's own browser only). Each carries `HostProtocol.keepVersion` (4): an older daemon
  answers "version" rather than silently not keeping. `--keep` with `-e` is refused (a restart never has an `-e` value).
- **Not in 790a**: a Sandbox agent is never kept; starting at login and replacing a survivor of a dead login (790b);
  Remote Control and account trouble (790c); the child programs a restart loses, with their ports (790b's "what a restart
  loses").

### An attached terminal when the program is not running (818)

A session on this Mac outlives its program; a terminal attached with `doz attach` outlives it too (owner rulings: it
stays in every no-program state, ended and not kept included; a foreground `doz run` still exits with its program's
code). Additive on the wire — an older side gets the behaviour before:

- **`HostRequest.stay`** (optional). `AttachClient.run(stay:)` is true for `doz attach` and `doz sessions restart`'s
  attach, and the request carries it only when stdin and stdout are terminals and the place is `@mac`. `doz run`, `up`,
  `new`, `try` and every older client never send it; a daemon that does not know it ignores it. Sandboxes ignore it.
- **The relay** (`HostServer.attachMac`, `pump(stay:)`, `stayNotRunning`): with `stay`, a program's `.ended` does not end
  the viewer: the old connection is released and the record is watched every 250 ms. A program that runs again (the
  holder answers `.info` and the record's pid is not the ended one): `reattachNew`, and its snapshot is the next bytes.
  Otherwise `NotRunning.state(...)` (pure, `MacKeep.swift`) is sent as a `not-running` notice whenever it changes; a kept
  exit the keeper has not decided yet (`deciding`) is held up to 5 s so a flash of a wrong state is not drawn. An attach
  to a session already not running (ended, or its holder gone, with a record) answers `attached`, writes its last screen
  (`endedScreen`), then the same loop. The viewer leaving (`AttachState.gone`, a failed write) ends it. Without `stay`,
  816's `macReattach`/`keptReattach` are unchanged (a restart due within 15 s followed, else the end with words).
- **The frame**: `ClientWire.notRunningNotice` — a bridge notice of kind `not-running` whose text is one `NotRunning`
  JSON object (`HostWire`'s encoding, ISO dates): `state` (`restarting` · `deciding` · `waiting` · `stopped` ·
  `ended-by-you` · `exited-cleanly` · `suspended` · `ended` · `removed`), `session`, `program`, `exitCode`, `endedAt`,
  `kept`, `dueAt`, `why` (cut to 240), `actions` (`restart`, `end`, `keep`, `detach` — only those that apply: `end` only
  while something is pending, `keep` only when not kept). The whole frame is at most `ClientWire.notRunningLimit` (900)
  bytes — `why` is cut further — so `ViewerStream`'s 1 KiB hold-back always keeps it whole across reads.
  `ClientWire.notRunning(notice)` decodes it. "Ended by you" for a session that is not kept comes from
  `HostCore.macEndedByYouPids` (the pid `macEnd` ended; a later program never matches).
- **The client** (`AttachClient`, `NotRunningPanel`): the notice sets the panel, drawn over the bottom rows of the last
  screen (`drawPanel`: DECSC, each row cleared and written, DECRC), redrawn each second while `dueAt` counts down, on
  SIGWINCH (the screen cleared first: the rows moved), and instead of a repaint (there is no program to snapshot) when a
  notice line or the Ctrl-] menu closes. While it shows, a key is a panel key (a single key or its CSI-u form, never a
  piece of a mouse report): `r` `session-restart` (`doz sessions restart @mac S -d`), `e` `session-end`
  (`doz sessions end @mac S --yes`), `k` `session-keep` with `keepVersion` then `session-restart`, `d` detach — each step
  a HostOp of its own over its own connection (`PanelStep.request`, `NotRunningTests`), one action at a time, a refusal
  shown on the panel's note line. The detach key and the Ctrl-] menu work as always. Screen bytes arriving while the
  panel shows (the next program's snapshot) drop it and clear both screens first.
- **Tests**: `NotRunningTests` (every record shape, the words, the frame through `ViewerStream` cut at every offset, the
  rows' width, the keys' HostOps, `stay` on the wire); `make test-cli-host` NR1–NR6 (`CLIHostKeepRows.swift`, before the
  KR rows: the daemon's own 2 s first restart) and KR4b; `CLI_HOST_ONLY=keep make test-cli-host` runs the NR and KR rows
  alone.

### Ctrl-Z in a held session (865)

**Why `fg` cannot work here.** `forkpty` makes the held program the leader of its own session and process group, and its
parent, deckhold, is in another session (`setsid`), so the program's group is ORPHANED. The kernel (XNU and Linux alike)
discards SIGTSTP, SIGTTIN and SIGTTOU sent to an orphaned group: nothing stops on a key. A program that suspends itself on
Ctrl-Z — Claude Code reads 0x1A itself in raw mode, prints "… has been suspended. Run `fg` to bring … back.", raises
SIGTSTP (discarded) and waits for SIGCONT — waits for an `fg` nobody here can type (`Ss+`, until a `kill -CONT`). vim
and less run alone just fail to stop and redraw; agy binds Ctrl+Z to undo. A program under a held LOGIN SHELL runs in a
group that is not orphaned (the shell is in the same session): Ctrl-Z, the shell's message and its `fg` all work there.

**The holder continues it — under three conditions, all of them** (deckhold.c, CTRL-Z):

1. a Ctrl-Z (0x1A, kitty `CSI 122;5u` / `CSI 122;5:1u`, modifyOtherKeys `CSI 27;5;122~` — split across DATA frames too)
   reaches the program while its OWN group is in front (`tcgetpgrp(master) == getpgid(child)`), so a shell's job never
   arms it — a held shell's job control is untouched;
2. between 1 s and 4 s after the key the screen has CHANGED (the grid's gen moved) and the six rows ending at the
   cursor's (or the screen's last six) say both "suspended" and `fg` (as a word) — the program asking for an `fg` that
   cannot come; read in the holder, never logged or sent;
3. no process of the program's group is STOPPED (state T — `/proc/*/stat` in a guest, `KERN_PROC_PGRP` on the Mac; a read
   that fails counts as stopped). In an orphaned group nothing stops on a key, so a stopped process was stopped on purpose
   — the fenced session's git guard's SIGSTOP, a debugger — and that is NEVER continued automatically.

Then `kill(-pgid, SIGCONT)`, once (the check disarms; 4 s with no match: nothing), and one holder log line without the
screen's text. Nothing is typed into the program — CLAUDE.md's 790c rule's clause: SIGCONT after the person's own Ctrl-Z
is not typing. There is no setting (owner ruling). The reap never takes a stop for the program's end (no WUNTRACED; an
exit or a signal only).

**On the wire** (additive): `'C'` CONTINUE (client → holder, no payload) — SIGCONT to the group on request, answered with
one INFO line, then closed — announced as `cont=1` after `grid=1` in the WATCH answer and the INFO line (an older holder
drops a client at an unknown frame, so `'C'` goes only to one that said it). Once it has happened, every STATUS frame and
the INFO line end with `continued=N`, pushed to every watcher at each continue; an older host ignores the field.

**The daemon.** A status watcher (`SessionConnection`) takes the count in its WATCH answer as where it starts and yields
`.continued(n)` for each rise after it; `HostCore.sessionContinued` writes one host.log line (the session and program,
never the screen) and a `note` event carrying `notice: "continued"`, which `HostServer.startContinuedPush` turns into a
`continued` notice for that session's attached terminals ("PROGRAM was suspended (Ctrl-Z) — continued; nothing here can
fg it" — the frame's toast, or the bottom row).

**The explicit way: `session-fg`** (`doz sessions fg PLACE SESSION`, the Ctrl-] panel's `z`; class `agent.start`, like
`session-resume`). It continues a suspended OR stopped program whatever the screen says: a holder that announced `cont=1`
gets `'C'`; an older holder's program gets the daemon's own `kill(pid, SIGCONT)` (@mac) or `kill -CONT PID` in the guest
(a sandbox, PID from `deckhold ls`) — `SessionFgPlan`. It is REFUSED for a fenced session stopped for a git config change
(`stoppedForGit`, read before and again after the holder is asked), naming `doz sessions resume @mac S`: that stop is the
guard's decision and only `resume` (which re-checks the config) undoes it; `resume`'s own "not stopped" refusal names
`fg`. A watcher's panel has no `z`. Not covered yet: a sandbox session under tmux (`sessions.tmux`) — the program is
orphaned under tmux's server and a SIGCONT to the holder's group does not reach it (a later step signals the pane's pid);
and no hint is shown for a program stopped with SIGSTOP (`z` and `fg` handle it).

**Tests**: `make deckhold-mac-check` (grid-check: the keys, split frames, the screen's words, `continued=N`; mac-smoke: a
fake that suspends itself continued with the same pid and never stopped, one that SIGSTOPs itself not continued, a held
`sh -i`'s job never armed, `'C'`), `DeckholdContinueTests`, `SessionFgTests`, `MenuPanelTests`; `make test-cli-suspend`
(`CLI_HOST_ONLY=suspend`, also in `make test-cli-host`) SZ1–SZ6.

### After a lost login (790b)

A lost login (macOS ended the GUI login without a restart) leaves the daemon and every holder running with no DNS, user
lookup or Keychain. The daemon tells (`HostStatus.login`, doctor), the login item replaces it from the new login, and the
new daemon resumes kept agents as themselves (engine.md, "The login item", case e). What this page's parts add:

- **The login a holder runs in**: `MacSessionRecord.loginSession` (the daemon's asid at the open; additive). A running
  session whose login ENDED is `SessionRow.oldLogin` — "left in the old login" in `sessions @mac`, This Mac's and the
  Agents tab's notice (Restart = `mac-session-restart`), `HostStatus.oldLoginSessions` and one `health.old-login` notice
  per workspace agent.
- **Another login is not an ended login** (797, D-F10). A record's asid differing from the daemon's used to be enough to
  list it — but an upgrade's daemon can come up in another login than the one before it (0.60.14: the first `doz` after
  `brew upgrade` came over ssh and the new daemon started there, D-F8), and then every worker, healthy in the desktop
  login, was listed "left in the old login … without DNS or Keychain". An asid alone cannot tell the two apart (another
  process's cannot be read without root), so `HolderLogin.decide` (LoginGeneration.swift; `HostCore.macHolderLogin`, at
  every look) uses the GUI login's own generation: a GUI login that ends takes its WindowServer with it. For a record whose
  asid differs: its program started BEFORE the running WindowServer (`KERN_PROC_PID` vs `KERN_PROC_ALL`, read only) →
  `ended`, listed as before, never restarted silently; started after it while this daemon is in the live desktop login →
  `background` (the holder's login is alive and is not the desktop's: a daemon over ssh started it); started after it
  while this daemon is NOT in the desktop login → `elsewhere`: adopted, nothing said (the daemon is the one in the wrong
  place, and its health says so); a start not read → `unknown`, listed as before. Same asid (an upgrade in one login):
  adopted, pids kept. Seams (guarded runs only): `DOZ_TEST_PROGRAM_START`, `DOZ_TEST_WINDOWSERVER_START`.
  **A session in a background login is brought into the desktop's** (`HostCore.bringIntoThisLogin`, once after the
  adoption, by a daemon in the live desktop login only): an UNFENCED Claude Code agent has none of the desktop's Keychain
  there (its own Claude login fails: 401), so once it is not mid-turn (up to 10 minutes; a turn is never cut, else it is
  said and left) and still the program found, it is restarted as `doz sessions restart` does — the same name, agent,
  folder, flags and conversation, a kept one as the keeper's — and said in one line ("ran in a background login (ssh),
  without your desktop's Keychain: restarted in your login"; `agent-restarted` in its workspace's log). A FENCED one
  reaches its model and keys through this daemon: adopted, said. Anything else: adopted, said with the restart command.
  Why restart rather than adopt: adopting keeps it running exactly where it cannot work. `HolderLoginTests`,
  `make test-cli-daemon` 13k.
- **A hand-over's end is resumable**: `MacKeep.loginResume` (the keeper of the old daemon ignores that exit); the new
  daemon's keeper starts it through `keeperLoginStart` — consent, then `macReopen` from the record.
- **Waiting**: `MacKeep.waiting` `login` (a daemon not in your desktop login restarts nothing) or `consent` (a No-fence
  bypass agent with no standing consent — `doz sessions consent`, `doz agent consent`, the Start at login switch).
- **Consent**: `Consents.swift` — `<store>/consents.json`, the normalised command (program, permission mode, model,
  folder, fence), `consent-give` (`from` terminal|browser, `ifCommand`), `consent-revoke`, `consent-list`;
  `SessionRow.consentNeeded`/`consent`/`consentQuestion`/`consentCommand` feed the dashboard's switch
  (`components/keep-running.js`: `startAtLoginSwitch`, `consentLine`, `oldLoginNotice`).

### A session on an older holder (942)

After an upgrade a held session's holder keeps the build it started with until the session restarts (`deckhold-mac` runs
from its keg even after Homebrew deleted it), and an open `doz attach` keeps its own until it attaches again; only the
daemon moves, at `doz daemon restart`.

- **The record**: `MacSessionRecord.holderVersion` is this daemon's version at every open (`MacSessions.open`, from the
  injected `holderBuild`; nil before this build), beside `holderSHA256` (the holder file's, as before).
- **The decision**: `MacHolderAge.judge(recordVersion:recordSHA:build:)` (pure, `MacHolderAgeTests`) against
  `MacHolderBuild` — this daemon's version and the sha256 of the holder a restart would use (`MacDeckhold.locate()`,
  hashed by `MacHolderBuildCache` again only when its stat changes). The version decides when the record knows it; the
  sha only for records before it and for two builds of one version (`sameVersion`); a newer holder is `newer`, never
  behind; no holder beside doz, or a record that says neither: not judged. A pre-version record behind by its sha is named
  by its holder's own path (`versionFromHolderPath`, a Homebrew keg's only; the holder is the program's parent,
  `ProcessLook`, cached per holder pid) — words only.
- **The wire**: `MacSessions.rows` sets `SessionRow.holder` (`MacHolderRow`: `version`, `current`, `behind`, `sameVersion`,
  `newer`) on live rows only (never ended or gone), so `macRows`, the in-process query (then "current" is this doz) and
  the watch (`SessionWatchRow.holder`) all carry it. Every `attached` (and `held`) answer carries `daemonVersion`. A
  restart of a behind session answers `SessionRestarted.holderVersion` (the version it came back on).
- **The words**: `doz sessions @mac`'s STATE (`MacHolderAge.stateWords`), one stderr footer when any row is behind
  (`MacCLI.outdatedFooter`, also under `doz sessions` with no place), `doz attach`'s note before the terminal is taken
  (`Attach.noteOlderHolder`, silent with `-q`), the frame's `↻` and the Ctrl-] menu's lines (below, "The terminal frame
  and watching"; `MenuPanel.behindLines`, `Entry.holder`, the list's `↻`, the restart question's "It comes back on doz
  X."). No feature number in any of them.
- **The bulk restart** (`doz sessions restart @mac --outdated [S…] [--dry-run] [-y] [--json]`): HostOp
  `sessions-restart-outdated` (`HostProtocol.outdatedVersion` 8 — an older daemon answers "version", the CLI's skew
  words), `HostRequest.outdatedRestart` {sessions, dryRun}, answered with `SessionsRestartedOutdated` {dryRun, current,
  restart, restarted, skipped (reason, why), failed}. The CLI asks the plan through `query` (no daemon started: the
  in-process core answers a dry run), prints it, asks once, then sends the names shown; the daemon judges each again.
  `HostCore+OutdatedRestart.swift`: candidates are the live, behind rows (or the names given); each is skipped when
  not running, not behind, stopped for git, or its workspace is changing, finished or archived; then two looks about a
  second apart (`outdatedLook`: the live screen, a Claude prompt's cells, the program's state) through the pure
  `OutdatedRestart.judge` — Claude Code by `ClaudeScreenSignals` (idle only; working · question · unsent · unreadable),
  an OSC 7501 program by its state and the cursor's row (idle/done and nothing unsent; working · waiting · error ·
  unsent), one that reports nothing never (`unknown-state`), the caller's own session never (`self`, by its Claude
  conversation — `RequestActor.claudeSession`, set by the CLI in-process too). Each restart is `macRestart` exactly
  (never fresh, another conversation, folder or size; `KeepOnOpen.preserve`, the fence from the record), one at a time,
  each with a note, Done for you when an agent asked, and a workspace agent's `agent-restarted` log entry. The run is a
  `Task` the core owns (`outdatedRunTask`): the caller's disconnect never stops it; a second act meanwhile is a
  `conflict` (exit 3). Rule 2: `.dozableOwn` (an `--as` agent restarts one at a time under `agent.health`; the CLI
  refuses `--as` and a relaying token with those words). `HostStatus.outdatedMacSessions` (from the ping's one
  listing, no socket dialled again) feeds `doz daemon restart`'s line and the doctor's warning (`outdatedLine`).
  `OutdatedRestartTests`; `make test-cli-host` OD1–OD11 (`make test-cli-outdated`), and `make test-cli-fence`'s OD-F (a
  fenced one stays fenced).

### Keeping is consenting, who acts, and the health verbs (791m)

- **The consent model** (`ActingFor.swift`, `HostCore+Trust.swift`): `acting(r)` is who acts — an agent by its token
  (`actAs`, the relay) and whether it holds `superadmin` everywhere; a Claude Code tool shell by the CLI's marker
  (`RequestActor`: `CLAUDECODE=1`, `CLAUDE_CODE_SESSION_ID`, matched to a record's learned conversation for "NAME for
  you"); else you. The marker is recorded only, never trusted to widen anything. Rule 2 (`ActingFor.keepRefusal`) at
  `session-keep`, `open-session --keep` and `consent-give`; rule 3 (`ActingFor.raised`, `keepVoidedIfRaised`) before every
  automatic restart and login start; rule 4 `MacKeep.keptBy`/`keptByAgent`/`keptCommand` (additive); rule 5
  `trustedRoleRevoked` (`suspendedAt`) and person-only `superadmin`. `<store>/done-for-you.jsonl` (append-only, 0600; an
  undo is a later line of the same id) is read by `done-for-you`, whose undo is exactly one HostOp (`session-keep` false,
  `permissions-revoke`). `consents.json` is folded once at a daemon's start (`foldConsents`) and never written.
  `AgentHealthDriftTests`, `ConsentTests`, `make test-cli-host` KR12, `make test-cli-daemon` 13b/13f/13i.
- **Re-discovery** (`ClaudeConversations`): a folder's `<projects>/<name>/<id>.jsonl`, read with no link in the path, a
  regular file of yours, its first and last 64 KiB only, each line parsed alone; `<sessions>/<pid>.json` for who holds
  what (never the `<pid>.<hash>.key` beside it — a secret). A gone folder's conversations are under its resolved name
  (`MacPlace.folderForms`). `restart --conversation ID --folder NEW` copies (never moves) the transcript for the new folder,
  exclusively, 0600.
- **M6:** `run`, `restart` and the keeper refuse a conversation another live process holds (`macHeldElsewhere`); the
  keeper waits as `held-elsewhere` and the backstop restarts it once the other lets go. **M2:** the `name` Claude records
  for its process (`MacPlace.claudeHeldName`) is carried into the recorded `--name` (`withDisplayName`; not a name Claude
  made up, `nameSource` auto).
- **The health relay**: `GET`/`POST /agent/health` on the chat server, relayed (`AgentRelay` routes `health`,
  `health-act`) as the manager's own request, decided by `agent.health` on the place's workspace (`ActionClasses`: a
  session on this Mac's restart, end, keep and find-conversation). The CLI goes this way when its environment carries an
  agent's `CHAT_TOKEN_FILE`/`CHAT_TOKEN` and a loopback `CHAT_URL` (`AgentHealthRelay`; `DOZ_AS_OWNER=1` opts out).
- **The network, live**: `healthLook` every 5 minutes and soon after a keeper restart; trouble in a live login is
  `HealthReport.since`/`troubleLine` (daemon status, doctor's `network` row), This Mac's Needs you and a card in each room of
  a workspace that keeps agents; a "network answers again" card when it clears. Nothing restarts for it. `make
  test-cli-host` N1–N4 (`DOZ_TEST_HEALTH_DNS`/`_API` as `file:` switches).

### Folder trust: pre-trust and the answer verb (792)

The owner's rule: whoever may start an agent the way it runs may trust its folder (rule 2's ceiling). Fenced agents
and sandboxes are never asked (their first-run file, the image). For a **No-fence** Claude Code agent,
`HostCore.macPreTrust` (`HostCore+PreTrust.swift`) runs right before `mac.open` — a new open and a restart's reopen —
when `agent.pre_trust` is on (default; `DOZ_AGENT_PRE_TRUST`), the program is Claude, a folder is named (never the home
by default) and the caller `actsAsYou` (you, an agent that runs as you, a trusted agent; else a line, nothing written).
`ClaudeFolderTrust.preTrust` writes ONLY `projects[<real folder>].hasTrustDialogAccepted = true` into the person's
`~/.claude.json`: read through `O_NOFOLLOW` (a regular file of yours, ≤ 64 MB, a JSON object — else skipped and
untouched; a missing file is never created), the whole document re-serialised with every other key kept, written to a
new `O_EXCL|O_NOFOLLOW` file beside it with the same mode, fsynced, and renamed over it only while the file's
dev/inode/size/mtime are still the ones read (Claude writes it too — else read again, three tries). A guarded run reaches
only `DOZ_TEST_CLAUDE_JSON`. Written → Done for you ("pre-trusted ~/w/x for Claude, for gm") and the session's notice;
doctor's "folder pre-trust" row says the setting. `ClaudeFolderTrustTests`, `make test-cli-host` CW9–CW10.

**The answer verb** — the ONE exception to "never answers Claude's questions": `session-answer` (`@mac` only;
`doz sessions answer @mac S trust|bypass|continue`, `doz worker answer W NAME …`, the relay's `health-act` `answer`)
reads the live screen (`ClaudeScreenSignals`), and `ClaudeAnswer.keys` gives keys only for the question SHOWING (trust:
Enter on "Yes, proceed"; bypass: down then Enter on "Yes, I accept"; continue: Enter) — any other is refused, nothing
typed. Typed under the feeds' per-session gate, then looked at for up to 3 s (`cleared`). Classified `agent.health` on
the place (a trusted agent holds everything; a manager over its helpers); recorded in Done for you. Never automatic.
`ClaudeFolderTrustTests.testOnlyTheShowingQuestionIsAnswered`, `ActionClassTests`, `make test-cli-host` CW10–CW11.
### Vendor adapters: one seam per agent program (853)

`Sources/DozableHost/VendorAgents.swift`; `VendorAgentsTests`, `make test-cli-host` AG1–AG14 and HO16 (a FAKE agy). Every generic
capability of a held agent asks the adapter of the program its argv runs (`VendorAgents.adapter(argv:)`, by the
program's last path part, also after `env NAME=VALUE …`) — never `isClaude` inline. A program with no adapter is held
exactly as it is. The adapters: `ClaudeCodeAgent`, `CodexAgent`, `AntigravityAgent` (`VendorAgents.all`).

| Capability (protocol member) | Where it is asked | Claude Code | Codex | Antigravity (`agy`) |
|---|---|---|---|---|
| `holdNames`, `defaultArgv` | `HoldConfigs.builtIn` (derived), `HoldConfigs.lookup` | `claude` | `codex` | `agy`, `antigravity`, `google/antigravity` → `agy --dangerously-skip-permissions --settings '{"enableTerminalSandbox":false}'` |
| `environment` (a person's `-e` wins) | `MacSessionsEnvironment.build(program:)` | — | — | `AGY_CLI_OSC7501=on` |
| `restartArgv` | `macReopen` | `MacPlace.restartArgv`, unchanged | as it was | see below |
| `learnsConversationID` | `macLearnClaudeID`, `macScheduleLearn` | yes | no | no |
| `checkChosenConversation`, `resumesChosen` | `macChosenConversation` | as before | refused | a UUID, `--folder` refused |
| `launch(argv, VendorLaunchOptions)` → argv, notes; `remoteControlSetting` | `HostCore.macPreTrust` (after the trust; every start) | `--remote-control` at the end (`agent.claude_remote_control`) | identity | `"altScreenMode":"always"` in the one `--settings` (`agent.agy_full_screen`); `--remote-control` at the end (`agent.agy_remote_control`); a note for what can't be applied |
| `builtInUpgrade` | `macRestart` (`builtIn`), `HoldBuiltIn.line` | `.same` | `.same` | the built-in's flags and `--settings` keys it lacks (below) |
| `preTrust` | `HostCore.macPreTrust` | `.file` (No fence only) | — | `.argv` (fenced too) |
| `answers`, `answerKeys`, `showing` | `macAnswer`, the CLI's check | trust, bypass, continue | none | trust |
| `capabilityRows(shape)` | `MacFence.capabilities` (`MacCapabilityShape.vendor`) | — | — | Remote Control: on/off (`agyRemoteControl`); Agent sandbox: off |
| `resumesByExactID` | `VendorResume.programs` / `refusal` | yes | no | no |
| `guide` | `doz guide NAME` (no sandbox of that name), `doz search` | | | |

- **Claude Code's adapter delegates** to the functions that were Claude's (`MacPlace.restartArgv`, `ClaudeFolderTrust`,
  `ClaudeAnswer`); `VendorAgentsTests.testClaudesRestartIsMacPlacesExactly` and every Claude suite guard it.
- **Antigravity's full screen** (`agent.agy_full_screen`, default on, `DOZ_AGENT_AGY_FULL_SCREEN`): `macPreTrust` loads the
  settings once and ends by asking the adapter's `launch(argv, VendorLaunchOptions{fullScreen, remoteControl})`,
  whether pre-trust is on or off, a folder is named or not. Antigravity merges `"altScreenMode":"always"` through the same
  one-`--settings` merge as `trustedWorkspaces` (`mergingSettings`, over `settingsShape`): never a second flag; the
  person's own `altScreenMode` is kept. Exactly the string `always` (probed on agy 1.5.28): any other value and agy does
  not start; unset or `never` is inline, no mouse. The record keeps the person's argv; a restart merges again. Every start
  path ends in `macPreTrust`: `macOpen` (fenced and not), `macReopen` (both branches) and so every restart through it
  (`doz sessions restart`, the panel's `r`, Ctrl-] r, the keeper, the login resume, seat binding, `--restart-connected`,
  the handoff), services. The gaps left (928): a `--settings` FILE, or two, can't be merged — said at the start ("not full
  screen: its --settings is a file — put "altScreenMode":"always" in it"), in the start's notes and the log; an
  `env -i …` prefix has no adapter (not `doz hold`'s).
- **Remote Control at launch** (928; the owner: ON by default, fenced too — or said at the start where it cannot connect): each adapter names its setting
  (`remoteControlSetting`: `agent.agy_remote_control`, `agent.claude_remote_control`; env `DOZ_AGENT_AGY_REMOTE_CONTROL`,
  `DOZ_AGENT_CLAUDE_REMOTE_CONTROL`; the next session) and `macPreTrust` passes it as `VendorLaunchOptions.remoteControl`,
  decided by `LaunchRemoteControl.decide` (pure). A workspace's manager or worker (`workspaceAgent`: `macOpen` from
  `launchAgentOnMac`, or given `managerStart`/`botSecrets`; `macReopen` with a relaunch) gets it when its program's setting
  AND `agent.workspace_remote_control` (env `DOZ_AGENT_WORKSPACE_REMOTE_CONTROL`; on by default — the owner, 2026-12-29)
  are on — a program's setting off is off everywhere, the workspace setting only narrows —, unless its space file says
  `remote_control: true|false` (on the agent or `agent_defaults`), which wins either way: up's `worker-add` carries it
  (`WorkerRequest.remoteControl`), the add records it on the identity (`WorkspaceAgent.remoteControl`, additive) and every
  start and restart reads it back (`HostCore.workspaceRemoteControl(session:)`; managers and workers Dozable plans only,
  never an adopted agent). A Sandbox agent's `remote_control` is still noted, not applied. Every other session follows
  its program's setting alone. **Never added to a fenced Claude Code** (`LaunchRemoteControl.notInFence`; found on
  doz-dev, Claude Code 2.1.358): it signs in with THIS MAC'S OWN login (`mac`: the login's full access token, which the
  proxy swaps for the placeholder in `CLAUDE_CODE_OAUTH_TOKEN`; or a setup token or an API key), but Claude Code decides
  from HOW the token is given: one in `CLAUDE_CODE_OAUTH_TOKEN` counts as inference-only, and `/remote-control` is refused
  before any request ("Remote Control requires a full-scope login token. Long-lived tokens (from claude setup-token or
  CLAUDE_CODE_OAUTH_TOKEN) are limited to inference-only"). Probed (the workspace's `changes/928-*/928.04-*`): with the
  login's scopes declared (`CLAUDE_CODE_OAUTH_SCOPES`) Claude Code registers the bridge on `api.anthropic.com` with the
  swapped login, but the bridge's worker then sends a session token the server issued (`sk-ant-si…`), which the fence's
  proxy refuses as a credential Dozable did not issue (strict) — so it would still not work, and changing either is a
  decision of its own. The flag was launched and never connected, and it cost the fence's quiet switch. So the launch
  leaves it out and the start says why ("Remote Control not turned on: a fenced Claude Code signs in with this Mac's own
  login, which Dozable's proxy gives it as CLAUDE_CODE_OAUTH_TOKEN …", in the start's notes and the daemon's log; only
  when the launch would have added it — not for `-p` or a subcommand); its own command's `--remote-control` is kept. A
  fenced agy is given it (its Remote Control host, `jetski-webchannel.googleapis.com`, must be allowed — below,
  "Antigravity in a fence"). `--remote-control` goes at the END of the argv,
  before a `--` (`VendorAgents.appendingRemoteControl`): Claude Code's takes an optional name, so after the program it
  would take a prompt as that name. Not added when the command has it (the flag or its `=` form), nor to a subcommand or `-p`/`--print` (agy's too: `AntigravityAgent.runsOnce` — agy exits on `agy conversations list --remote-control`). The record keeps
  the person's argv, so every restart adds it again; `MacSessions.open` records what the RUNNING program was launched
  with (`MacSessionRecord.remoteControlAtStart`, from the launched argv), which 790c's reconnect counts as asked (a
  dropped one is still nudged) and agy's capability row reads (`MacCapabilityShape.agyRemoteControl`; the planned shape:
  its command and the setting, `withAgyRemoteControlSetting`). Asking for it also keeps a fenced Claude's quiet switch
  off (`AgentHousekeeping.quiet` reads the launched argv) — so a fenced Claude Code is quiet unless its own command asks.
  If a fence's network stops it connecting, that is agy's or
  Claude's own screen. agy's is the FLAG, at every launch: probed on agy 1.6.4 it installs nothing that stays and does
  not survive `-c` or a restart by itself (so every restart, the keeper's and a handoff's, adds it again — AG14, HO16);
  a `remoteControlEnabled` key in `--settings` makes agy exit ("unknown setting"), so Dozable never writes one. 790c's
  `mac.remote_control` is NOT extended to agy: Dozable types `/remote-control` only into Claude Code, never into agy.
- **Pre-trust is generic** (`macPreTrust`): the setting `agent.pre_trust` (every vendor, default on), rule 2's ceiling,
  the note and Done for you are HostCore's; HOW is the adapter's. Antigravity's: the folder (real path) is merged into the
  ONE `--settings` JSON of the LAUNCHED argv's `trustedWorkspaces` (added when there is none; never a second flag; a
  `--settings` that is not inline JSON, or given twice, is not pre-trusted, said) — the record keeps the person's argv,
  a restart merges it again; nothing is written anywhere (never `~/.gemini`). Off: agy stops at "Trust this folder?"
  (`blocked:kind=permission`), and `doz sessions answer @mac S trust` types Enter only when agy's status AND its screen
  both ask it.
- **agy's restart** (`AntigravityAgent.restartArgv`, pure): every conversation choice taken out (`-c`/`--continue`,
  `--conversation`/`-r`/`--resume` and `=` forms), then ONE put back where the first was: a chosen id →
  `--conversation ID`; else the argv's own `--conversation ID`; else `-c`, which continues the newest conversation OF THE
  FOLDER agy starts in (probed on agy 1.5.28). Another RUNNING agy session in the same folder (`macFolderShared`,
  `continuesByFolder`) → fresh, said: `-c` could open the other's conversation. Continuing drops a starting `-i PROMPT`
  (827's rule). agy's id is never learnt: no open file holds it, and its hooks would mean writing into the project.
- **agy's status**: it reports OSC 7501 (`app=antigravity`; a `blocked:kind=auth` "Sign in required" for about 1.5 s at
  every start); `failed` is kept as `error` (deckhold and `ProgramStatus`). Its reports reach every viewer as written, like
  every other program's, so a terminal host can show the agent's state (Deckosaurus's tab title).
- **The bypass exception**: `doz hold agy` runs agy with `--dangerously-skip-permissions` by the owner's ruling —
  marked like any bypass flag (`MacPlace.bypassesPermissions`).
- **The built-in's own flags for an older session** (`builtInUpgrade`, pure; 928): Antigravity adds each flag of
  `defaultArgv` the command lacks after the program (an `env NAME=…` prefix kept) and merges each key of the built-in's
  `--settings` it lacks into its ONE `--settings` (its own keys kept: `"enableTerminalSandbox":true` stays); `-c`,
  `--conversation` and every other word are kept; a `--settings` file, or two, is `.cannot`. Each addition carries its
  words (`VendorBuiltInChange`: "permissions bypassed (marked)" / "its permissions are asked"). Claude Code and Codex:
  `.same`. The daemon upgrades ONLY when asked (`doz hold NAME --restart-built-in` → `session-restart` with `builtIn`;
  `macRestart` → `macBuiltInUpgrade`), every check before anything ends: hold's own session (`rec.hold`), a program with an
  adapter (else refused, naming `doz unhold`), `.same` → `SessionRestarted.unchanged` ("nothing restarted"), `.cannot` →
  refused why, and rule 2's ceiling for a bypass (`ActingFor.builtInRefusal`: the same as `keepRefusal` with the bypass).
  The reopen runs with the record's argv set to the new one (`mac.open` saves it), then `macBuiltInRecorded`: the mark's
  source becomes "the built-in agy", a log note, Done for you when an agent did it, and the notice "now runs agy
  --dangerously-skip-permissions … — permissions bypassed (marked), its own terminal sandbox off". **Kept**: upgraded by
  you (`ActingFor.builtInKeepsKeep`), `keep.keptCommand` is saved again for the new command BEFORE it ends — still "kept
  by you"; by anyone else, a keep with no recorded command records the old one, and after the reopen `keepVoidedIfRaised`
  clears it ("it now bypasses its permissions") with a line in Needs you.
- **Probed on agy 1.6.4** (928): the bypass suppresses every permission dialog — nothing more is added — but not the
  folder-trust prompt, which only `trustedWorkspaces` skips (so pre-trust stays on every launch path, the upgrade's
  restart included); ANY unknown `--settings` key makes agy exit, so the built-in's JSON holds only keys agy knows; two
  `--settings` are not merged — the LAST wins whole — which is why a held command keeps exactly one (`joiningSettings`,
  `.cannot`, the launch's note); `altScreenMode:"always"` still gives the alternate screen with the mouse
  (`?1049h`, `?1002h`/`?1003h`, `?1006h`), at the start and with `-c`.
- **Antigravity in a fence** (928; `MacAgyHome.swift`, `MacAgyHomeTests`, `make test-cli-host` AG6, AG15; found on agy
  1.6.5, the workspace's `changes/928-*/928.05-*`). agy keeps everything under `$HOME/.gemini/antigravity-cli` — no
  variable names that folder (`ANTIGRAVITY_GEMINI_DIR`, `GEMINI_HOME`, `ANTIGRAVITY_APP_DATA_DIR` do not) — reads its
  `installation_id` there at start (closed: "CLI failed to start … operation not permitted") and WRITES its logs, crash
  reports, conversations, summaries, presence locks and its server's records there. The person's `~/.gemini` stays a
  closed place (its `bin/` holds programs the person's agy runs; its conversations are loaded by it), so a fenced agy gets
  its own HOME, `<session>/agy-home` (`MacFence.agyHome`, set by `prepareFence` when the program is agy; `HOME` and
  `AGY_CLI_DISABLE_AUTO_UPDATE=1` in `MacFenceEnvironment.add` — every other program keeps the person's HOME): the daemon
  makes it at every open and copies in the person's `MacAgyHome.seeds` (installation id, settings, keys, finished
  onboarding — each a regular file of theirs, no link, at most 256 KiB, written over: theirs win), never anything else;
  the rest is agy's own and KEPT across restarts (`-c` continues there) — so its conversations are not in the person's
  `agy conversations list`, and nothing carries them back. Its sign-in is in the Keychain (`gemini` /
  `antigravity-unified`, read by `/usr/bin/security`, which looks under `$HOME/Library/Keychains`): with `--keychain` the
  home gets `Library/Keychains` → the person's (the profile's `--keychain` reads judge the target); without, no link (one
  left is removed as a link) and agy shows its own sign-in screen. Its language server listens on a free port of this
  Mac's loopback and agy connects to it (`--no-server` too): only `--any-local-port` gives a fence that, so a fenced agy
  without it is REFUSED before anything is made (`MacAgyHome.refusal`, in `macOpenFenced`) — never a gate loosened for
  it. Its Google hosts (`MacAgyHome.hosts`: its model and account, the sign-in's renewal, Remote Control's
  `jetski-webchannel.googleapis.com`, its usage reports) are not in `standard`; the start names those its permissions
  refuse with the `doz net allow` words (`MacAgyHome.notes`). `doz hold` takes `--keychain`, `--any-local-port` and
  `--permissions` for this (fenced only). Residual: tools agy runs see the private HOME too (`~` is the agy home; a tool
  that finds its files by `$HOME` alone, not by its own variable or the fence's caches, starts empty there).

### Continuing a conversation started elsewhere (`doz agent new NAME --from VENDOR:ID`, 791n)

An agent made (or bound) from a conversation a program already holds — a Claude Code started by hand in a terminal —
moved into a session this store holds on this Mac with nothing changed for the agent (manual: "Continue an agent you
already run"). `Sources/DozableHost/VendorResume.swift` (the vendor seam: `VendorResume.parse`/`refusal`, the Claude adapter
`ClaudeResume`, `CarriedEnvironment`), `ProcessLook.swift`, `AgentMove.swift` (the request, plan, record, store and the
state machine `AgentMoveRunner` on an injected `AgentMoveSystem`), `HostCore+AgentFrom.swift` (the ops and the real system),
`Sources/DozableCLI/AgentFromCommand.swift`; `VendorResumeClaudeTests`, `CarriedEnvironmentTests`, `AgentMoveWordsTests`,
`ProcessLookTests`, `AgentMoveStateTests`, `AgentFromPlanTests`.

- **The vendor seam.** `--from VENDOR:ID`: only `claude` is an adapter; every other vendor (codex until its hang-up and
  resume by id are checked, gemini, grok, cursor, antigravity, …) is refused before anything happens, naming its limit
  (exit 6). An adapter must resume by EXACT id — a vendor that resumes only "the newest" could open the wrong one.
- **Discovery** reads Claude's own `<sessions>/<pid>.json` (P0, Claude Code 2.1.332: `sessionId`, `cwd`, `name`/`nameSource`,
  `status`, `bridgeSessionId` = the Remote Control session, `kind`) — only `<pid>.json` names, never the `<pid>.<hash>.key`
  beside it (a secret); a live pid only. A holder that is one of this store's records is refused (`doz agent set`); two
  holders are refused naming both (pid, terminal, folder — exit 3). `ProcessLook` reads the holder from outside: argv and
  the environment it was STARTED with (`KERN_PROCARGS2`, whole), its folder, terminal, parent, start, executable. macOS shows
  no environment for a system binary: an empty one is refused (moving it would change it). Only `CLAUDE_CONFIG_DIR` of the
  daemon's environment is looked in (a holder with its own config folder is not found — said as "not running").
- **The plan** (`agent-from-plan`, read-only, in-process with no daemon) is exactly what the move does: the held command
  (`ClaudeResume.resumeArgv` = `MacPlace.restartArgv` with the id + the name Claude shows when a person gave it; an
  interpreter-run Claude becomes its script), the folder, the variables carried / dropped (the terminal's own:
  `TERM*`, `SHLVL`, `PWD`, `ITERM_*`, `__CF*`, `XPC_*`, …; Dozable's own: `DECKHOLD_*`, `CHAT_*`; `CLAUDECODE`) / added,
  Remote Control, what Claude restores, what is lost (child programs by name and port, background tasks, a self-paced loop,
  unsent text) and "Make these services and schedules first" (one `doz service add …` per child that listens). Its sha
  excludes whether it is idle now; `agent-from` acts only on the sha shown (`ifPlan`, exit 3 when changed). `--no-fence` is
  required (a running copy has no fence; a conversation nothing holds lives in your own Claude folder).
- **The move** (`agent-from`): who asked (`acting`; "itself (a Claude Code agent, session …) for you" when the tool shell's
  conversation IS the one moved), `superadmin` from a person only, `--now` only when idle, one move per
  conversation and agent. **Kept by default** (0.60.25): `AgentFromRequest.keep` nil keeps it when the caller may keep it
  as it runs — rule 2's ceiling, `ActingFor.keepRefusal` with No fence and the command's bypass (`AgentFromPlan.keepDecision`,
  pure) — so the daemon restarts it when it dies and resumes it at login as itself; below the ceiling the move still goes
  ahead UNKEPT and the plan says so (`keepRefused`, a note naming who may keep it). `--keep` (true) insists: refused
  below the ceiling, nothing done; `--no-keep` (false) opts out. The keep is recorded on the session at the start
  (`MacKeep.keptBy` = who asked). `AgentFromPlanTests` (`testTheMoveIsKeptByDefaultAndNoKeepOptsOut`,
  `testACallerBelowTheCeilingGetsAnUnkeptMoveWithTheRefusal`, `testThePlanBelowTheCeilingIsUnkeptAndAskedKeepIsRefused`). The carried VALUES go to ONE keychain item of the session (`com.dozable.session-env.<store>.<S>`,
  JSON, `KeychainChunks`), names and a fingerprint in `MacSessionRecord.carriedEnvironment`; the identity is made
  (`origin` `continued`, unfenced, inbox to the session) or bound (`continuedFrom`; its token, memory, grants and ceiling
  kept); `<store>/mac-sessions/moves/<id>.json` (0600) is written and a task runs it — the request's answer comes at once.
- **Waiting for idle** is the record's own `status` — the TURN state (792: `idle` on three looks a second apart, spanning
  at least 2 s — `Timing.idleLooks`/`idleSpan`: a prompt just typed can leave the record `idle` for about a second — and
  read once more right before the hang-up: not idle then → back to waiting, nothing signalled); 792 (AD-F1):
  `shell`/`monitor` (`ClaudeResume.backgroundStatuses`: at its prompt with a `run_in_background` task or a Monitor) is
  idle too — never the process's children (they are the plan's "it loses" list); any other word is working, none is
  "can't tell" — never idle. The deadline is `--timeout` (else `agent.move_timeout`, 60 s): at zero, cancelled with
  nothing done. `agent-move-cancel` cancels while it waits.
- **Ending** the holder: SIGHUP to that ONE pid (never its group), up to 15 s for the pid to go AND its record to stop
  naming the id, then SIGTERM and 15 s more, then STOP — "pid N didn't end; nothing was started; your conversation is
  intact". Never SIGKILL. One line is written to the old terminal's output (never read, never typed into; none in a test).
- **Starting held** (`agentMoveStart`): `mac.open` unfenced with the held command, `recordedArgv` the same, the conversation
  id, the carried environment (`MacSessionsEnvironment.build(carried:)` — the person's own `CLAUDE_CODE_*` are carried,
  `CLAUDECODE` never) and `agentMacDelivery` (`CHAT_URL`, the token in a 0600 file named by `CHAT_TOKEN_FILE`); the record
  gets `agent`, `carriedEnvironment` and `origin`; an exit at once fails with its last lines and the hand command
  (variables by name). Never started while another process holds the id.
- **Verifying**: the held pid's own record must name the same id within 30 s (another id: the held copy is ended, failed);
  Remote Control `same` / `new` / `off` / `unknown` from `bridgeSessionId` before and after.
- **After**: `macReopen` (a restart, the keeper's) reads the carried environment back (refused when it can't be read —
  never started without it) and delivers the token again; `mac.open` keeps `agent`/`carriedEnvironment`/`origin` across a
  restart; forgetting the record deletes the keychain item and the token folder. A workspace or group whose manager names
  the agent takes its seat IN this session — bound while it runs, resumed from its record when it has ended, never a
  second program (workspaces.md, "A manager that is already a session of its own on this Mac"); a restart of it is never
  re-planned as a workspace's manager (`dozableAgentRelaunch` answers nil for a record with `origin` or `agent`). A daemon start continues every unfinished
  move from its record (`resumeAgentMoves`). Done: the log, Done for you (an agent asked); failed: This Mac's Needs you.
- **Room lines into a moved session that bypasses its prompts** (807, D-F22). A Claude Code session whose permission mode is
  `bypassPermissions` (`--dangerously-skip-permissions`, as a conversation started in a terminal often is) HOLDS every line
  another process writes into its inbox unless the line attests the sender's permission class — "Held message from another
  session … The sender did not attest its permission mode" (Deny / Deliver, `ctrl+x a`), shown as `blocked: needs
  permission`. Sessions Dozable starts itself run Claude Code's "prompting" class (no flag, or `dontAsk` when fenced),
  which never holds a line for that, so only a bypassed session hit it. Dozable attests, in Claude Code's own envelope,
  only what is true (chat.md, "The sender's permission class"): the daemon names each inbox participant whose own session
  runs No-fence and bypassed (`HeldInbox.bypassed`, in `held-sessions.json`), and into those sessions the person's own
  lines, the chat server's own words and the lines of another agent that is itself No-fence and bypassed on this Mac go
  attested "bypass"; every other agent's line (fenced, in a Sandbox, polling, unverified) is still held by Claude Code —
  its guard, kept on purpose. Nothing is written into Claude Code's settings and no flag is added to the moved command:
  Claude Code's own "always deliver" is the person's, in its screen (`ctrl+x a`, for that session until it restarts) or
  `crossSessionInbound` in their own settings (every session), and Dozable sets neither. `ChatSessionsAndFilesTests`
  (807), `HeldInboxTests.testOnlyANoFenceBypassedClaudeSessionIsListed`,
  `HeldInboxTests.testABypassedNoFenceInboxSessionIsNamedForTheChatServer`. 808 (D-F22a): the daemon names them at each
  session's open and at its own start, so an upgrade's daemon that adopts such a session needs no `sessions restart`
  (`HeldInboxTests.testADaemonsStartNamesAnAdoptedBypassedSessionForTheChatServer`).
- **A made agent that never started goes again** (792, AD-F4): a move that MADE its agent (`AgentMove.madeIdentity`) and
  is cancelled or fails before anything started (`removesMadeIdentity`: no `heldPid`) is undone by `agentFromUnmake`:
  its chat participant, its token's keychain item, its record (removed, not retired — nothing ever spoke as it), grants
  to `bot:NAME` made with it, and the session's carried-environment item; a retry then makes it afresh, never "binds".
  A bound agent is never touched. A daemon whose keychain is locked says so naming itself
  (`HostSessionKind.daemonLockedWords`, AD-F2). The CLI never follows an agent's move of ITSELF, `--wait` included
  (`AgentFromCLI.movesItself`, AD-F3). `make test-cli-agentfrom` AF10–AF12.
- **Test safety**: a guarded run looks for holders only through `DOZ_TEST_CLAUDE_PROJECTS` (`claudeFoldersViolation`) and
  reads or signals only a process whose program (or the script it runs) is under `DOZ_TEST_PROCESS_ROOT`
  (`processViolation`); the state machine's tests run on a fake system.

### Watching Claude Code (790c)

`HostCore+ClaudeWatch` reads each running Claude Code agent's live screen (this store's records only) every 5 s;
`ClaudeScreenSignals` (pure) reads its bottom 15 rows, joined so a wrapped phrase still matches (fixtures:
`Tests/Fixtures/claude-screens/`, Claude Code 2.1.332, with its README). Idle is the screen alone: an empty prompt box (or
Claude's dimmed suggestion) with no spinner — never time since output. After a reply Claude offers the next command in
the empty box, drawn dim; the text alone cannot tell it from a typed draft, so when the text's box holds something the
screen's CELLS are asked (`claudePromptGrid`: the session's status watcher, else on this Mac a momentary capture) and
text drawn faint or in a neutral grey — and the inverse cursor on a suggestion's first letter — counts as empty
(`ClaudeScreenSignals.promptRow`; only when the cells' prompt row is the text's). Text in normal intensity stays unsent
input (791 S-F1; fixtures `suggestion-dim`, `suggestion-grey`, `draft-typed` `.grid.json`, and `.ansi` for
`make test-cli-host` SC9). Nothing is judged until `claudeWatchGrace` (180 s)
after the run started (a resumed conversation is slow).

- `/remote-control` is typed through `feedType` only by `RemoteControlNudge.decide` (pure; the table in
  `ClaudeScreenSignalsTests`): `mac.remote_control` reconnect, the agent's command has `--remote-control` or it was launched with it
  (`remoteControlAtStart`, 928), its screen says
  dropped (`Remote Control disconnected`, the device switched account at `/login`) or unavailable after a restart, no
  account trouble, idle. Unavailable: once per run; dropped: once in 10 min, 3 an hour. Each send is a note and a notice
  (the health feed, or this Mac's Needs you for an agent in no workspace) and a mark.
- Account trouble is an error on screen only: a kept agent's `MacKeep.waiting` `account` (never retried — not active),
  `account.trouble` in this Mac's Needs you and the accounts feed; cleared when the error leaves the screen, the Mac's
  login (`LoginWatcher` `mac`) turns `ok`, or a person restarts it.
- F6: the footer's "bypass permissions on" → `MacSessionRecord.bypassFrom` (`settings` when Claude's settings set it, else
  `screen`); `ClaudePermissionMode.effective` (command → settings local/project/user, read only, no link → screen) decides
  bypass for consent, and the consent's command carries the effective mode.
- This Mac's Needs you (`HostStatus.needsYou`, 790c F7): each notice about an agent holds only while its cause does
  (`needsYouHolds`: stopped restarting, waiting for consent or its account; information while it is kept and not ended;
  nothing once its record is gone), one per agent and kind; information is `dismissible` (`needs-you-dismiss`, one
  HostOp; `doz daemon dismiss ID`; `needs-you-dismiss` on the page, this Mac's own browser only) and goes after a day.
  `make test-cli-host` KR13.
- F9: Claude's bypass question at its start (`Read.bypassQuestion`; fixture `bypass-question`) is never answered: a kept
  agent's `MacKeep.waiting` `question` with why, a `claude.question` Needs you entry (it needs the person), a mark;
  cleared when its screen moves on. Doctor's "bypass question" row names a kept Fenced Claude that bypasses by its
  settings (its fenced home is fresh each start). Carrying the acceptance into the fence is NOT done (the owner's
  decision). `make test-cli-host` CW7.
- Marks (`SessionRow.claudeMarks`): waiting for you, login expires in N days, the trust question (never answered),
  Remote Control's state, the last nudge.
- `make test-cli-host` CW1–CW6 (a fake claude drawing a fixture, recording what is typed).

### Fenced sessions on this Mac (`doz run @mac --fenced`)

`MacFence.swift` (the request, the record, the grants), `MacFencePaths.swift` (refusals, the home's read allowlist),
`MacFenceProfile.swift` (the Seatbelt profile), `MacFenceEnvironment.swift`, `MacFenceSessionFolder.swift`,
`MacFenceHostFS.swift`, `MacFenceGit.swift` (the git guard), `MacFenceStop.swift`, `PathEventStream` (FileWatch.swift),
`HostCore+Mac.swift` (`macOpenFenced`, adoption, `session-resume`, `session-quarantine`, `bindFenceGitHub`,
`openFenceDoors`), `MacFenceDoors.swift`, DozableCLI `FenceConnect.swift`, deckhold.c `fence_args`;
`MacFence*Tests`, `FenceConnectTests`, `make test-cli-fence`, `Scripts/fence-read-probe.sh` (the allowlist against this
Mac's real home, read-only), `Scripts/fence-freeze.sh` (a person's live run → the Mach lists). The default for a new
session (`mac.fence` = `on`); `--unfenced` is the session above, unchanged. The manual's page is
`docs/manual/34-sessions-on-this-mac.md` (the five cases, the file model, what the fence is not).

**A workspace's manager is a fenced session too** (`doz workspace start`; workspaces.md, "The manager"):
`macOpenFenced(botSecrets:managerStart:)` takes a **bot-held** launch secret — `CHAT_TOKEN` (placeholder) and
`CHAT_TOKEN_FILE` (`etc/secrets/CHAT_TOKEN`), its value read by the proxy from the bot's own keychain item, never copied
into an item of the session's and never deleted with it — and writes START at `etc/manager/start.md` (host-owned, the
program reads it). Only the daemon makes one: a client's `--secret` never carries `bot` (`checkedLaunchSecrets` clears
it). A start after a stop goes through `macReopen(extra:botSecrets:managerStart:)`, so the conversation recorded at the
stop is resumed with a fresh secret, the same environment and START.

**A workspace's sleep is an end and a resume** (workspaces.md, "The lifecycle"): `doz workspace sleep W` ends each of its
sessions on this Mac with `macEnd` (its `claudeSessionID` learned first, the record and its launch secrets kept — only ending a
session already ended forgets it), and `doz workspace wake W` opens each again through `macReopen` (`MacPlace.restartArgv`:
`--resume` the conversation it held; a program with no conversation starts fresh) — a worker's with `startFolder: "worker"`,
its START rewritten, a bot's secret given again (`relaunchWorkerOnMac`). Delete forgets a manager's or a worker's record.

**So is a fenced worker** (`doz worker add`; workspaces.md, "Workers"): the same open (`launchAgentOnMac`) with
`startFolder: "worker"` (START at `etc/worker/start.md`), its bot's bot-held secret or — anonymous — a daemon-made one
already kept as the session's own item (`mac.W-NAME`), and `openURL` and `clipboard` off. `doz worker end` ends it
(`macEnd`), drops its secret from the session's record and deletes its item; the record stays unless `--rm`. A worker in
a SANDBOX that another agent shares gets its own variables, and the daemon gives its session alone `CHAT_TOKEN` /
`CHAT_TOKEN_FILE` from them (`sessionSecretAliases`, read by `openSession`).

- **The principle:** nothing a fenced program can write is later executed or loaded by anything unfenced, except the
  project's own files. Its temp, every tool cache it knows of, `XDG_CONFIG_HOME` and git's global config are its own
  (`~/Library/Application Support/Dozable/fence/<8 hex of the store>/<session>/`: `tmp/` emptied at every open, `cache/`
  and `derived/` kept — emptied when an open WIDENS the grants — `etc/` host-written and read-only, `ssh/known_hosts`).
- **The profile** (deny default, the LAST matching rule wins): reads are the system roots and an allowlist of the home
  (toolchain roots, the PATH and its links' targets — never a folder directly in the home, never a secret place —,
  `~/.ssh/config` and `*.pub`); writes are the folder and `--write` folders; git's hooks folders (any depth), a `.git`
  renamed or removed, an absent top `.git`, an in-tree `core.hooksPath` and git include targets are denied; then the
  fence root closed, this session's folder opened again, and the store, the socket folders and doz's settings closed
  last. The network: only `localhost:<the session's proxy port>` (and `--local-port` ports, the doors by literal); the
  Keychain's services only with `--keychain`. **Listening on any port** (687, `mac.fence_loopback_listen`, OFF by
  default; `MacFence.loopbackListen`, recorded, the capability `listen`): `(allow network-bind network-inbound (local
  tcp "localhost:*"))` — never an outbound rule (an outbound `localhost:*` reaches every other program's loopback port;
  Seatbelt has no "its own listeners" filter, so a program cannot reach its own listener unless the port is a
  `--local-port`). Probed (the workspace's `probes/687-*/loopback-listen-probe.sh`, `inbound-peer-probe.sh`): Seatbelt
  does NOT restrict a bind's address — `localhost:N` (and `*`) lets the program bind `0.0.0.0` and this Mac's LAN
  address, and a LAN client then reaches it; neither a `(remote …)` filter on `network-inbound` nor `tcp4`/`ip` forms
  change that. So `--local-port N` has always meant "N on every address", and the any-port setting is off until the
  owner decides; the capability and the setting's text say the limit. `MacFenceNetworkTests`, `make test-cli-fence`. sandbox-exec sits between the holder (unfenced) and the program; the
  holder puts its pty in `TTY` (only in sandbox-exec's own arguments).
- **The system logger's socket is open to send to** (892, `MacFenceProfile.systemLogSocket`: `(allow network-outbound
  (literal "/private/var/run/syslog"))`). What wrote there was never the program — dozchat.c has no logging call, and a
  fenced `doz` (a workspace's stub agent) was refused the same way. At every process start libxpc checks the main
  executable's bundle; the profile lets the program read doz and dozchat-mac only as ONE file each (never their folder),
  so the check ends "bundle … tainted with reason "missing root"" (`com.apple.xpc.bundle`, a debug line), and that
  early in the process libSystem sends it through `_os_log_simple` (libsystem_platform), a datagram socket connected
  to `/private/var/run/syslog`. Refused, the line was lost and the kernel logged one refusal per process: on 14 Dec ten
  stub agents leaked by a test run each ran `dozchat-mac listen` every 8 s, ~35,000 `doz-fence:` lines in eight hours.
  Reproduced with a profile that reads the binary only by literal: refused; with this rule: no refusal, the taint line
  delivered. Stopping the write would mean opening the program's folder to reads (libexec/doz and everything beside
  doz) — wider than this — so the fence allows the send, as Apple's own `system.sb` (imported by every App Sandbox
  profile) does with exactly this rule. Why it is safe under the principle above: it is connect-and-send to one
  datagram socket — no file rule names it or `/private/var/run`, and nothing comes back; what is sent lands in the
  system log, which nothing unfenced executes or loads; the program could already write that log through the logger's
  Mach services (`com.apple.system.logger`, `com.apple.logd`), so nothing widens; and a line sent there is syslogd's,
  never the kernel's Sandbox line `MacFenceDenials` reads (`processID == 0`), so a fenced program cannot forge or hide a
  refusal. Every other socket under `/private/var/run` (mDNSResponder's included) stays shut.
  `MacFenceNetworkTests.testTheSystemLoggerSocketIsSendOnly`, `testTheProfilesNetworkRules`, `MacFenceTests`.
- **The Mach lists are PROVISIONAL** (`MacFenceProfile.agentMachServices`, `xcodeMachServices`): set from probes with
  a scratch Claude Code and a scratch Xcode build; they are frozen only from a person's live runs
  (`Scripts/fence-freeze.sh`, and `--xcode`/`--simulator --run '…'`) — the versions recorded beside them then. The
  manual says they may still change.
- **The daemon never follows a link the fence planted** (`MacFenceHostFS`: `O_NOFOLLOW_ANY`, `dirfd` walks, one-link
  regular files) — every clear, read, strip and quarantine of a fence-writable path. A file with no name left
  (`st_nlink == 0`: replaced by a rename between the open and the stat — git writes `config.lock` and renames it over
  `config`) is opened again, never refused as a hard link: that refusal stopped a fenced `swift build` mid-clone
  (`testAFileReplacedByARenameIsReadAgainNotRefused`).
- **The git guard** (one per fenced session, the daemon's): the baseline at open (every repository's config entries and
  hooks), FSEvents over the folders, a full check after the watch starts. A config key a fenced program may not add or
  change (anything outside `MacFenceGit.allowed`), a `.git` file pointing outside a watched worktree/module, a bare
  repository's shape, a repository arriving with a hook (a tree renamed in — the profile only stops writes AT those
  paths) are violations: every process of the fence is SIGSTOPped (`sandbox_check` — SPI, its path argument on the
  stack on arm64 — finds them by the session's sentinel, detached ones included), the change taken out (git itself
  parses and strips a private copy), the text kept in `<store>/mac-sessions/quarantine/<session>/`, the session stopped
  until `doz sessions resume @mac S`. Two fenced sessions in one folder are both stopped (the guard cannot tell which
  wrote). A fenced session keeps the daemon up (its guard is the daemon's); ending one kills every process of its fence.
- **Residuals, stated:** names and sizes of files are readable everywhere (`file-read-metadata`); another same-user
  process's ARGV is readable through `kern.procargs2` (Seatbelt does not govern it on macOS 27 — the kernel returns no
  other process's environment, fenced or not); between a git config write and the guard's stop (< 1 s) an unfenced git
  run in the folder could read the key once; macOS's certificate service (trustd) fetches revocation data on the
  program's behalf except under `locked`; with `--simulator` the Simulator and what it launches run outside.
- **Protocol:** a fenced open carries `HostProtocol.fencedVersion`, so a daemon older than fenced sessions refuses it —
  never opens it unfenced.
- **The agent's config folder** (`MacAgentConfig.swift`; the recipe's `launch@1 mac_config` — recipes.md): only for a
  program an EMBEDDED recipe declares (`AgentRecipes.macAgent`: Claude Code) — the program is `MacPlace.program(argv)`:
  argv[0], or past a leading `env NAME=VALUE …` (713; any `env` option → not recognised), and EVERY place that asks
  which program a session runs asks there (the plan, the login, the facts prompt, a restart's resume, the capabilities,
  the default name). Every fenced session gets `CLAUDE_CODE_TMPDIR` = its `tmp/` whatever its program (a script may
  start claude; without it Claude Code exits at start on `/tmp/claude-<uid>`), and (794) `XDG_RUNTIME_DIR` = its short
  runtime folder (`MacFence.runtime`, `<user temp>/dc-<8 hex>`), where Claude Code makes its messaging socket — the one
  Unix socket a fence may listen on (chat.md, "A fenced session is found by the session Dozable holds"). A fenced Claude
  Code (`AgentHousekeeping.isClaude`) is started with `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` (Dozable's own value,
  set after the allowlist — the daemon's `CLAUDE_CODE_*` are still never carried and `-e` still refuses the name) unless
  its LAUNCHED argv asks for `--remote-control` (only its own: 928's launch settings never add it to a fenced Claude
  Code, `LaunchRemoteControl.notInFence`), which Claude Code
  turns off with that switch; and (795) ALWAYS with
  `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1` — the first switch does not cover the official plugin
  marketplace's registration, which a fresh agent folder does by cloning it from github.com (Claude Code's env-vars page
  says so); it leaves Remote Control on. Applied in `MacSessions.open`, so every fenced open and reopen (`sessions
  restart`, the keeper, a login) gets both; a proxied sandbox's Claude Code session the same (`Sandbox.openSession`).
  `AgentHousekeepingTests`. `private` (default; flag `--agent-config` >
  `recipes.V.P.mac_config` > `mac.agent_config` > the recipe's `default`): `CLAUDE_CONFIG_DIR=<session>/agent`, re-seeded
  at EVERY open through `MacFenceHostFS` — cleared but its transcripts (`projects/<folder>/*.jsonl`, regular files),
  the person's instructions/skills/agents/commands/output styles as LINKS (daemon-owned: the profile write-, rename- and
  unlink-denies each, and the folder itself), each target and every link inside it (depth ≤ 8, ≤ 4096 entries) resolved
  and refused when it is the home, a secret place, the store/sockets/doz settings/Keychain/fence root, or a writable
  root — else allowed READ-ONLY in the profile; `settings.json` written from the recipe's `clean_copy` keys only (+ the
  history mapping under `keep`), 0444 and daemon-owned; `.claude.json` built (onboarding, the person's `theme`, the folder
  trusted, an API key's placeholder accepted); on the FIRST open the folder's own conversations cloned in. `shared`: the
  person's real `~/.claude` (refused when it is a link) and `~/.claude.json*` readable and writable — nothing seeded, no
  history key ever written there, `grants.sharedConfig` (a re-open into shared empties the caches), said at start, in
  `sessions @mac` ("shared config (less isolated)") and in the capabilities.
- **Transcripts** (`MacTranscripts.swift`, `HostCore.macCarryBack`): a private folder's conversations go back into the
  person's own `~/.claude/projects/<folder>/` at `end`, before `forget`, at restart, and when the daemon first sees the
  program ended or gone (`fencedMacSessions`, adoption) — idempotent by `name:sha256` (`MacFenceRecord.carried`).
  Only `<uuid>.jsonl` (lower-case RFC 4122) of JSON-object lines whose every `cwd` is the folder, regular, one link, ≤ 64
  MiB (≤ 1 GiB a session) — anything else skipped and named in the end message; `memory/` and every other entry never
  touched. Destination made 0700 by `ensureDirectory` (refused through a link); a same-named file replaced only when it
  is a byte-prefix of the new one, else the new one is `<uuid>.doz-<tag>.jsonl`. `keep` (`DozableSettings.history`,
  flag `--history`): also archived in `<store>/mac-sessions/transcripts/<session>/<ended-at>/` (`session-transcripts`,
  `doz sessions @mac --transcripts S [--export DIR]`); `agent-default`: carried, not archived, the end message gives the
  recipe's `agent_default` words. A restart of a private session continues from `agent/projects`.
- **Exporting** (`MacTranscriptExport`, `TranscriptCopy`; `doz sessions @mac --transcripts S --export DIR`): ONE copier for
  every session on this Mac. `session-transcripts` is read-only (in-process with no daemon); its listing keeps the
  archive's `items` (the dashboard's) and adds `conversations` — a fenced session's carried copies, exactly the
  `MacFenceRecord.carried` `name:sha256` (its name or `<uuid>.doz-<tag>.jsonl`), exported only while the sha256 still
  matches; an unfenced session's `<projects>/<the folder's name>/<id>.jsonl` for each recorded id (the folder as given or
  resolved) — never a listing, so another session's file there is never found. Each is read with no link in its path
  (`MacFenceHostFS.readRegular`: `O_NOFOLLOW_ANY`, then `fstat` — regular, one link, this user's, ≤ 64 MiB), a
  conversation's name and every `cwd` checked, swept (`ExportSweep`), written into an `ExportFolder`; `manifest.json`
  names each with its source and the sha256 of the source and of the copy. `TranscriptCopyTests`, `make test-cli-host` T1–T3.
- **Forgetting** (`session-forget`, `HostCore.macForgetSessions`; `doz sessions @mac --forget-ended [--dry-run] [--yes]`,
  `--forget S`): under the session gate, the named sessions or every ended or gone one; each fenced one carried back
  first (idempotent), then `macForget` (the factored-out end of `macEnd`'s not-running branch). Kept, each with why: a
  running session, a workspace's (its workspace forgets it), one whose carry-back was refused or left a conversation
  behind (what is never carried by design does not keep it). `dryRun` answers in-process with no daemon. The dashboard's
  `mac-session-end` sends `onlyRunning`, so a browser forgets only through Remove. `MacForgetTests`, `make test-cli-host`
  F1–F4, `make test-cli-fence` 3.9e.
- **The Claude login** (`HostCore.fenceAccount`, `bindFenceAccount`, `bindAnthropicAccount`): for an agent program only,
  `--account NAME|mac|none` (else `mac.account`): a placeholder minted at open (`CLAUDE_CODE_OAUTH_TOKEN` for this Mac's
  login or a setup token, `ANTHROPIC_API_KEY` for an API key), its sha256 in `MacFenceRecord.placeholderHashes`; the
  session's proxy is a `CredentialTarget` like a sandbox, bound by the SAME account wiring before it starts accepting
  (`installProxy`, adoption): `LoginWatcher` subscribes it as `@mac S` (access token only), strict foreign policy (its own
  credential is refused, nothing injected beside it), no fallback (`none`/missing → the proxy's 401). `-e` of a key
  variable is refused.
- **Facts** (`MacAgentPrompt.swift`, `mac.agent_prompt` = `fenced` | `always` | `off`): Claude Code's argv gets ONE
  `--append-system-prompt` combined with the person's own (the launcher's rule); the record keeps the person's argv.
- **Bridges** (`HostCore.fencedBridge`): the session's `etc/bin/open` and `xdg-open` (first on PATH, `BROWSER`) send the
  guest shim's markers; for a FENCED `@mac` session the daemon takes them: `BrowserBridge.check`, a sign-in callback only to a
  `--local-port` (the browser reaches the program directly; any other port refused before opening), `WorkspaceFiles` with
  the session's folder as the share; OSC 52 write-only, announced as "S (fenced) copied N chars: '<first 40, controls ·>'".
  `MacFenceRecord.bridges` from `--open-url/--open-files/--clipboard` or `mac.open_url/open_files/clipboard`; live with
  `doz sessions bridges @mac S` (`session-bridges`). Unfenced sessions: unchanged.
- **Capabilities** (`MacCapabilities.swift`, `MacFence.capabilities`): ONE function from a `MacCapabilityShape` (a record,
  or `doz run @mac --dry-run`'s flags + settings) — `SessionRow.capabilities` for every `@mac` row, `--capabilities S`,
  `--dry-run`.
- **git and ssh through the proxy** (`FenceConnect.swift` in DozableCLI — `doz fence-connect HOST PORT`, handed over by
  `DozableEntry.main` before anything of doz is read): `GIT_SSH_COMMAND` and the session's `etc/bin/ssh` shim give ssh
  `ProxyCommand="<doz>" fence-connect %h %p`, `UserKnownHostsFile=<session>/ssh/known_hosts` and
  `StrictHostKeyChecking=accept-new` (a new host key is kept in the session; a CHANGED one still fails). It CONNECTs
  through `$HTTPS_PROXY` (only `http://USER:PASSWORD@127.0.0.1:PORT`) and relays stdin/stdout; the proxy judges the name
  (port 22 is never decrypted). The profile reads doz's own file only (`MacFence.dozExecutable`) — and dozchat's
  (`MacFence.dozchatExecutable`, `MacDozchat`): the session's `etc/bin/dozchat` shim execs `dozchat-mac` beside doz, the
  chat-room member (chat.md, "dozchat"); none in an unfenced session or the helper build. 798 (D-F15): both are named by
  their STABLE path (`StableExecutable.stable` — through a Homebrew formula's `opt` link, which an upgrade moves; a keg
  path is removed by `brew cleanup`), Seatbelt judges the resolved file, so the profile also reads the same file in ANY
  version of that formula's keg (`MacFence.installedReads`: `^<prefix>/Cellar/<formula>/[^/]+/<rest>$`; a link elsewhere:
  its resolved file). A daemon's start (`adoptMacSessions` → `refreshAdoptedFenceShims`) rewrites each running fenced
  session's `etc/bin/ssh` and `etc/bin/dozchat` to this build's paths — no restart. Residual: a session started by an
  older build keeps the keg path in its `GIT_SSH_COMMAND` (an environment cannot change under a running program) until
  its next restart; its profile already reads `/opt` (a default Homebrew prefix) whole. git's command-line
  config (`MacFenceEnvironment.gitConfig`): `credential.helper` emptied (the system's osxkeychain helper — closed with the
  Keychain, and under `--keychain` it would store the placeholder in the person's Keychain), then github.com's helper:
  the placeholder from `$GH_TOKEN` with `--github`, else one that says how to get a credential and answers `quit=1`.
- **GitHub as the person** (`--github read|push`; `HostCore.bindFenceGitHub`): the sandboxes' machinery — `github:as-you`
  (+ `github:push`) added to the session's policy at open, the token READ ON USE by the vault's provider (`gh auth token`,
  or the default key, per `github.credentials`; a guarded run only ever `DOZ_TEST_GH` — never the person's gh), a
  placeholder minted at open into `GH_TOKEN` (its hash in the record, `binding(ofVariable:)`), `GitHubGate` with the
  sandboxes' read-only rules (`GitHubAccess.pushOff` names `doz run @mac --github push` for `@mac S`). The mode is the
  record's, narrowed LIVE by the policy (`doz net deny @mac --session S github:push|github:as-you`), widened only at a
  start. `-e GH_TOKEN/GITHUB_TOKEN` refused. **gh** cannot use the decrypting tunnel: Go on macOS verifies with the
  system's trust only (SSL_CERT_FILE ignored — probe), so gh gets its own DOOR: `GH_CONFIG_DIR=<session>/cache/config/gh`
  (written again at every open; gh rewrites it) whose `http_unix_socket` is `<socket folder>/NAME.gh`; gh then speaks
  plain HTTP there, and the daemon serves it as the inside of a decrypted tunnel (`EgressProxy.serveUnwrapped`: GitHub's
  four credential hosts only, the policy, the swap, the gate, the log).
- **The SSH agent** (`--ssh-agent`; `MacFenceDoors.swift`): the door `<socket folder>/NAME.agent` (0600), each
  connection relayed to the daemon's `SSH_AUTH_SOCK` (a guarded run: ONLY `DOZ_TEST_SSH_AUTH_SOCK`) through
  `SSHAgentRelay.relayFiltered` (list, sign, session-bind — never add, remove or lock); `SSH_AUTH_SOCK` in the session is
  the door; the proxy allows `github.com:22` (`sshToGitHub`). Doors live while this daemon serves the session's proxy
  (`MacFenceDoorSet`, `HostCore.macDoors`: opened before the program starts and at adoption, gh's door attached to the
  proxy when it is made — a connection before that waits ≤ 10 s; closed with the proxy); the profile allows a connect to each
  door by literal (`network-outbound`) while the socket folder stays closed to files — verified.
- **Worktrees, submodules, LFS**: a folder whose `.git` is a FILE is a worktree: `MacFenceGit.worktreeCommon` resolves its
  `gitdir:` and `commondir` (refused when unreadable, not inside the common folder, or in a closed place); the common
  git folder is writable (`MacFence.gitCommon`, recorded, in the grants), its `hooks/` and modules' hooks write-denied,
  the main working tree not opened, and the guard watches it (`MacFenceGitGuard.gitCommon`: baselined, FSEvents, never
  walked for repositories). Submodules: `.git/modules/**/hooks` write-denied at any depth; a module's `core.worktree`
  is allowed when it resolves inside the folder (`git submodule add` writes it). LFS lives in `.git/lfs` (writable);
  git-lfs's standard `filter.lfs.*` come from the person's global config.
- **Any local port** (`--any-local-port`, 822: `doz run @mac`, `doz worker add`; `MacFence.anyLocalPort`, in the request,
  record, grants — a widening — and capabilities): bind and accept `localhost:*` (as `mac.fence_loopback_listen`) and
  connect to `localhost:*`, then a `(deny network-outbound (remote tcp "localhost:P"))` per Dozable port
  (`HostCore.dozableLocalPorts`: `LocalDashboards.protectedPorts` and the chat server's page and line ports, as they are
  at the open — recorded as `dozablePorts`), AFTER the wildcard (the last match wins; probe and
  `MacFenceNetworkTests.testAnyLocalPortIsHeld`). Seatbelt cannot keep a listener to the loopback (687) nor tell the
  program's own servers from another program's, so other loopback services become reachable — said in the line, the
  capability and the manual.
- **Chrome** (`--chrome`, 821: `doz run @mac`, `doz worker add`; `MacFence.chrome`, in the request, record, grants — a
  widening — and capabilities): Chrome registers as an application at its start, headless too, and aborts when
  `com.apple.coreservices.launchservicesd` is refused; its power monitor crashes without `RootDomainUserClient`; its
  processes register and look up `org.chromium.*`. `--chrome` opens exactly those (`MacFenceProfile.chromeMachServices`,
  `chromeMachPrefixes`, the one user client) and reads `MacFencePaths.chromeReads`; an OPEN stays refused —
  `(deny lsopen)`, also the default, said again last (probe: `open -a Calculator` under it fails with -54), so the
  check-in launches nothing outside: a boundary still, unlike `--simulator`. Chrome's own sandbox cannot nest in the
  fence's (`sandbox initialization failed: Operation not permitted`), so it runs with `--no-sandbox`; the facts say so.
  Found with chrome-headless-shell 131 on macOS 27.2.1; `MacFenceToolsProfileTests.testChrome`.
- **Xcode** (`--xcode`: profile `xcode`; `--simulator`: `simulator`, implies `--xcode`): reads `~/Library/Developer/Xcode`
  but its `DerivedData`, `Archives`, `Products` (`MacFencePaths.xcodeReads/xcodeClosed`); `DOZ_DERIVED=<session>/derived`
  for `-derivedDataPath`; `MacFenceProfile.xcodeMachServices` (PROVISIONAL — empty: a scratch macOS tool built with the
  agent's services) — LaunchServices and CoreSimulator never; `--simulator` adds them (`simulatorMachServices` +
  prefixes) and `~/Library/Developer/CoreSimulator`, labelled "a guard rail, not a boundary" everywhere (what it launches
  runs outside). No profile allows a preference write. Every profile lets Apple's build tools use their item-replacement
  folders (`<user temp>TemporaryItems/NSIRD_<program>_*`, `MacFenceProfile.replacementPrograms`) and the Swift driver its
  `TemporaryDirectory.*` — macOS puts them in the user temp folder whatever TMPDIR says (without them `swift build` and
  `xcodebuild build` fail); nothing else of the user temp folder. 687 (dozable issue 40: `swift build` passed,
  `swift test` failed "unable to write manifest … XCBuildData/…/manifest.json", in `$DOZ_DERIVED` and in `.build`
  alike): the program name is the one it was STARTED as — `swift test`/`swift run` are `swift-package` as `swift-test`/
  `swift-run`, so their folder is `NSIRD_swift-test_…` (the fence's refusal named it: `file-write-create …/T/TemporaryItems/
  NSIRD_swift-test_…`) — both added; then Swift Build's own `swbuild.tmp.<random>` (mkdtemp in the user temp folder,
  the test bundle's Info.plist) is allowed like `TemporaryDirectory.*`. Still refused, harmlessly: `swift-frontend`'s
  `<user temp>swift-generated-sources/` (macro expansions kept for diagnostics — a fixed, shared folder; not opened).
  `make test-cli-fence` (tools: a fresh `swift package init --type library`, `swift build` then `swift test` with the
  documented flags, and `swift test` with the default `.build`). `Scripts/fence-freeze.sh --xcode --run '…'` is the
  person's freeze run. A plain `xcodebuild build` (no signing) needs neither LaunchServices nor a preference write.
- **Tools inside a fenced session** (macOS 27, probes and `make test-cli-fence`):

  | Tool | Fenced | How |
  |---|---|---|
  | git over https | works | `HTTPS_PROXY`; the session's CA through `GIT_SSL_CAINFO` when the proxy decrypts (GitHub with `--github`) |
  | git over ssh, `ssh` | works | `doz fence-connect` (ProxyCommand); keys only through `--ssh-agent`; host keys in the session |
  | GitHub (git, `gh`) | `--github read\|push` | the placeholder swapped by the proxy; gh through its door (Go on macOS ignores a session CA) |
  | signed commits | ssh signing with `--ssh-agent` (`-c gpg.format=ssh -c user.signingKey=…`); gpg fails (its home is closed) | `gpg.*` and `user.signingkey` are not carried from your config |
  | worktrees, submodules | work | above; a submodule's `submodule.*.update` stops the session |
  | git LFS (GitHub) | works | GitHub serves LFS objects from `github-cloud.githubusercontent.com`, part of the `github` permission |
  | Go | works on tunnels; `GOPATH` is the session's (its sumdb), so `go install` lands in its caches | the system's trust (trustd; closed under `locked`) — a daemon the proxy decrypts fails (Go ignores a session CA) |
  | Node, npm, pnpm, bun | work | `NODE_USE_ENV_PROXY=1`, `NODE_EXTRA_CA_CERTS`; caches in the session |
  | curl, Python (pip, uv) | work | the proxy variables; `REQUESTS_CA_BUNDLE`/`SSL_CERT_FILE`/`CURL_CA_BUNDLE` — the session's `etc/ca-bundle.pem`: `/etc/ssl/cert.pem`, then every system trust anchor it lacks (`SecTrustCopyAnchorCertificates` — Apple's cert.pem lags the System Roots, and outside the fence the tools fall back to the keychain's trust, which the fence closes: an allowed site failed curl with 60), then the session's CA. Apple's own `/usr/bin/python3` reads only cert.pem whatever `SSL_CERT_FILE` says (a site whose chain ends at a root cert.pem lacks fails there; pip, uv, requests and Homebrew's Python read the bundle) |
  | Swift / SwiftPM | `swift build --disable-sandbox --cache-path "$XDG_CACHE_HOME/swiftpm"` | SwiftPM's own sandbox cannot nest; git dependencies work; binary targets need their host allowed |
  | Xcode | `--xcode`: `xcodebuild … -derivedDataPath "$DOZ_DERIVED" -scmProvider system` | without `-derivedDataPath` it fails (Xcode's DerivedData is closed); signing needs `--keychain` |
  | Simulator | `--simulator` — a guard rail, not a boundary | LaunchServices and CoreSimulator open; what they launch runs outside |
  | URLSession tools, notarytool, codesign | fail closed | they ignore proxy variables (no direct network) / need the Keychain — run unfenced |
  | Java | fails closed | no proxy agent this release (`JAVA_TOOL_OPTIONS` not set) |
  | Docker, Podman, VMs | refused | no sockets, no launchd |
  | headless Chrome / Playwright | `--no-sandbox`, browsers in the session (`PLAYWRIGHT_BROWSERS_PATH`) | Chrome's own sandbox cannot nest |

## Session memory and saved screens

- **Saved screens exist ONLY for a sandbox one wakes back into** — paused, asleep, hibernated.
  A SHUT-DOWN sandbox shows no session screens anywhere: shutdown, reset, rm and a daemon that died with
  the VM (`recoverAfterStart`) DELETE them (`.removeSavedScreens`; the daemon also clears the terminal
  layout on shutdown, reset and death), `sessions`/`session-screen`/`inspect` list nothing for it, and
  the page shows the plain off state (its panes close, none is persisted, no grid tile). There is no
  "ended" screen: a session whose program exited has none (the next capture removes it).
- **Screens are saved while the guest can still answer**: `.captureScreens` is the FIRST step of
  pause, sleep and hibernate from RUNNING (planner data — `LifecycleTests`); never a shutdown, never
  from another phase (the guest cannot answer). It is best effort and bounded (3 s a session, 8 s in
  all): a failure keeps the previous file and is a note — it never fails or holds up the lifecycle
  action. Quit = Hibernate captures too.
- **A capture is a momentary attach that disturbs nothing**: `deckhold pipe` as a non-terminal
  exec, written `DeckholdFrame.captureRequest` in one go — HELLO **0×0** (keep the session's size:
  no SIGWINCH, no reflow) then DUMP — read until DUMP's answer (then stdin closes and the pipe exits),
  and always `delete()`d. Nothing is typed; no focus report is sent. While attached (milliseconds)
  deckhold counts it as a viewer, so it does not answer a program's terminal query itself — accepted.
- **Stored as text, not an image**: `NAME.vt` (the SNAPSHOT: VT that redraws the screen, capped at
  2 MiB keeping the newest lines after a soft reset), `NAME.txt` (DUMP's text, every control
  character removed — what the CLI prints) and `NAME.json` (`SavedScreenInfo`). 648: and `NAME.grid.json` (the screen
  as cells, `ScreenGrid` — what a tile paints in colour; `SavedScreenInfo.grid`, `SessionScreen.grid`, `WebSavedScreen.grid`)
  when the holder's `ls` line announced GRID (`grid=1`): the capture is then HELLO 0×0 + GRID 0 + DUMP
  (`captureWithGridRequest`) — never to an older holder, which would drop the capture at the GRID; a capture without
  one REMOVES an earlier grid (never older than the text beside it); validated again when read. 0600 files in a 0700
  `screens/`, written atomically, and never into a sandbox directory that is gone. A capture drops the
  screens of sessions the guest no longer runs. Duplicate, fork, restore points and templates copy
  disks BY NAME — never the screens (`SavedScreensTests`).
- **The periodic capture** (`daemon.screen_capture_minutes`, 5; 0 = off; read at daemon start): each
  running, not-busy sandbox — ONE `deckhold ls`, then an attach only for sessions whose `bytes=`
  moved since their saved screen. It is serialised with the lifecycle (the sandbox's gate).
- **Looking never wakes**: `sessions` answers from the saved screens (`saved: true`, `savedAt`,
  `savedReason`) while the sandbox is paused, asleep or hibernated — in-process too; `session-screen` (read-only)
  gives one back. The CLI prints the TEXT; `--vt` writes the guest's bytes only when stdout is not a
  terminal.
- **The layout is the daemon's** (`terminal-layout.json` beside `doz.json`, `TerminalLayout`: one or
  two panes, ≤ 16 tabs, session names by the daemon's rule, mode interactive|watch). `terminal-layout`
  is a read; `terminal-layout-set` goes through the daemon when one runs (serialised with `rm`) and is
  otherwise answered IN-PROCESS (it is UI state, like doz.toml — writing it never starts a daemon); it
  refuses to create a directory. Reset clears it. The web route decodes the body STRICTLY
  (`WebTerminalLayout.decode`) and the daemon validates again.
- **The page** restores the stored layout once per page load (`restorePanes`) — not while the sandbox
  is under way (it waits for the next settled refresh) — and writes its panes back (debounced) only
  after that, so arriving never overwrites the stored layout with an empty page. Restored tabs load
  their engine the first time they are SHOWN (a hidden frame has no size, and an interactive attach at
  no size would resize the session). A sandbox that does not run shows its saved screens in the
  frame's `saved` mode: read-only and selectable, sending NOTHING (no keys, reports, focus reports or
  paste); a key is only announced (`{t:'key'}`) and the page starts the ordinary wake/resume action.
  Once it runs, each saved pane (and grid tile) goes live IN PLACE (`{t:'live', mode}`, then the
  attach's SNAPSHOT). A saved pane holds no socket, so it keeps no daemon alive (T3).
- **New is new (S4)**: New shell (shell-N, the next free name — saved names count as taken) and the
  Terminal… dialog (a new shell, or a new session running a command) never attach to a running
  session; a running one is reached through its pane or Home's Open (635). Split's watch/attach kinds stay: they name the left pane's session explicitly.

## Boot logs

- **Every boot is kept** — each Start (`cold boot`), wake (`wake`, also a wake on use) and restore after
  a crash — by the DAEMON (`BootRecorder` from `beginBoot` to `endBoot` around the library call in
  `HostCore`): the sandbox's own daemon events of that boot (exactly what the boot view draws; never a
  connection record or a console line), that boot's part of `bootlog.log` (from its size at the start
  of a wake; all of it for a cold boot, which starts the file afresh), and `BootLogInfo` (started, kind,
  duration, result, failure). `<sandbox>/boots/b-<epoch ms>/{boot.json,events.jsonl,console.log}`,
  0700/0600, written atomically (a temporary directory renamed), never into a removed sandbox; the
  newest `daemon.boot_logs_kept` (5) are kept. Kept across reset, gone with `rm`, never copied by
  duplicate/fork/templates. Recording never fails a boot. 651: a wake's boot log also holds its background steps
  (recorded until `.afterWakeDone`, written then; its time is the wake's), and a restore into a new process
  times its parts as `restore: …` steps (kernel, image store, kernel sha256, vmnet, container object, VZ
  configuration, VZ restore, VZ resume, the proxy listener) — the extra over an in-process wake.
- **One renderer**: `BootLogs.render` replays the events through `ProgressBoard` +
  `ProgressTerminal.format` — the boot view's finished lines (✓/✗ with times) — then the console made
  inert (every control character removed). The CLI (`doz console --steps`, plain off a terminal) and
  the web's Boot log (`GET …/boots`, `GET …/boots/N`, rendered on the server, drawn in the frame's saved
  mode — read-only, no socket, any phase) use it. `boot-log` is a read-only daemon op (in-process when no
  daemon runs; the daemon adds the boot under way as number 1).

## Session bridges

- **One place: the daemon's attach relay.** Every terminal (`doz attach`/`run`/`up`, every `doz ui` pane)
  reads a session through `HostServer.pump`, so the bridges live there: `SessionBridgeScanner` takes
  OSC 52 and OSC 6340 (`doz-open`) out of DATA frames (never a SNAPSHOT — a replayed screen must not
  re-copy; `reset()` on each), `HostCore.bridge` decides (nonisolated — pbcopy and `open` never run on
  the actor), and each viewer is told with `ClientWire.notice` (`ESC]777;doz;notice;KIND;TEXT BEL`,
  every control character stripped). Both clients take notices out BEFORE `findEnding`, and hold an
  unfinished one (`ClientWire.unfinishedNotice`) — a notice split by a read must never reach a screen.
- **Two viewers of one session see every sequence twice**: `BridgeState.once` acts once (the copy's
  hash within 2 s — serialised, so two pumps cannot both act) and both get the notice.
- **An OSC 52 READ is never answered and never forwarded** (the outer terminal would answer it with the
  Mac's clipboard); logged once per session. Everything a scanner does not own passes through byte for
  byte (`SessionBridgeTests` cuts at every offset).
- **The CLI's drawn line** (a notice; B4's menu) is DECSC → bottom row → reverse video → DECRC, removed
  by a REPAINT (`ClientWire.repaint`, `0xFF 'S'`): the daemon sends deckhold HELLO 0×0 on the live
  connection (`SessionConnection.repaint`) — a fresh snapshot, no resize, no deckhold change.
- **Per-sandbox settings** (`DozableSettings.perSandbox`): `SandboxConfig.settings[key]` wins over the
  file (`HostCore.sandboxValue`); `sandbox-settings` reads (in-process when no daemon) and sets;
  `doz config … --sandbox`, `doz create` flags, `doz_project.yaml` keys (`DozableProject.settingKeys`,
  synced by `doz up`). `sandbox.agent_sudo` keeps its own field. The recipe words `approvals` and `history`
  (`DozableSettings.recipeWords`) stand for the sandbox's recipe's own key (`recipeWordKey`); `history` resolves with
  `follow` passed down (`DozableSettings.history(agent:own:from:)`, recipes.md).
- **The browser bridge (B2)** is DeckStack's technique, re-done (never a DeckStack dependency): the
  guest shim (`GuestCommand.openShim`, `/usr/local/lib/doz/bin`, written by `prepareGuest` AND at each
  session open — a woken sandbox predates it) writes ONLY `ESC]6340;doz-open;URL BEL` to `/dev/tty`, else
  `$DOZ_TTY` (deckhold exports the session's pty: a `setsid` opener has no ctty), else stdout when it IS a
  terminal, else refuses (exit 1) — `2>/dev/null` BEFORE `>` on each rung. **Never a line a person sees**
 : text written behind an
  agent's TUI desynchronises its cursor-relative redraw (Claude Code draws blanks as cursor jumps — the
  shim's leftovers showed where spaces should be: "space doesn't work" in the web pane, which attaches at
  the session's size and so never makes the TUI redraw); the Dozable notice tells the person, stderr + the
  exit status tell the caller. Every viewer reads the daemon's stream through ONE `ClientWire.ViewerStream`
  (notices out, the end found, a notice's start held — `XdgOpenSilenceTests` cuts at every offset). `BrowserBridge.check` = http/https only, never
  the Mac's loopback; `callback(in:)` reads ONLY `redirect_uri` (http, `localhost`/`127.0.0.1` exactly,
  explicit port ≥ 1024). `LoopbackForward` binds the Mac's 127.0.0.1 (+ [::1]) BEFORE the URL opens,
  relays each connection through `Sandbox.openGuestStream([deckhold, connect, -p, PORT])` (no NIC
  needed), ends 3 s after the first answered callback or at 10 min; one per sandbox. Notices and the
  daemon log show `BrowserBridge.shown` (scheme, host, path) — never the query (a sign-in's state).
- **A login shell resets PATH** (/etc/profile on Alpine and Debian): the shim's dir comes back through
  `/etc/profile.d/doz-browser-bridge.sh` (written with the shim). A test in `bash --norc -i` would not
  have caught it — `test-cli-browser` checks `bash -lc`.
- **tmux (B3) runs INSIDE deckhold**, never instead of it: `GuestCommand.inTmux` = `tmux -L doz-NAME -f
  tmuxConfPath new-session -A -s NAME ARGV…` — a server PER SESSION (a shared server would give a later
  session the first one's environment: its placeholders, its `$DOZ_TTY`). `tmuxPrepare` writes the conf
  and answers `tmux=yes|no` in the one root exec the session open already makes; no tmux → run without
  it + `SessionOpened.notice`. The conf keeps the bridges alive (`set-clipboard on` + the clipboard
  feature: tmux passes OSC 52 out; the shim sends its marker to `$DOZ_TTY` when `$TMUX` is set, because
  tmux drops a sequence it does not know). The "already running" check compares the wrapped argv too.
  tmux is in `devBaselinePackages` and `labPackages` — a recipe change: W28's "older recipe" names it.
- **Dozable's tmux 3.8 runs the sessions** (658; the bases ship 3.3a–3.6a — `probes/658-*` in the workspace):
  `Guest/tmux/build.sh` builds it static (aarch64-linux-musl) with the pinned Zig from sha256-pinned tarballs
  (tmux 3.8, libevent 2.1.13, ncurses 6.6 — terminfo from /etc, /lib, /usr/share, /usr/lib), committed as
  `Resources/tmux` (`make tmux` / `make tmux-verify`; audit 6c checks PROVENANCE.md and the licence texts);
  `ToolsLayer.tmuxSHA256` pins the bytes (`TmuxBinary.verified` refuses others; `$DOZ_TMUX` overrides). The tools
  layer copies it to `GuestCommand.dozTmuxPath` (+ the `/usr/local/bin/tmux` link when free) and KEEPS it when off.
  **A tmux server answers only a client of its own version**: `tmuxPrepare(session:)` answers `tmux=doz`, or
  `tmux=sys:PATH` when Dozable's is missing/cannot run/no xterm-256color terminfo, or when a LIVE server of that
  session runs another version (`list-sessions -F '#{version}'` — a session started before the update keeps its
  tmux); `inTmux(binary:)` puts that path first; `inTmuxForms` is what "already running" accepts; `endSession`
  kills with Dozable's, then /usr/bin/tmux, /bin/tmux. The conf is unchanged and parses on both (3.8 and the
  distro's — `source-file -n` in the suite). **Theme**: tmux 3.8 sends `CSI ? 2031 h` + `CSI ? 996 n` at client start
  and asks OSC 10/11; an attached viewer's terminal answers (`CSI ? 997 ; 1|2 n`), deckhold does not (no colour-scheme
  callback), and tmux reports it to a pane's `CSI ? 996 n` — nothing to set (`theme` default: detect).
  **OSC 7501 does not pass**: tmux drops unknown OSC; Claude Code (2.1.310) and pi send 7501 plain (only images and
  clipboard are wrapped for tmux), so `allow-passthrough` would show nothing for them — left OFF (a wrapped report
  does reach deckhold with it on: measured). `make test-cli-tmux38` (Debian + Alpine, scratch store, seams).
- **The title and the Ctrl-] menu (B4)**: no reserved rows (599's ruling; 823 revisits it behind an opt-in — "The
  terminal frame and watching", below). The attach client pushes the
  terminal's title (CSI 22;0 t) the first time it sets one, re-renders `TerminalTitle` each minute and
  on every attach answer (a switch, a hold: the daemon's attach answer now carries `image`), and pops it
  (CSI 23;0 t) with W13's restore; `TitleFilter` keeps the session's OSC 0/1/2 out while it does. The
  menu: the FIRST detach-key press (any W16 encoding — `DetachKeyScanner` now returns what followed it
  in the read) opens it when stdin AND stdout are terminals; while it shows, `writeSession` drops the
  session's bytes (a notice waits in `pendingNotices`); closing it asks for a REPAINT. A second press
  within 0.5 s or at the menu detaches. n/p/s set `switchTarget` and shut the socket: the main loop
  reattaches THAT session in the same client. `MenuKey.decode` reads keys in plain, kitty CSI-u (a
  release is not a press) and modifyOtherKeys form. The web pane's tab renders the same template
  (`terminalTitle(t)` in `components/terminal.js`).
- **The session picker (879)** — `doz attach` with no name (alias `doz a`; `Attach.pick`). `SessionPicker`
  (`Sources/DozableCLI/SessionPicker.swift`, pure but `run`/`load`/`offerToStart`; `SessionPickerTests`): `load` reads
  `ls` then `sessions` for `@mac` and each sandbox through `queryMessage` (nothing woken or started — no daemon: the
  read-only core, as `doz sessions`); `rows` drops ended and gone sessions, keeps a sleeping sandbox's saved ones
  (marked asleep) and orders them with the Ctrl-] menu's OWN order — `MenuPanel.ordered(_:here:entry:)`, the 872 rank
  made generic over anything carrying an `Entry`, with no `here` — never a copy of it. `firstWaiting` is `--waiting`/`-w`
  (the first waiting row = the longest wait; none: `not-found`, exit 2, no picker). `State` + `handle(Input)` are the
  keys (894: menu keys, `/` to filter): ↑/↓, Ctrl-P/Ctrl-N, Home/End move; Enter and 1–9 → `.attach(row, watch:)` in
  the default mode (`State.watchDefault`: `ui.picker_default` `watch` or `--watch`), Shift-1–9 (`digit`: the US
  shifted digits `!@#$%^&*(`) and Shift-Enter (`csi`: only the CSI-u `13;2u` and modifyOtherKeys `27;2;13~` forms —
  never requested from the terminal) in the other, `c` / `w` always control / watch; `/` opens the filter line
  (`typing`: every printable character goes in, case- and diacritic-insensitive substring, order kept; Backspace /
  Ctrl-U edit; Enter closes it on the narrowed list, renumbered from 1); Esc clears a filter, else leaves; Ctrl-C /
  Ctrl-D leave; Tab (`State.box`) opens the detail box for the chosen row (`details` + `detailBox`: drawn in the Ctrl-]
  panel's frame colours, from `Row.detail` — only what the `sessions` row already carries: no daemon call; `clients` is
  one count, control and watchers not told apart), under the list or, with under three list rows left, the whole screen;
  while it is open every key is a menu key (even with the filter line open) and Esc closes it first; `replace` keeps the chosen session chosen across a refresh (every 2 s, only while a daemon
  runs). `screen` draws it (header with the waiting count, the filter, rows NAME · PLACE · the menu's word + how long it
  has waited (`waited`) + asleep · folder, a "more" line, the keys) on the alternate screen through `TTYChannel` raw
  mode; leaving restores the main screen, the cursor and the mode before `Attach.attach` runs the ordinary attach
  (`HoldHandoff.beforeAttach` + `AttachClient.run`), so Ctrl-] works as ever. Not a terminal: `plain` (a table) and
  exit 64 (`usage`); `--json`: `listing` (`{"sessions":[{place, session, state, words, since, folder, saved}]}`, exit 0)
  — the menu bar app's Sessions section reads exactly this (menu-bar-app.md, "Sessions"). No session at all on a
  terminal: `offerToStart` — `h` execs this program as `doz hold`, `c` as `doz hold claude` (the store kept in
  `DOZ_STORE`), any other key leaves.
- **The menu's panel (824)** — owner-approved mockup: the menu is a PANEL that grows up from the bottom, in the
  not-running panel's style. `MenuPanel` (pure, `MenuPanelTests`): `rows(model, cols:, termRows:, depth:, version:,
  atLeast:)` — the static wordmark `header` (cols ≥ 48, rows ≥ 18), a rounded frame titled with the session and its
  place ("this Mac · fenced" / "· no fence", a sandbox's name; without the wordmark "Dozable™ v…" joins the tag, then
  the version alone, then nothing), the state line (program · agent state · kept · in control / watching), "Sessions on
  this Mac" (the live sessions `n`/`p` cycle, from `sessions`: ▸ the chosen row, its number, name, agent state in its
  colour, folder, "← here"; cut to 5…1 rows with "(N more: ↑↓)", scrolled to the chosen one), the keys explained (cols
  ≥ 60, rows ≥ 30) or on wrapped lines, the note, and the bottom border "Ctrl-] again detaches". The fullest layout that
  leaves the program `programRows` (4) rows; every row ≤ cols − 1 wide; `Depth.none` has no escape. nil = nothing fits:
  the one-line menu above, unchanged (`menuAsLine`, `menuLineKey`). `atLeast`: the panel never shrinks while open (blank
  rows inside the frame) — the program's rows under it are not drawn until it closes.
  - **Keys** (`MenuPanel.decode` + `action`, pure): ↑/↓ choose a row (j/k are not read: `k` is keep running), Enter
    switches to it, 1–9 to that row, n/p, w/c (as before), `r`/`e` ask first, `k` keeps running / stops keeping (no
    question; this Mac only), `d` or the detach key detaches, Esc closes; any other key is ignored. At a question only
    y, n and Esc answer. Every key restarts the 30 s close (`menuKeyed`).
  - **Actions** (`menuAction`): exactly `PanelStep.request` — `.restart` (`doz sessions restart`; a watcher sends no
    size, so the session keeps its own), `.end`, `.keep`, `.unkeep` (`doz sessions unkeep`) — one at a time, the note
    saying what runs or the refusal. A watcher may restart, end and keep too (after the same question). A restart or
    end that is done closes the menu. The daemon's restart works on a RUNNING session in both places (`macRestart`:
    end then reopen, `macRestarting` makes an attached relay follow the new program, #673; a sandbox's
    `sessionRestart`: end then `openSessionLocked`). A sandbox's attach ends with its program, so the client follows
    it: `restartFollow` is pending while the request runs, and an `.exited` ending that comes meanwhile waits for the
    answer (`endedByMenuRestart`, at most 30 s) and reattaches the same session instead of ending.
  - **Drawing** (`drawMenu`): `MenuPanel.frame` writes only the panel's rows (DECSC … DECRC), so the program's frozen
    screen stays above it; with the terminal frame on, its bottom border is on the frame's row. Opening grows up from
    the bottom: `revealSteps` (a quarter, half, three quarters, all of the panel's TOP rows at the bottom of the screen)
    40 ms apart — not with colour off, `ui.motion` reduced, or while a countdown runs; only at the open (a later draw
    bumps `menuDrawGeneration` and the open's steps are skipped). A resize draws it again at the new size. Closing over
    the not-running panel clears the menu's rows and draws that panel again; a session that ends while it shows has
    its rows cleared (`eraseMenuForEnd`) before the terminal is put back.
- **The terminal frame and watching (823)** — owner: "reserve lines in the client terminal and report fewer available
  lines to the running program"; "a read-only (ie watching) toggle … that a human and an ai can understand when they
  connect, AND switch to write (ie control) mode"; "use the same style we did for the detached tui". Opt-in, because
  599 B4 ruled "no reserved rows":
  - **The setting**: `ui.terminal_frame` `off|on` (default off, `DOZ_TERMINAL_FRAME`), read once per attach; `doz
    attach --frame` / `--no-frame` win. It applies to every attach through `AttachClient.relay` (attach, run, up, new;
    `doz try`'s returning attach too); the flags only on `doz attach`. Shown only when stdin AND stdout are terminals
    and the terminal has `TerminalFrame.minimumRows` (10); a SIGWINCH below that takes it away (`ESC 7 CSI r ESC 8`)
    and above it brings it back (`frameResized`).
  - **The size**: the HELLO, every RESIZE and a panel's restart carry `rows − 1` (840: `rows − reserved`; `TerminalFrame.sessionSize`,
    `sessionSizeNow`). deckhold's own resnap after a resize (`RESNAP_DELAY_MS`) is a snapshot, which starts with
    `?1049l ESC c CSI H CSI 2J CSI 3J` — so every attach and every resize ends with the filter seeing a RIS.
  - **The row** (`TerminalFrame.line`, pure): " Dozable  SESSION · PLACE  ● control ╱╱╱  Ctrl-] menu " — the panel's
    `paint`/`Depth`/palette (`strong` mark, `success` control, `warning` watching, `muted` hatch and hint), at most
    `cols − 1` columns (the last column is never written: no autowrap); as it narrows the oversize note goes, then the
    hatch, then the hint, then the left is cut with "…"; `Depth.none` is the same words with no escape.
  - **Themes (825)** — `ui.terminal_frame_theme` (`TerminalFrame.Theme`: plain, inverse, gradient, segments, badges,
    rule; env `DOZ_TERMINAL_FRAME_THEME`). `TerminalFrame.tokens` is the ONE layout (the pieces and the fallback
    order); each theme only paints it — plain and rule by piece, the bar themes cell by cell (`paintCells`: an SGR only
    where the look changes, a reset at the end). Rule has its own joints ("── ", " ─ ", the line as the fill), so it may
    step down one form sooner; the others are the plain row's characters exactly. `owners` gives the spaces between
    words to the word they pad (segments' blocks, badges). Palette: `NotRunningPanel`'s plus white; amber replaces blue
    watching or flashing; `.basic` draws the bar themes as inverse; `Depth.none` is always plain (`TerminalFrameTests`).
    The Ctrl-] panel's **t** opens the chooser (`MenuPanel.Model.chooser`): each theme's real row with this session's
    words as its sample; ↑/↓ choose, Enter saves as `doz config set` does (`DozableSettings.writing` — this Mac's
    doz.toml; an env override is said in the note) and sets this attach's `frameTheme` (the next repaint draws it), Esc
    goes back. The frame's own row is under the panel, so the samples are the preview.
  - **The neutral theme and two rows (840)** — owner: "a darker, neutral frame row (grays only with colour used
    purposefully)", "our info right-aligned", "a two-line frame (when there is room) with the top row a line / border".
    `neutral` is the DEFAULT (`ui.terminal_frame_theme`'s default and `TerminalFrame.theme(setting:)`'s fallback; a value
    a person set is in doz.toml uncommented, so an explicit `plain` stays plain). Variation A, "Graphite"
    (`TerminalFrame.Graphite`: every grey an exact xterm ramp step): a `#262626` bar whose words are right-aligned
    (`neutralCells` — the same words and the same drop order as `tokens`, only the room on the left), a `─` border line
    in `#444444` above it (`neutralBorder`). `TerminalFrame.reserved(theme:depth:rows:)` is the ONE rule for how many rows
    the frame keeps: 2 for neutral from `twoLineRows` (20), 1 from `minimumRows` (10), 0 below; colour off is plain, one
    row. `TerminalFrameFilter(rows:reserved:lines:)` keeps that many (`last` = `rows − reserved`; the region, the clamps
    and both rows drawn), `resized(rows:reserved:)` changes the count, `restore(rows:reserved:)` clears both;
    `sessionSize`/`oversize(…reserved:)` tell the session that much less. A theme picked in the chooser that changes the
    count runs `frameResized` and sends a RESIZE. A press on either frame row is Dozable's (`FrameMouse.handle`'s
    `firstFrameRow`). Colour only where it means something: amber (`#D98E1A`) for a watcher's ignored key (the flash)
    and for a bigger session's note, the border segment above those cells `#825510` (it follows `frameFlash`, so the
    same `flashSeconds`), red `#E03E5E` for a crash; 16 colours draw no bar (SGR 90 for the quiet parts, 33 the warning,
    31 the crash). **The bar reaches the last column** for every bar theme (inverse, gradient, neutral): after the row,
    `ESC[K` under the bar's background (never written into the column: no autowrap); the chooser's samples pass
    `fill: false` (inside the box an erase would take the border). **256 colours**: `NotRunningPanel.index256` maps a
    grey to the grey ramp (`232 + round((v − 8) / 10)`), the cube's own grey only when nearer (black 16, white 231);
    every other colour is the cube's as before. **The frame stays while the not-running panel shows**: the panel is laid
    out in `rows − reserved` (`panelRowsLocked`), and `drawPanel` draws the frame's rows after it inside the same
    synchronized update (`TerminalFrameFilter.drawRows`), saying `■ ended — exit N` (grey) or `■ crashed — exit N` (red)
    — `TerminalFrame.Ended`, from the notice's exit code; no hint, no note, no mouse mark. `dropPanel` gives the filter
    the program's words back before the snapshot. The chooser lists neutral first and shows three chips per theme
    (`TerminalFrame.chips`: in control, watching, a key ignored) and the legend line; none with colour off.
  - **The border row for every theme (843)** — owner: "make the 2nd (top) border row an option for all themes".
    `ui.terminal_frame_border` (on|off, default on, env `DOZ_TERMINAL_FRAME_BORDER`): `TerminalFrame.reserved(…border:)`
    gives EVERY theme two rows from `twoLineRows` when on, one when off (neutral included). `TerminalFrame.borderLine` draws
    it in the theme's own colours, quiet: neutral `#444444` (840); plain, badges, rule the frame blue darkened
    (`mix(frame, black, 0.4)`); inverse the bar's blue, gradient its shading column by column, segments its deep blue —
    amberDark while watching, like their bars. The warning's columns come from `tokens` (the layout every theme paints):
    lit `#825510` (P.warning over an amber bar). 16 colours: 34 (33 over an amber bar, 90 for neutral), the segment 33.
    The chooser's `b` toggles `menuBorder` (the samples get their border rows above them when the panel has the rows —
    `MenuPanel.layout` tries with them first); Enter writes both settings (`saveFrameTheme`), Esc forgets it.
  - **No flicker on a redraw (843)** — the owner saw `doz hold -- bash` "flicker wildly" (0.60.54). The frame's rows are
    written OVER the old ones and the line's rest erased after (`TerminalFrameFilter.row`: `CUP ESC[0m` line `ESC[0m ESC[K`,
    or nothing more after a bar's own fill) — never `ESC[2K` first, which blanks the row for a moment at every redraw
    (the rule 840 gave the panel's rows). And a SIGWINCH whose size did not change is ignored whole (`WinchSizes`): no
    frame redraw, no region reset, no panel clear (four whole-screen clears per signal while the panel shows) — some
    terminals signal on focus or layout changes.
  - **The mouse (825)** — `ui.terminal_frame_mouse` (on|off, default on, env `DOZ_TERMINAL_FRAME_MOUSE`). Pure parts in
    `MouseReports.swift` (`MouseReportTests`): `MouseScanner` finds reports in the keyboard's bytes — SGR (`ESC [ <
    b;x;y M|m`), X10 (`ESC [ M` + 3 bytes), UTF-8 (?1005, by the program's modes) and urxvt (?1015, only then: a key's
    CSI looks the same) — holding one cut by a read, but never a lone `ESC` or `ESC [` (an Esc key would wait: a report
    cut right there passes as it came); everything else passes byte for byte. `FrameMouse`: while the frame shows and
    the PROGRAM has tracking on (?1000/1002/1003 in `outerModes` — Dozable never turns it on for the program), a press
    on the terminal's last row is swallowed with every report after it until its release (a wheel has none), and a
    left press opens the menu; every other report is forwarded unchanged (the program's rows keep their coordinates).
    While the panel is open (`menuMouseForced`) Dozable sends `MouseModes.panelOn` (?1000h ?1006h) and every report is
    the panel's: a left press acts through `MenuPanel.click` on the layout's hit map (`MenuPanel.Layout.hits`: a
    session's row → switch; a key's name in the explained or wrapped keys → that key; y / n / esc in a question; a
    theme's row → save it), a press above the panel closes it, the wheel is ↑/↓. `MouseModes.restore(outerModes.dec)`
    puts the program's modes back exactly at every close (`closeMenu`, `eraseMenuForEnd`, `restoreTerminal`); the
    program's bytes are held while the panel shows, so its modes cannot change meanwhile. The indicator
    (`TerminalFrame.MouseState`): a space and "◉" (bright) or "○" (muted) at the row's right end — the same geometric
    family as the row's ● and ◌, one cell where those are — redrawn when the program turns tracking on or off
    (`emitSessionLocked`); in the fallback it goes last, before any word is cut; absent with the setting off.
    942: `↻` (`TerminalFrame.updateGlyph`, `Kind.update`, `NeutralKind.update`) just before it while `FrameWords.behind`
    — the session's holder (`SessionRow.holder.behind`, read with the frame's folder every 5 s and after every attach
    answer) or this attach (`AttachBehind.decide` against the `attached` answer's `daemonVersion`) is older than the
    running doz; never when ended. The group `[gap, ↻] + [gap, ◉/○]` is cut as ONE where the mouse mark is (`tokens`,
    `neutralCells`). Bold amber (`NotRunningPanel.warning`); black on an amber (watching) bar; 16 colours yellow (black,
    `Cell.basicBlack`, on yellow); the border row stays quiet. `TerminalFrame.hit` → `.update`: `framePress` opens the
    menu at the restart question (`openMenu(confirm: .restart)`) when the holder is behind, else the menu with its hint
    (`MenuPanel.behindLines`). With the frame off, one bottom-row notice per change (`AttachClient.noticeBehind`).
    `TerminalFrameUpdateMarkTests`, `MenuPanelOutdatedTests`; "A session on an older holder (942)" above.
  - **A session's reference: its folder, the copy and the click (855)** — owner: "info on title shows CWD and allows
    copy". `SessionReference` (DozableHost, pure, `SessionReferenceTests`) builds five kinds — `agent` (one paragraph
    another AI agent can act on: where, its folder, `doz sessions screen|send|wait` and `attach --watch`), `commands`,
    `attach`, `name` (`@mac/S`, `SANDBOX/S`), `folder` (absolute) — from an `Input` that holds ONLY the place, the
    session, the folder, the program's NAME (`NotRunning.programName`) and the fence: no field for argv, environment,
    secrets or links, so none can leak (`make test-cli-host` CR6 sweeps every kind, `--json` and the clipboard of a
    fenced session with `-e` and a launch secret). Names are shell-quoted only when needed; the command word is
    `CommandName.current`. Its users: `doz sessions ref` (`SessionRefCommand.swift`: read-only, `query` — in-process
    with no daemon, never starting one; missing → 2; an ended or gone session is fine) and the attach client.
    - **The folder in the frame**: after each attach answer (and every `frameFolderInterval`, 5 s, for `@mac`, off the
      keyboard's path — `fetchFrameReference`; and at each menu open) the client reads its session's row
      (`.sessions`, `autostart: false`) into `frameRef` — asking for that ONE row (`oneSessionRequest`: `session` set;
      the daemon dials that session's socket alone and answers its row alone — `MacSessions.rows(only:)`,
      `DeckholdSocket.list(only:)`; 885: every open terminal asked for the whole list every 5 s, most of the daemon's
      work; an older daemon ignores the field and sends every row, and the client always picks its row by name); `frameFolder` (with `~`) is a piece after the place in
      `TerminalFrame.tokens` and `neutralCells` (`Kind.folder`, `NeutralKind.folder`, the place's grey). Its forms
      (`folderForms`: as is, `…/parent/last`, `…/last`) come BEFORE every left without it, so it is the first piece to go
      and the drop order after it is the one before (`TerminalFrameTests.testTheFolderIsTheFirstPieceToGo`, 40–200 columns,
      every theme). A sandbox's folder is its folder on the Mac (`SandboxInfo.folder`).
    - **The live folder**: `SessionRow.cwd` (additive) — a RUNNING `@mac` session's program's folder when it differs from
      its record's `workdir` (both resolved), read by `MacSessions.processFolder` = `proc_pidinfo(PROC_PIDVNODEPATHINFO)`
      on the program's pid (deckhold's `pid=`): process information only, nothing run, nothing in the folder opened.
      `liveFolder(pid:started:reader:)` is the seam (`SessionReferenceTests.testTheLiveFolderComesFromThePidReader`). A
      sandbox's session keeps `/workspace` (deckhold reports no folder).
    - **Ctrl-] y** (`MenuPanel.Model.copy`/`copies`, `Action.copies|chooseCopy|copyOut|closeCopies`): a view like the
      theme chooser — one row per kind, its text cut to the row (a line break as " · "); 1–5 or Enter copies, a click on
      a row copies (the layout's hits), Esc goes back. A copy closes the panel and says "copied — for an agent" as the
      frame's toast (`showNotice` → `showToast`; the bottom row without a frame). A watcher may copy.
    - **The click (`TerminalFrame.hit`)**: `FrameMouse` hands a left press on the frame's rows on as `.press(MouseReport)`
      (it used to be `openMenu`); `framePress` asks `hit(…, col:)` — the neutral cells' kinds, or the summed token widths
      for the other themes (the name is the first `session.count` characters of the `.who` token) — on the INFO row only
      (the border row has no name): `.name`/`.folder` with Shift (+4) or Option/meta (+8) copies `agent`/`folder` at once;
      without, the panel opens in the copy view (the folder's row chosen for the folder); anything else opens the menu as
      before. While a toast shows, a click opens the menu (the toast covers the row's right end). Shift-click skips mouse
      reporting in xterm, kitty, Ghostty, Alacritty and WezTerm, and iTerm2 and Terminal.app keep Option-click — so the
      plain click (and Ctrl-] y, the only way when the program's mouse is off) is the dependable path. Dozable still never
      turns tracking on for the program.
    - **`CopyOut`** (DozableCLI, `SessionReferenceTests`): this Mac's own terminal → `MacPasteboard.write` (pbcopy by argv;
      a guarded run only ever its `DOZ_TEST_PASTEBOARD` file — without it, refused); over ssh (`SSH_CONNECTION`/`SSH_TTY`)
      or inside a doz session (`DOZ_TTY`) → OSC 52 (`ESC]52;c;BASE64 BEL`) to the terminal: the attach client's stdout
      (under `outputLock`), the command's `/dev/tty`, `$DOZ_TTY` or a tty stderr/stdout — over ssh it reaches the
      person's own terminal (pbcopy would fill the remote Mac's), inside a session the daemon's bridge takes it with its
      notice and clipboard setting. OSC 52 is never confirmed: "sent to your terminal's clipboard (if it allows it)". No
      terminal: refused, nonzero, the text printed. `make test-cli-host` CR1–CR6 (`make test-cli-ref` alone).
  - **Keeping the program out — `TerminalFrameFilter`** (DozableTUI, pure, `TerminalFrameTests`): a parser over the
    program's bytes (after `TitleFilter`, before `TerminalModes`), holding a cut CSI/ESC sequence to the next read
    (OSC/DCS/APC strings stream through; an ESC inside one ends it), so its output never depends on the cuts. It
    rewrites only: DECSTBM (`CSI t;b r` → bottom clamped to `rows − 1`, missing/0 = `rows − 1`; bare `CSI r` → `CSI
    1;rows−1 r`), CUP/HVP/VPA rows past `rows − 1` outside DECOM (a watcher's larger session never writes the row);
    and it ADDS the region after RIS, DECALN and DECSTR (which reset the terminal's margins). Everything else passes byte
    for byte. What wipes the row — ED 0/2/3 (and DECSED), RIS, DECALN, `?1049`/`?1047`/`?47` either way, a resize, a
    change of the row's words — marks it dirty.
  - **Redrawing without breaking the program** (the choice, and why). Every ED (0/1/2/3 and DECSED — ED is not bounded
    by the scroll region: zsh's prompt sends `CSI J`, `clear` `CSI 2J`…, and the row was wiped and never drawn until the
    peer's pty run found it) marks the row dirty, as do RIS, DECALN, an alternate-screen switch, a resize and a change of
    the row's words. A dirty row is drawn ONCE at the END of the bytes fed (never inside a sequence or a UTF-8
    character cut by the read), and the client coalesces to at most one draw per 50 ms (`feed(_:draw:)` with `draw:
    false` inside the window, `scheduleFrameFlushLocked` → `flush()` after it). Getting back to the program's cursor:
    1. **known** — right after an absolute placement (CUP/HVP, DECSTBM — it homes —, RIS, DECALN, DECOM, a DECRC of a
       known DECSC, leaving 1049 to a known save) with nothing since that moves it: (DECOM off) (IRM off) (SI)
       (`ESC ( B`) `CSI rows;1 H CSI 2K CSI 0m` LINE `CSI 0m` (G0, SO, IRM, DECOM back) `CSI row;col H`, then the
       program's SGR replayed (every SGR since the last reset, capped at 32; DECSC/DECRC, SCOSC/SCORC and 1049 save and
       restore it) — rather than XTPUSHSGR/XTPOPSGR, which Terminal.app and others ignore;
    2. **not known, the saved-cursor slot free** — the program has no DECSC/SCOSC/`?1049h` waiting for its restore
       (`programSaved`, cleared by its DECRC/SCORC/`?1049l`, RIS, DECSTR): `ESC 7` … `ESC 8` around the draw. DECRC
       puts back the position, SGR, DECOM and the character sets exactly (IRM is not saved: put back by hand). This is
       the shell's case (a prompt's `CSI J` after relative moves);
    3. **not known, the slot the program's** (`needsCursor`) — the client asks the terminal: DSR 6 (`CSI 6n`) 100 ms
       later, HOLDING the program's bytes (`heldOutput`) until the answer so it stays true, then
       `draw(atReportedRow:col:)` (origin-relative in DECOM). The answer is taken out of the keyboard
       (`CursorReplyTaker`, only `CSI r;c R`, only while a question is out — the program's answers are read and passed
       on, to keep the order —, a lone ESC never held) in order with the program's own `CSI 6n` (the filter counts them:
       a terminal answers in order). No answer in 500 ms: `saveRestoreFallback` — from then on case 2 even with the slot
       in use (a drawn row beats a perfect saved cursor) — and the row is drawn at once.
    Never a timer redraw — with ONE bounded exception (859): the attention blink, below. EL is not a trigger: the cursor cannot be on the frame's row — every absolute address is
    clamped and every relative move stops at the region's margin.
  - **Limits** (said in the investigation page): a program that restores ONE save twice, with a frame drawn (case 2) between its
    restores, gets the position the frame was drawn at the second time, not its own;
    `saveRestoreFallback` can do the same to a live save; ED 1 and 3 redraw though they rarely touch the row; a DECSTR
    with the cursor unknown is wrapped in DECSC/DECRC; DECSLRM, 8-bit C1 controls and a terminal that resets its region
    on resize without a SIGWINCH are not handled; `CSI 1;2 R` (Shift-F3 in xterm's legacy keys) typed while a question
    is out is read as the answer.
  - **The menu, notices and the panel**: a notice and the one-line Ctrl-] menu are drawn over the bottom row — the
    frame's — and the menu's panel ends on it; each is removed by a REPAINT, whose snapshot draws the frame again. The not-running panel takes the whole screen (its
    rows are the terminal's); while it shows the filter is bypassed and nothing redraws the frame; `dropPanel` clears
    both screens and the next snapshot's RIS brings the region and the frame back.
  - **Every way out** (`restoreTerminal`): after `TerminalModes.restoreSequence` (so the alternate screen is left
    first — the primary screen has its own copy of the row) `TerminalFrameFilter.restore`: `ESC 7 CSI r CSI rows;1 H
    CSI 2K ESC 8` — the whole screen back, the row cleared, the cursor where the program left it.
  - **Watching** (`HostRequest.watch`, additive): `doz attach --watch`, the menu's **w** / **c** (the same session
    reattached through `switchTarget`, the mode flipped first). ENFORCED BY THE DAEMON: `AttachState(request:)` makes a
    watcher's size 0×0 whatever it asked (its HELLO never sizes deckhold; it never claims `SessionSizeOwners`) and
    `AttachState.admit` drops its input, HELLO and RESIZE frames in the relay's `feed` — only a REPAINT passes
    (`TerminalFrameTests.testTheDaemonDropsAWatchersKeysAndSizes`); a watcher never opens a session (`openDefault`
    ignored). The client sends neither (keys are dropped before `typeOrKeep`); a key that is not the menu's and not a
    terminal's reply shows the read-only hint again, at most every 3 s (`watchHintInterval`): with the frame, in the
    frame's row in place of the mode for 3 s (`frameFlash`); without, `TerminalFrame.watchingLine` over the bottom row
    (the menu's style). Its panel offers no r/e/k/f. With the frame
    off the mode is said at attach (stderr, then the same line as a notice once the snapshot is drawn) and first in the
    menu's line. A watcher's resize sends no RESIZE, so no snapshot comes by itself: it asks for a REPAINT (with the
    frame). Its session's own size (`sessions` → `SessionRow.cols/rows`) larger than the room: "session C×R is
    bigger than this terminal (c×r)" FIRST in the row or the line, so a narrow terminal cuts the rest, never the size —
    never scaled.
- **A daemon of another build is said**: `noteHostBuild` — once per command, on stderr before the
  answer, never with `-q`, never on stdout; `rawCall` (every host request but ping/host-stop) and
  `doz attach` call it. `hostBuildNote` uses the web UI's `WebVersion.compare` (a newer daemon: upgrade
  this doz). `image ls` STATUS is always a word (W32; a template is `up to date`).
- **Folders of the share**: a FOLDER — /workspace itself (relative path "") or any
  child, the same mapping and Mac-side `realpath` — opens with `open -a Finder` (never as an app); a
  package folder (`URLResourceValues.isPackage`, or a never-list extension) is refused even then.
  `doz-open --reveal` (`doz-reveal;PATH`, `BridgeEvent.revealFile`) is `open -R` — nothing opens, so a
  file's type is not checked and a package may be revealed; never outside, never with `--app`. Seam
  lines `open-folder PATH` / `reveal PATH`. The facts block has ONE `{{mac.open}}` line for every open
  bridge (only what is on; empty → the bullet is dropped by `AgentPrompt.render`); the skill keeps
  `{{browser.description}}` and `{{files.description}}`.
- **Files of the share ride the SAME shim and marker** — never a second guest→host channel. The shim
  (`openShim`, stamp `doz:open-url-shim:vN` — bump it on ANY change, so a wake's `guestFixes` re-installs
  it) takes a file as well as a URL and sends `ESC]6340;doz-file;APP;/workspace/… BEL` (made absolute and
  resolved in the GUEST, only so the agent hears refusals at once — the notice goes to the person). The
  DAEMON decides in `WorkspaceFiles` and trusts nothing the guest said: lexical normalisation under
  /workspace → the Mac folder from the sandbox's SPEC (`shares`, never a guest path) → `realpath` ON THE
  MAC, inside the shared folder's own realpath → a regular file (a folder, so any bundle, never) → the
  document allow-list / never-list (`GuestCommand.openFileDocumentTypes` / `openFileNeverTypes`, shared
  with the shim) → no executable bit → the content (`O_NOFOLLOW` descriptor, same dev/ino as the lstat,
  no `com.apple.ResourceFork`, no Mach-O/ELF/`#!` in the first bytes). A named app must be in
  `bridges.open_apps` and the LISTED spelling reaches `open -a`. `sandbox.open_files` per sandbox; its own
  rate limit (`BridgeState.fileOpens`). Notices are one terminal row (the CLI cuts at the width): keep
  every refusal short, the key fact first. The notice names the default app through LaunchServices,
  read-only (`MacDefaultApp` — the audit allows CoreServices there and in `UICommand.swift` only).
  `make test-cli-openfiles`.
- **Tests never touch the Mac**: `DOZ_TEST_PASTEBOARD=<file>` replaces pbcopy; `DOZ_TEST_OPEN_URL=<file>`
  replaces `/usr/bin/open` and plays the browser's last step (GET the callback on the Mac's port); a
  file of the share is recorded there as `open-file APP|default MACPATH`. 646: `DOZ_TEST_EDITORS=<ids>` stands in for
  LaunchServices' answer of which known editors are installed (`EditorApps`).
  A fake OAuth server must READ before it answers (busybox `nc -e`), as a real one does.

## What the agent is doing (OSC 7501)

- **deckhold is the consumer of the program-status protocol** (OSC 7501 —
  https://www.superlogical.com/rex/docs/build/program-status). Claude Code (≥ 2.1.295) and pi (≥ 1.1.0) report
  ONLY after the terminal answers `ESC]7501;?ST`; deckhold reads every byte its program writes (attached or not), so
  `ps_scan` in `pump_master` answers the query at once — always (a viewer's own terminal may answer too: a program
  takes the first), at most 16 answers a second (an answer echoed back as output must not loop) — and keeps the
  records by the spec (a report REPLACES its record; clear by id and below, or all; RIS clears; ≤ 256, LRU; a
  malformed pair skipped, a report over a limit / bad base64 / control characters discarded whole). The bytes are
  NOT changed: the emulator and every viewer get them as written (`SessionBridgeScanner` does not own 7501 —
  `SessionStatusTests` cuts it at every offset; `SessionBridgeTests.testStatusReportsReachTheViewerAsWrittenAtEveryCut`),
  Antigravity's included: a terminal host shows them (a tab title). OSC 133 `A` deliberately does NOT end working/blocked: Claude
  Code writes it at its own turn start and reports only on change. Codex does not report (nothing shown).
  Grok Build ≥ 1.0.52 reports too (`app=grok-build`; its `ui.notifications.program_status = "auto"` default, nothing set):
  it sends the query only where it already asks the terminal for its version — deckhold's `TERM=xterm-256color` with no
  `TERM_PROGRAM` is such a terminal — and never inside tmux (it would need `program_status = "on"` and tmux's
  `allow-passthrough`, neither set). Inside tmux (3.8 too) NO agent's status is seen: tmux drops OSC 7501 and the
  agents send it plain (see tmux B3). Its `working` carries a msg ("Waiting for response…", "Service unavailable (502) |
  Retrying (n/15)"), its `done` "Turn complete in 4.0s."; `blocked` is `state=blocked:app=grok-build:kind=permission:msg=<the command>`
  (seen in its ask mode, `DOZ_GROK_PERMISSIONS=ask` + `--permission-mode default`, on a network command — a write to
  /tmp ran without asking). `probes/617-*/stageF/grok-status-run.sh` and `grok-blocked-run.sh` are the VM proofs.
- **What deckhold exposes is the ROOT record**: in `deckhold ls`'s INFO (`status=<canonical report body>\tstatus_age=S`,
  BEFORE the command — an older parser takes an unknown field for the command, which comes last) and as STATUS
  ('T') frames to a client that sent WATCH ('W'). Frame types are only ever appended (the header comment). 648: the
  WATCH answer announces GRID (`grid=1`), and the watcher is also the transport of `session-grids` (see "GRID only to
  a holder that ANNOUNCED it"). An
  older holder (a session started before an update keeps its binary) drops a WATCH client: the daemon's watcher then
  ends with no STATUS frame (`SessionConnection.sawStatus`) and that session is not asked again until the next run.
- **The daemon holds it in memory** (`HostCore+Status`): one watcher per session of a RUNNING sandbox
  (`Sandbox.watchStatus` — `deckhold pipe` + WATCH: not a viewer, no size), opened on open-session, on an attach,
  and for every live session when the sandbox comes to run (ONE `deckhold ls` per transition — never on a poll);
  the library detaches it with the viewers on sleep/stop. `ls` reads memory only (`sessionStatuses`,
  `agentStatus` = `SessionStatus.mostUrgent`: blocked > error > working > done > idle, `agentWorking` — the
  signal an idle sleep must respect). working/blocked end with the program; done/error survive it until the
  session is opened again or the sandbox stops. Each change is ONE `session-status` HostEvent (deduplicated:
  `sameReport`), sent only to an `events` stream that set `HostRequest.sessionStatus` (an older client cannot
  decode the kind). **The program's `msg`/`title` are untrusted guest text: never in daemon.log** (`logLine` is
  metadata only), capped in `WebAgentStatus`, textContent only on the page.
- **The page** (`components/agent-status.js`): chips on tabs, tiles and Home's card and rows (`data-agent-for`,
  painted in place after every overview), the sidebar's dot, and a page notice per transition to done / blocked /
  error (dropped when no longer true; 635.B2: never for the session being watched — its tab shown in a focused window —
  dropped once it is, and a done one goes by itself after 10 s). The UI's monitor pokes its poll on a `session-status` event; it is not an
  Activity line. `probes/612-*/browser-status.mjs` checks it in a real Chrome (scratch store and profile).

## What the agent needs from you (attention, 859)

- **The model** (`SessionAttention.swift`, pure — `SessionAttentionTests`): `Attention.of(status:now:lookedAt:watchedSince:running:)`
  → `working`, `waiting` (reason permission | question | auth), `your-turn` (`error: true` when it came from `error`:
  "stopped with an error"), `idle`, or nil (no record: Codex, a shell, an older holder — never guessed), with `since`
  and the moment it would change by itself. The probe's table (workspace `changes/859-*/859.02`): `blocked` permission
  or question waits 0.5 s after the report (`blockedDebounce`; inside it: `working`); `blocked:auth` waits 4 s and never
  within 5 s of the watcher's start (`authDebounce`, `authStartGrace` — agy reports a sign-in at every start for up to
  2.6 s; inside: `idle`); `done`/`error` are your turn unless `lookedAt ≥ updatedAt`; `idle`, and a program that ended,
  are idle (Esc after a block reports `idle`: never your turn). The kind is `kind=`, never the msg's words.
- **The daemon settles it** (`HostCore+Attention`), so every client agrees: the value lives ON the status record
  (`statuses[…].attention`, stamped wherever a status is read or sent — `statusFields`, `withStatuses`, the `@mac` rows,
  the event); `sameReport` ignores it; the program never sets it. `setStatus` settles it; ONE timer per session
  (`attentionTimers`) fires when a debounce runs out; a change of value (a debounce, a look, the program ending —
  `programEnded`) sends one more `session-status` event with the same report (`refreshAttention`; an older client only
  refreshes its poll). `statusWatchedSince` is set when a watcher opens (the auth grace).
- **"Looked"** (`lookedAt`, memory only — a daemon restart may bring back a soft "your turn"): an attach, controller or
  watcher (`attachLooked`, unless `HostRequest.countsAsLook == false` — a web pane attaches in the background), a
  person's key in `feed` (input that is not `TerminalReplies.only`, or a focus-in `CSI I`: `TerminalReplies.hasFocusIn`;
  at most once a second per `AttachState.lookDue`), and the dashboard's `session-looked` (`POST /api/v1/looked`, its tab
  shown in a focused window). `doz sessions send` never counts: an agent typing is not you looking.
- **Privacy, in ONE place** (`SessionStatus.init(session:_:now:)`, which both paths use): a `done` msg is dropped for
  every app (agy's is its whole answer); for an app whose adapter says so (`VendorAgent.statusTextPrivate` — agy: its
  `working` msg and title are its model's words) the msg and title go too, except while blocked or in error (Claude's
  question is what you answer). `WebAgentStatus` drops the msg again unless blocked/error. So a done msg is never in
  `--json`, daemon.log (it never was: `logLine`), a projection, a notice or the page (`make test-cli-host` AT8,
  `make dashboard-walk` attention 6).
- **The CLI**: ATTENTION after AGENT in `doz sessions`, `sessions NAME` and `sessions @mac` (`AttentionColumn`; AGENT
  unchanged, so a script matching "done" still works); `doz sessions status @mac S` → `attention: waiting on you
  (question) for 2m` (`AgentStatusRules.attentionLine`); `doz sessions wait --until waiting|your-turn` polls the
  settled value (`HostCore.attentionWait`), mixed freely with the program's states. `attention` (read op) is every
  place's `AttentionSummary` (waiting longest first, your-turn sessions).
- **The push to a terminal**: `HostRequest.attention` → the relay writes `ClientWire.attentionNotice` (`AttentionNotice`:
  `here`, `others`, `firstOther` — kinds and dates, never text) at attach and on each change it sees on the hub
  (`startAttentionPush`, cancelled with the `AttachState`). Only a client that asks gets it (as `stay`).
- **The frame** (`FrameWords`: session, place, attention, others, lit — one struct so a feature adds a field, not a
  parameter; the old `session:place:` signatures stay as wrappers): "◆ waiting on you" (amber, bold), "◇ your turn"
  (`Graphite.turn` #8DBA86), "◇ stopped with an error" (red) after the place, then "+N waiting" (amber); working and
  idle add nothing; ended says neither. Drop order: "Dozable", then (872) the other session's name — `FrameWords.othersForms`: "NAME waiting" / "+N waiting: NAME" from the notice's `firstOther`, its place dropped when it is the frame's, every form carrying it tried first (`TerminalFrame.expandOthers`) —, then "+N waiting", then the hint, then the mouse mark;
  the attention word only with the cut. **The blink** (`AttentionBlink`, pure; owner: "the message itself should
  flash"): the cells of "◆ waiting on you" swap lit (amber — the block on a bar theme) and off (the bar's plain look)
  every 0.5 s for 10 s from `since`, then stay lit; a late attach is lit and steady; `ui.motion reduced` lit at once.
  The session's name never changes. **The working spinner** (owner: "a grid of dots animating in a circle"):
  `FrameAttention.working` is "⠋ working" in `Graphite.working` (#7EA7E8, never amber, no block on a bar), the first of
  the new pieces to drop (before "+N waiting"). `AttachClient.startSpinner`: while the session is working and the frame
  shows, one step every `Spinner.step` (0.25 s) redraws ONLY the glyph's cell — `Spinner.cell(in:)` finds its column and
  its SGR in the painted row, `TerminalFrameFilter.patch(col:cell:)` writes it with the cursor and state put back (nil
  unless `drawsWithoutAsking` and the frame is not dirty: a skipped step, never a DSR, never the program's output held);
  skipped while the menu, the panel or a toast shows; the chain ends when working ends, the frame goes (it starts again
  when the frame comes back) or the terminal is put back. `ui.motion reduced`: a still "⠿ working"; colour off: the word
  alone. Measured (`make test-cli-host` AT11): a few hundred bytes a second to the terminal, none to the program. Style ONLY (`FrameWords.lit`, `neutralStyle(.waiting, lit:)`, the bar themes'
  attention cells): the characters and kinds are unchanged, so a hit test still finds the name and the folder. The
  Ctrl-] theme chooser's samples are still and show it lit. The ONE timer redraw: `AttachClient.scheduleBlink`, a generation chain like the flash,
  that draws a step only when `TerminalFrameFilter.drawsWithoutAsking` (between sequences, the cursor known or the save
  slot free) and nothing is over the row (menu, panel, toast, a held DSR) — a skipped step never asks the terminal (no
  DSR) and never holds the program's output; after the window the word is lit for the next redraw anyway. A guarded
  test run may shorten it (`DOZ_TEST_ATTENTION_BLINK_SECONDS`).
- **The terminal app** (`AttentionSignals`, pure): on entering waiting, once — the title's "● waiting · " (`ui.attention_title`,
  on; only while `ui.terminal_title` sets the title), one BEL (`ui.attention_bell`, off), OSC 9 "S on PLACE is waiting
  on you" and on iTerm2 (`TERM_PROGRAM`) `OSC 1337;RequestAttention=yes` (`ui.attention_notify`, off). Words only.
- **The Ctrl-] panel**: each session row says its attention word (`MenuPanel.Entry.word`) in its colour.
- **Tests**: `SessionAttentionTests` (every row, the daemon's timer and look, the notice, privacy, `AttentionSettingsTests`),
  `TerminalFrameTests` (`TerminalFrameAttentionTests.swift`: every theme, lit/unlit, the drop order 40–200, colour off,
  the blink, `drawsWithoutAsking`, the signals, the panel row), `WebAttentionTests`, `make test-cli-host` AT1–AT9 (alone:
  `make test-cli-attention`), `make dashboard-walk` attention 1–7.
- **Later**: the menu bar app's dot while `attention.waiting` is not empty (it polls `doz sessions --json`).

## Discarding a session's conversations

`doz sessions @mac --forget S --discard-transcripts` (`session-forget` + `discardTranscripts`, `TranscriptDiscard`): allowed for
a loose ended session or a finished workspace's (no run open — it starts fresh on wake), and only where a closed run's
verified archive names the session's files. Each file — Dozable's kept copy, a carried copy (by the record's `carried`
`name:sha256`, equal to the archive's), an unfenced session's `<projects>/<slug>/<id>.jsonl` — is opened through its folder
(`O_NOFOLLOW_ANY`), `fstat`ed, hashed through the descriptor and unlinked only when the sha256 is the archive's
`sourceSHA256` and its dev/inode are unchanged; anything else is kept, with why. Never a folder, a listing or another file.
`TranscriptDiscardTests`.

## A space agent's kept memory

A private fenced agent folder is cleared at every open but its transcripts, so Claude Code's memory
(`projects/<folder>/memory/`) does not survive by itself. For an agent a space file persists (`persist: {x: {agent: A}}`,
fenced), `doz workspace down` captures it into `<store>/workspaces/W/memory/A/` (`SpaceMemory.capture`), and
`MacAgentConfig.prepare` seeds it back after the clearing — only when `SpaceMemory.seedFolder` finds a live worker of that
workspace whose session this is and whose space keeps its memory as fenced. Never into `~/.claude` or a shared folder; a
non-persisted agent starts with none (`SpaceMemoryTests`). The conversation itself continues as a wake's does.

## Services (791e)

`doz service` (`ServiceCommands.swift`) → `service-add|ls|start|stop|pause|rm` (`HostCore+Services.swift`) on
`<store>/services/services.json` (`Services.swift`: `ServiceRecord`, `ServiceStore`, `ServicePolicy`, `PortHolder`,
`HealthProbe`; 0600 in a 0700 folder, fields only added). A service is a session on this Mac named `svc-NAME`, opened
through `macOpen` (Fenced: `MacFenceRequest` with its port as a `localPorts` entry and its `--secret-file`s readable;
No fence only with `confirmed`), and KEPT with `MacKeep.restart = always`. Rules:

- **Its restarts come back to its record.** `keeperRestartLoose` asks `serviceLaunch` for a service's session, which
  reads its `--env-file`s again: the session record never holds a value (`environmentKeys` names only). The same holds
  for the login start and the resume after a hand-over, which go through the same function.
- **A person's stop is never a crash** (`stoppedByYou`, then `macEnd`, which marks `endedByYou` before the program
  ends). A deploy window (`pausedUntil`) sets the keeper `waiting = paused`: a death in it is not handled; at its end the
  service tick clears it and starts the service when it is not running.
- **Health** on the services' own tick (`runServices`, 15 s; `DOZ_TEST_SERVICE_TICK` in a guarded run): three failures
  in a row SIGTERM the program, and the keeper's exit, backoff and cap follow.
- **Ports.** Refused at add when another service holds one (named) or another program listens there (`lsof`, read
  only, names it). A workspace's fenced and VM agents get its services' ports in their host-port list
  (`workspaceServicePorts`) at their next start. `HostRoute` still refuses Dozable's own ports.
- **792 (SV-F1–F4).** `ServicePolicy.resolveProgram`: a relative argv[0] with a slash is resolved against the start
  folder (never out of it; must be executable), a bare name is PATH's. `--cwd` → `ServicePolicy.startFolder` (inside
  `folder`, no link out) → `ServiceRecord.cwd`: the session's workdir is the start folder, and Fenced `folder` is added
  to the fence's `read` (never `write`: the git protections are the workdir's). A failed first start (thrown, or
  `macExitedAtOnce`) removes what the add made (`serviceRemove`) and says "was not added". `PortHolder.holder` asks
  only lsof's LISTEN sockets and whether 127.0.0.1 accepts — never a plain bind, which TIME_WAIT refuses. `doz service
  logs` reads `session-live` of `svc-NAME` (in-process when no daemon), `--follow` polls each second and prints
  `ServicePolicy.newLines`; the keeper's last line is `ServicePolicy.usefulLastLine` (a trailing runtime banner skipped).
- **Managed elsewhere** (`launchd`): only looked at (`Launchctl.forLooking().printJob`); start, stop and pause refuse it.
- **The tailnet** (`tailnet`): `tailscale serve --bg --yes --https=N http://127.0.0.1:PORT` on Dozable's own node at
  start, `serve --https=N off` at rm (`TailscalePublish.serveServiceArguments` / `serveOffArguments`, the guarded seam
  `DOZ_TEST_BREW_PREFIX`).
- **Lifecycle.** A workspace's finish removes its services that `lives: run` (a space file's); its delete removes all
  of them; a stop or a sleep leaves them running (`servicesAfterLifecycle`).
- **The dashboard**: `WorkspaceDetail.services`; Home's Services table (`components/ws-services.js`); `service-start`,
  `-stop`, `-pause` are each exactly that HostOp, this Mac's own browser only (`WebAction.isService`).

Tests: `ServicePolicyTests`, `make test-cli-host` S1–S13 (`CLI_HOST_ONLY=services` runs them alone),
`WorkspaceLifecycleHostTests.testHomeAndAnAgentsOwnFoldersAreInItsFence`, `.testAnOwnedServiceIsPlanned`.

## Schedules (791f)

`doz schedule` (`ScheduleCommands.swift`) → `schedule-add|ls|edit|pause|resume|rm|run-now` (`HostCore+Schedules.swift`) on
`<store>/schedules/schedules.json` (`Schedules.swift`: `ScheduleRecord`, `ScheduleStore`, `SchedulePolicy`; 0600 in a
0700 folder, fields only added). A schedule is the workspace's (`--in W`, `--to` one of its agents) or this Mac's
(`--mac`, `--to` a session on this Mac) — never a session's: every daemon of the store reads the file, so it outlives the
agent's restart, the session that added it, the login hand-over and an upgrade, and nothing expires it. Rules:

- **One tick** (`runSchedules`, 15 s; `DOZ_TEST_SCHEDULE_TICK` in a guarded run, which also lets `--every` be seconds).
  `SchedulePolicy.step` decides, pure: the agent is looked at only when a send is to be made (`wantsLook`), then the
  daemon types. It never wakes a sandbox, starts an agent or types anything but the schedule's own prompt.
- **Idle is 790c's screen rule** (`scheduleJudge`): a Claude Code screen is idle only with an empty prompt box, no
  spinner and no question (`ClaudeScreenSignals`), whatever its status says; another program by its OSC 7501 status and
  nothing unsent on its cursor's line. Typed as `doz sessions send` does (`SessionInput.pieces`: the text, a bracketed
  paste when it has several lines, then Enter on its own write).
- **Collapsed, never a queue.** A send due while the agent is not idle waits (`waitingSince`). At the next due time,
  if it still waits, it is recorded `skipped-busy` and the new one waits instead (`waitingSkipped` counts them); when
  the agent goes idle the one waiting is typed once — `collapsed` when it replaced others, else `delivered` (late, said).
- **Quiet hours** in the schedule's zone (`zone`, nil: this Mac's at the time): a due send in them is `skipped-quiet`,
  and so is one still waiting when they begin. `run-now` (a person's) is not held by them, nor by a pause; the screen
  rule still holds it.
- **Daylight saving.** `every` is elapsed time from `anchor`. `at` is wall-clock in the zone: `:MM` once per real hour
  (the repeated hour of a fall-back is an hour of elapsed time, so not a doubled run), `HH:MM` once a day — a time the
  clock skips runs just after the gap (`nextTimePreservingSmallerComponents`), one it repeats only on its first pass
  (`repeated`). A time missed while the daemon was away is sent once, never once per missed time.
- **Down is skipped and said, never queued** (`agent-down`: the agent stopped, ended, its workspace gone, its sandbox not
  running): each in the daemon's log and its workspace's log (`schedule-<outcome>`); the first of a stretch in this Mac's
  Needs you (`schedule.skipped`, held while `downSaid`; a workspace's: its room's health feed). The next delivery clears it.
- **The prompt** is its text or a `--prompt-file` read at each send (absolute, a regular file of yours, ≤ 64 KiB, never in
  the store, `~/.claude` or `~/Library`; unreadable: `prompt-missing`) — so an edit is used next, nothing restarted. A space
  file's `prompt_file:` is read by the CLI (`SpaceResolver.absoluteRefs`) and arrives as `prompt:` — the daemon opens no
  file a space file names; one the CLI could not read is refused by the plan. `up` adds or changes the schedule
  (`scheduleUpsert`); a finish removes those that `lives: run`, a delete all of them (`schedulesAfterLifecycle`).
- **The dashboard**: `WorkspaceDetail.schedules`; Home's Schedules table (`components/ws-schedules.js`, the next time shown
  in the schedule's zone); `schedule-pause`, `-resume`, `-run-now` are each exactly that HostOp with its name, this Mac's own
  browser only (`WebAction.isSchedule`).
- **`--quiet-hours`**, not `--quiet`: `-q/--quiet` is every command's "print no progress". The space file's key is `quiet:`.

Tests: `ScheduleTests` (an injected clock: both of Sydney's changes, quiet hours across midnight, collapse, down, eight
days), `ScheduleHostTests` (in process with a fake port: a prompt file edited, a new daemon, a pause, a delete),
`Space32Tests` (the plan's step, a prompt file refused), `WebActionTests.testTheScheduleActions`, `make test-cli-host`
SC1–SC8 with a fake claude (`CLI_HOST_ONLY=schedules` runs them alone).
