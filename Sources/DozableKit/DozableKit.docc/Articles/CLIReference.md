# CLI reference

Every `doz` command, by task. New to it? <doc:DozableWalkthrough> is a first run, end to end.

## Overview

`doz` runs Linux sandboxes on your Mac that pause in a millisecond, hibernate to disk and wake
in about a third of a second, with the programs inside them still running where they were. It is
the command-line face of `DozableKit`.

```bash
brew install dozable/tap/doz   # the prebuilt, signed release: seconds, no compiler (Apple silicon, macOS 26+)
doz onboard                       # once: checks, the base (in the background), keys, settings, a first sandbox
```

A VM can only be booted by a binary signed with Apple's virtualization entitlement; the release
carries it. An unsigned build runs every command but cannot boot anything, and `doz doctor` says
so. `brew upgrade doz` installs a new release (safe with a daemon running — see *The daemon*);
`brew uninstall doz` removes it.

**From source (contributors):** in a clone of this repository, `make install-cli` (release, signed, into
`~/.local`), `make cli` (a signed debug build at `.build/debug/doz`), and `make release
VERSION=X.Y.Z` — the Homebrew artefact, `dist/doz-X.Y.Z-macos-arm64.tar.gz` and its SHA-256, signed
with a Developer ID and notarised when `Makefile.config` configures one (`SIGN_IDENTITY`,
`NOTARY_PROFILE`), ad hoc otherwise; `DRY_RUN=1` prints its commands. A bare command-line tool
cannot be stapled: Gatekeeper checks a notarised `doz` online the first time it runs.

> This article's command list is checked against the CLI's real subcommand tree by
> `Scripts/docs-drift-check.sh` (`make docs-drift-check`) — see that script for how.

### Setting up: onboard, init, uninstall

```bash
doz onboard [--base ID | --no-base] [--key PROVIDER [--key-name NAME] [--plan PLAN] [--secret-stdin] [--force]]
            [--first AGENT|none] [--claude-account mac|none|later] [--openai-account mac|chatgpt|openai-key|later] [--yes]
            [--github off|read|push] [--github-source gh|key] [--github-key-stdin] [--ssh-agent on|off]
            [--ignore-mode lock|hide]   # the Folder rules step: the default folder.ignore_mode
            [--usage-stats on|off]      # the Usage statistics step (official builds): off writes the setting
doz onboard --status        # the onboarding record and the base; follows a preparation that runs
doz onboard --cancel        # cancel what is being prepared (the base)
doz init [DIR] [--name N] [--image I] [--cpus N] [--memory M] [--network …] [--permissions W] [--account A]
         [--github off|read|push] [--ssh-agent on|off] [--ignore-mode lock|hide] [--clipboard …] [--browser-bridge …]
         [--open-files …] [--[no-]tmux] [--[no-]agent-sudo] [--yes] [--force]   # 599f: on a terminal, the wizard's 10 steps
doz up                      # in a folder with doz_project.yaml (or .yml): that project's sandbox
doz uninstall [--keep-store] [--keep-config] [--yes]
doz inventory               # everything Dozable keeps on this Mac: where and how big (changes nothing)
doz nuke [--dry-run] [--yes]   # back to a fresh install, doz stays installed: lists each item and its size, asks once
```

- **`onboard`** sets up this Mac, once, in this order: the doctor's **checks** (a *required* one that fails —
  not Apple silicon, macOS too old, no virtualization, the entitlement, the store not on APFS, too little disk for
  the base — stops it; the rest only warn); the **base image** (`Use Node.js …? [Y/n/other]`, `--base`, `--no-base`):
  the store's ONE base (`defaults.base`) every quick-made tool is added to, prepared **in the daemon** from that
  moment (the kernel, the guest init disk, the base image pulled, its disk flattened) while the questions go on —
  a tool's bake started meanwhile **waits** for it, one download; **models & keys**: the sign-ins found (Claude
  Code, Codex — read-only, never logged in for you) and a key of any published provider or gateway (anthropic,
  openai, xai, google, openrouter; `setup-token` for a Claude subscription; `chatgpt` for Codex in an official
  build) **pasted at a hidden prompt** and stored exactly as `doz account add` stores it — off a terminal only with
  `--key … --secret-stdin`, otherwise the command is shown; an Anthropic key becomes the default only when Claude
  Code is not signed in here; **Access** (see [Access](#Access) below): **GitHub as you** (off, read-only or read
  and push; the token from this Mac's gh login or a key you give — `--github`, `--github-source`,
  `--github-key-stdin`) and **SSH agent forwarding** (`--ssh-agent`), each confirmed, and one that cannot be is
  **skipped with its reason** — the choice kept, not confirmed — so the onboarding never blocks; written as the
  defaults for new sandboxes only when chosen; **folder rules**; the settings file and your prompt template
  (each written **only when missing**; the base, Access and rules answers set in it); in an official build **Usage
  statistics** (what is sent, `doz telemetry show`, the privacy policy, then *Send anonymous usage statistics?
  [Y/n]* — Enter keeps them on and writes nothing; no sets `telemetry.send_anonymous_usage_stats = false`;
  `DO_NOT_TRACK` or the variable deciding is said, not asked; `--usage-stats on|off` answers it) and the optional
  **Stay in touch**; last the **first sandbox** (`[claude/pi/opencode/no]`, its name and folder; `--first`): made
  the quick way, as `doz try` makes one — the store's base, Locked, a new empty folder named after it unless you
  give one — its `doz new` command shown, started and attached once the base is ready. Waiting for the base,
  Ctrl-C detaches (it goes on; `--status` follows it again, `--cancel` stops it). On a terminal it asks, the
  recommended answer pre-selected (Enter keeps it); `--yes`, `--json` or no terminal ask nothing — the Node.js base,
  no key, no sandbox. Re-running is safe: it prepares only what is missing. The store records it, with its base, in
  `<store>/onboarded.json`.
- **`init`** makes a folder a project: it writes **`doz_project.yaml`** (onboarding this Mac
  first if it never was). **`up` with no name**, in that folder, creates, starts or wakes exactly
  that sandbox, with the folder at `/workspace`, starts its `sessions` and attaches to the first.
  The file is YAML with a closed set of keys — `version`, `name`, `image`, `cpus`, `memory`,
  `network`, `account`, `model_source`, `model`, `sessions`, `agent_prompt`, `agent_prompt_mode`, `agent_sudo`, `clipboard`, `browser_bridge`, `tmux`; an unknown key or a bad
  value is an error naming its line.

  ```yaml
  version: 1
  name: webapp
  image: claude-code
  memory: 4G
  sessions:
    - claude
    - name: server
      command: npm run dev
  agent_prompt: |
    The tests run with `make test`; never push to main.
  ```
- **`uninstall`** lists exactly what it removes — the store (every sandbox and image), the
  settings directory, and the installed `doz` (`<prefix>/libexec/doz/` and the `<prefix>/bin/doz`
  link) — and asks once (no terminal and no `--yes`: it refuses). It never touches the keychain
  (it names the items `doz account add` made, and how to remove them) or Claude Code's own files.

### The lifecycle

See <doc:Concepts> for what each word means.

| command | does | typical time | RAM | programs |
|---|---|---|---|---|
| `start NAME` (`cold-boot`) | boots; wakes it if asleep, resumes it if paused | ~0.4 s | allocated as used | start fresh |
| `pause NAME` (`suspend`) · `resume NAME` | stops the guest CPU | ~1 ms | kept | frozen, then continue |
| `sleep NAME` · `wake NAME` | pause + snapshot to disk; survives the daemon crashing | ~0.3 s | kept | continue |
| `hibernate NAME` · `wake NAME` | snapshot, then the VM stops | ~0.35 s / ~0.3 s | **returned** | continue: same PIDs, same screens |
| `shutdown NAME` | a cold stop; the disk is kept | | returned | end |
| `down NAME [--sleep \| --shutdown [-y]]` | the opposite of `up`: hibernate (the default), sleep, or shut down (asked as `shutdown` is) — the same requests and output as those verbs | as those | as those | as those |
| `reset NAME` | shut down and go back to a fresh copy of the image (restore points and the agent's state disk stay) | | | end |
| `rm NAME` | remove the sandbox and everything it has on disk | | | end |
| `rename NAME NEW` | give a shut-down sandbox another name: the same disks, restore points, folder, account, network and settings | instant | | — |

`shutdown`, `reset` and `rm` ask first; `--yes` skips the question; with no terminal and no
`--yes` they refuse (exit 5). `rename` asks nothing (nothing is lost); it needs the sandbox shut down (or failed) —
`doz shutdown NAME` first (exit 3 otherwise) — and refuses a name that is taken (exit 4) or not 1–40 of a-z 0-9 -
(exit 64). Its folder on the Mac keeps its own name. A program started less than 3 s before hibernating gets the rest of
those 3 s first (Claude Code's first network calls, for example, can otherwise fail on wake).

### Creating and entering sandboxes

```bash
doz new [--image I] [--name N] [--isolated] [-d]     # 599c: every default — created, started, attached
doz create NAME --image lab|claude-code|pi|<base>-<agent>|<template> \
    [--cpus 2] [--memory 2G] [--folder ~/code/proj | --isolated] \
    [--network agent|bake|locked|open|nat|none] [--subnet CIDR]
doz create NAME --agent claude-code|pi|codex|none --base node|python|go|rust|java|ruby|dotnet|debian|ubuntu|alpine
doz create NAME --agent claude-code --dockerfile ./Dockerfile      # 596: your own base (shared folder = its folder)

doz up NAME [same options] [--session S] [-d] [-- CMD …]
```

- **599c: `doz new` — the quickest way in.** The image is `defaults.image`; the name is the image's
  (`claude-sandbox`, then `-2`, `-3`, … when a sandbox has it or its folder under the projects folder
  is not empty); its folder is `<defaults.projects_dir>/<name>`, made now; the default account and
  permissions. It prints what it chose (`claude-sandbox-2 · claude-code · ~/doz-workspaces/claude-sandbox-2`),
  starts it and attaches. `--image`, `--name`, `--isolated` and `-d` change just that one thing;
  `--json` answers `{name, image, folder, phase, session, milliseconds}` without attaching. The
  prerequisites are `doz create`'s (pi's API-key account, an out-of-date image) — asked on a terminal.
  The web UI's **Quick add** is the same.
- **596: two choices — the agent and the base.** `--agent` (Claude Code, pi, or none: a shell only)
  and `--base` (a recommended base: `doz base ls`) name the image `<base>-<agent>`
  (`python-claude-code`, `go-pi`; `debian` for no agent). The three old names stay:
  `claude-code` = Node · Claude Code, `pi` = Node · pi, `lab` = Alpine · none — `--image claude-code`
  is the shorthand for `--agent claude-code --base node`. The image is the base + the developer
  baseline (apt or apk) + the agent: Claude Code on a base without Node is its standalone native
  build (downloads.claude.ai, `latest` resolved at preparation, sha256-checked — no Node added for
  it); pi gets Node under `/opt/node` (Node's official tarball, checksum-verified; Alpine's own
  `nodejs`), on pi's PATH only. A base's language registries join the sandbox's policy (Go's module
  proxy, crates.io, Maven Central, RubyGems, NuGet). Each base's tag is resolved to a digest when an
  image is prepared (hourly after; the catalogue's pin offline) and `image ls` says when the tag has
  moved on — never rebuilt by itself.
- **`--dockerfile PATH`**: your Dockerfile is the base, built with Apple's `container build`
  (installed on demand — `doz builder`), and Dozable still adds the baseline and the agent (you need
  not install Claude Code in it). Its folder is the build context and, unless `--folder` says
  otherwise, the shared folder. **The build runs in Apple's builder, OUTSIDE Dozable's network policy:**
  its `RUN` steps reach the internet directly. Every preparation builds it again (Apple's cache
  makes an unchanged one take seconds) and re-bakes only when the built image's layers changed; a
  sandbox says "Dockerfile changed — rebuild available" and keeps its disk until `doz reset`.
- **`doz_project.yaml`** takes `agent:`, `base:` and `dockerfile:` (relative to the project folder)
  instead of `image:`.

```bash
doz base ls                    # the recommended bases: image, digest, download, first prepare, registries
doz builder status             # Apple's container tool: missing, stopped or ready — and what each step does
doz builder install [--yes]    # Apple's signed package (pinned, sha256-checked) opened in macOS Installer; never sudo
doz builder start [--yes]      # container system start --enable-kernel-install (launchd services, its kernel)
```

- **`up`** is the everyday command, in the manner of `vagrant up` and `docker compose up`: create
  if missing, start or wake, then attach to the image's own session (`claude`, `pi`, or a
  `bash -l` shell called `shell`), opening it if needed. `-d` does all that without attaching;
  `-- CMD …` opens a new session running `CMD` instead.
- On an existing sandbox, `up`'s create options are ignored (and it says so) — a sandbox keeps the
  image and settings it was created with. `up` defaults to the settings' `defaults.image`
  (`doz onboard` sets it; `lab` otherwise); `create` requires `--image`. With no NAME, in a
  project folder, `up` uses `doz_project.yaml`.
- **`--folder DIR`** is made when it does not exist (`mkdir -p`; `[doz] created ~/…`) — never an
  existing file, a folder in the store, a system location, `/` or the home folder itself; a folder
  doz made is removed again, while empty, if the create fails.
- **Without `--folder`** the sandbox is **isolated**: `/workspace` is private to the VM — nothing
  on this Mac is shared. That is allowed, and said: `create` notes it, `ls` shows `isolated`
  (`--json`: `"folder": null, "isolated": true`); `--isolated` asks for it on purpose.

### Working inside

| command | what |
|---|---|
| `attach NAME [SESSION] [--no-wake]` | Your terminal becomes that session; with no SESSION, the image's own session — opened first when it is not running (said). Before the session's screen is drawn both of the terminal's screens are cleared (no flash of an earlier program's). **Ctrl-]** opens a one-line menu over the bottom row (`d detach · n next · p prev · s sessions · Esc back`; n/p/s move this terminal to another session of the sandbox; removed by a clean redraw from the session's snapshot); a second Ctrl-] (quickly, or at the menu) detaches — in every keyboard encoding (`--detach-key ctrl-x\|none`; a pipe on stdin detaches at once). The terminal's title is `ui.terminal_title` (`{sandbox} · {session} · {time}`; `{image}` `{phase}` too), refreshed each minute, the terminal's own pushed and popped (CSI 22/23 t); the session's own title is kept out meanwhile (`""`: leave it to the session). A paused or sleeping sandbox wakes first unless `--no-wake`. Hibernated while attached: the client waits and reattaches by itself on wake. |
| `run NAME [--session S] [--cwd D] [-d] -- CMD …` | A **new** session running `CMD`, attached; exits with `CMD`'s exit code. No shell in front — write `bash -lc '…'` for one. `--cwd`: the directory in the sandbox to run in (default: the image's). |
| `exec NAME [--user U] [--cwd D] [-e K=V] [--timeout S] -- CMD …` | One-shot, no terminal: stdout, stderr and the exit code pass straight through (default timeout 120 s). Agent images run as the agent's user in `/workspace`; `--user root` for root. A sleeping sandbox is woken and an off one started first (594; `--no-wake`, `--no-start`; `--json` has `started`, `woke`, `bootMilliseconds`) — `run` starts one too. |
| `get NAME PATH [LOCAL] [--force]` | Copy a file or folder out of the sandbox (PATH relative = under `/workspace`; LOCAL default the current folder — into an existing folder it keeps its name, else it is the new name). Folders whole; modes kept; owned by you on the Mac. Unpacked in a temporary folder beside LOCAL, checked, then moved into place — never into Dozable's store; a link that points outside the folder stops it. An existing LOCAL needs `--force` (a file replaced, a folder merged). Woken/started as `exec` (`--no-wake`, `--no-start`). Isolated sandboxes too. `--json`. |
| `put NAME LOCAL [PATH] [--force]` | Copy a file or folder from this Mac in (PATH default `/workspace`). Owned by the image's user — by root only where that user cannot write (said). The same rules as `get`. |
| `cp SRC DST` | The Docker spelling of both: `cp NAME:PATH LOCAL` = `get`, `cp LOCAL NAME:PATH` = `put` (`NAME:` alone = `/workspace`). |
| `files NAME [PATH] [--watch]` | A folder of `/workspace` (PATH relative = under `/workspace`; default `/workspace`): kind, size, modified, a link's target (never followed). A shared folder is read on this Mac in any state — nothing started or woken, no daemon started — with its folder rules as the sandbox sees them (hidden: absent; locked: listed `locked`; read-only marked); a link or `..` out of the shared folder is refused. An isolated sandbox is listed from inside while it runs (as the image's user), refused otherwise. `--watch`: a line each time the folder's listing changes (shared folders only, watched on the Mac; a quarter of a second of changes at a time). `--json`: the list, or one JSON line per change. (`files ls` is the same.) |
| `files mkdir NAME PATH` · `files new NAME PATH` | A new empty folder (its parent must be there) / a new empty file in `/workspace`. Never replaces what is there. |
| `files mv NAME PATH TO` · `files rename NAME PATH NEWNAME` | Move (TO includes the new name) or rename in its folder. Never replaces; a folder never goes into itself; `/workspace` itself is never moved. |
| `files rm NAME PATH [-r] [--yes]` | Delete a file, a link (never what it points to) or a folder (`-r` when it holds anything). Asks unless `--yes`. |
| `files open NAME [PATH] [--reveal \| --app APP]` | A shared folder's document opened on this Mac (its default app), a folder in the Finder (PATH defaults to `/workspace`: the shared folder itself), or `--reveal` it — the rules of the agent's own opening (`sandbox.open_files`, documents only). `--app APP` (646): in an editor instead — a known one installed on this Mac (`vscode`, `cursor`, `zed`, `windsurf`, `xcode`, `sublime`, `nova`, `bbedit`, `intellij`, `pycharm`, `webstorm`, `goland`, `textmate`; its id or name, any case), else a name in `bridges.open_apps`; a folder or any file that is not a program (never an executable, `#!`, Mach-O/ELF, an app or installer type). Isolated: refused (`doz get` copies one out). |
| `files editors` | What `files open --app` takes here: the known editors installed (found by bundle id, read-only), then `bridges.open_apps`. `--json`: `[{id, name}]`. |
| (the `files` changes) | A shared folder is changed on this Mac in any state — nothing started or woken, no daemon started — only inside the shared folder (a link never followed, a path out refused), with its folder rules as the sandbox has them (a hidden item is not there; a locked or read-only one, or a folder holding one, is not changed; a new name the rules would hide, lock or make read-only is refused). An isolated sandbox is changed from inside as the image's user while it runs, refused otherwise. `--json`: what changed, and which folders' listings did. |
| `sessions NAME` | The sandbox's terminal sessions. |
| `sessions restart NAME SESSION [--fresh] [-d]` | End the session's program and start the same one again, in the same session and folder (every Claude Code session continues its own conversation, a Codex or pi sandbox's own session the folder's newest; `--fresh`: a new one), then attach. Running sandboxes only. |
| `sessions restart @mac --outdated [SESSION…] [--dry-run] [-y] [--json]` | After an upgrade: every session on this Mac whose holder still runs an older doz (`sessions @mac` says "on an older doz (X)"; `--json` `holder` {version, current, behind}) restarted onto the doz running now, one at a time, each continuing its conversation, a kept one still kept and a fenced one fenced. Never one that is working, asks a question, waits for you, stopped with an error or holds unsent text, nor a program that reports no state (a shell): each is `skipped` with `reason` and `why`. The plan first (with no daemon, answered in-process), asked once; `--dry-run` only the plan. The run is the daemon's (stopping the command does not stop it; a second run meanwhile: exit 3). `--json`: {dryRun, current, restart, restarted [{session, from, resumed}], skipped, failed}; exit 1 when a restart failed. Not with `--fresh`, `--conversation`, `--folder`, `--attach` or `--as`. |
| `sessions send NAME SESSION [--text T\|-] [--keys KEY…] [--enter] [--paste] [--no-wake] [--then-screen[=MS]]` | Type into a session: the text, then the keys, then Enter (at most 64 KiB); returns once the session's holder has every byte. Wakes a sleeping sandbox (`--no-wake` refuses); `--then-screen` prints the screen MS ms (600) later. |
| `sessions screen NAME SESSION [--wake]` | The session's screen now, as its rows of text (`--json` adds the cursor, the size, primary or alt, the status). Asleep: its last saved screen, said so — never woken unless `--wake`. |
| `sessions ref NAME SESSION [--as agent\|commands\|attach\|name\|folder] [--copy] [--json]` | A session's reference: one paragraph another AI agent can act on (the default), the four commands alone, the watch command, its name (`@mac/S`, `NAME/S`) or its folder (a running `@mac` session's live one). `--copy`: this Mac's clipboard in its own terminal, OSC 52 to your terminal over ssh or inside a doz session, refused with no terminal (the text printed). `--json`: every kind. Read-only; never starts a daemon; a missing session is exit 2. Never argv, environment, secrets or links (`SessionReference`). |
| `sessions end NAME SESSION` | End the session's program (hung up, then terminated, then killed). |
| `sessions wait NAME SESSION --until STATE[,STATE…] [--timeout S]` | Wait until the session's program reports one of the states (`idle`, `working`, `done`, `blocked`, `error` — its own status reports; a comma list or `--until` again, so `--until idle,done,blocked,error` is "has it stopped working?"); the state now counts. Exit 124 when `--timeout` passes first (`--json`: `timedOut`). Running sandboxes only — never woken. |
| `sessions watch @mac [--json]` | Follow this Mac's sessions as they change, pushed by the daemon: one snapshot, then one line per change (`--json`: `{"v":1,"type":"snapshot"\|"changed"\|"removed"\|"daemon",…}`), nothing while nothing changes. Never starts the daemon: with none it says `stopped` once and waits; a new snapshot follows each reconnect. Ends on stdin closing, SIGTERM, or its parent ending. |
| `run @mac …` · `attach @mac` · `sessions … @mac …` | Sessions on THIS Mac: held like a sandbox's; fenced by default (its folder, its own temp and caches, Dozable's proxy; your Keychain and secrets closed), `--unfenced` for no isolation at all (see the manual's "Sessions on this Mac"). Every other command refuses `@mac`, but `net … @mac --session S` for a fenced one. |
| `run @mac [--fenced] [--keychain] [--read DIR]… [--write DIR]… [--permissions P] [--local-port N]… [--agent-config private\|shared] [--github read\|push] [--ssh-agent] [--xcode \| --simulator] [--dry-run] -- CMD` · `--unfenced` | A session on this Mac, fenced by default (the setting `mac.fence`, `on`): it reads and writes only its folder (`--folder DIR`; default: the one you are in) and its own temp and caches, reads your tools but not your secrets or other folders, has no Keychain unless `--keychain`, and reaches the network only through Dozable's proxy by its permissions; `--read`/`--write` add a folder (never your home, `~/.ssh`, `~/.config`, `~/Library` or the store). `--unfenced` is no isolation, as before; a session keeps its mode when restarted. `--dry-run` says what it could do. |
| `hold [NAME] [--in DIR] [--session S] [--fenced \| --unfenced] [-d] [--watch] [--keep] [--list] [--restart-built-in] [--frame \| --no-frame] [-- CMD]` | Hold a program in a session on this Mac in this folder (or `--in DIR`), and come back to it with the same command. Bare: your login shell (one resolver says what decided); `claude`/`codex`/`agy` (`antigravity`): that program, words after `--` appended — `agy` with its permissions bypassed and its own terminal sandbox off, its folder trusted for that session (`agent.pre_trust`), started full screen (`agent.agy_full_screen`) on every start, its own Remote Control at each start (`agent.agy_remote_control`, on by default, fenced too; Claude Code's likewise with `agent.claude_remote_control`), `-c` on a restart, an inline `--settings JSON` after `--` merged into its one `--settings` (a file refused); another NAME: its `-- CMD`. The session is named after the folder (`my-app`, `my-app-NAME`; a long name hashed; `<parent>-<folder>` when the name is taken in another folder, refused when that is taken too). A running session of its own in this folder is attached (a different command is not used, said); an ended one shows the not-running panel (`r` restarts). A session of a built-in that runs without its own flags (a plain `agy`) is said in one line and left as it is; `--restart-built-in` restarts it with them, its conversation continued (refused with `--list`, `--restart-connected` and another NAME; an older daemon refuses it: "version"). A session `hold` did not make (a `doz run`, a workspace's) is never joined. Unfenced by default (setting `hold.fence`, `off`); `--keep` as `run @mac --keep`; `--json` with `-d` or `--list`. |
| `sessions @mac --transcripts SESSION [--export DIR]` | Its conversations: a fenced one's archived and carried-back copies, an unfenced one's recorded ones (each `/clear` or `/resume` adds one). `--export` copies exactly those into a new or empty folder with `manifest.json` (each file's source and the sha256 of the original and the copy), never following a link, every file swept for chat tokens. No daemon needed. |
| `sessions @mac --forget-ended [--dry-run] [--yes]` · `--forget SESSION` | Forget ended and gone sessions on this Mac (asked once): each one's conversations carried back first; never a running session or a workspace's (kept, with why); a gone one can no longer be restarted. `--dry-run` says what would go, with no daemon. A second run forgets nothing. `--forget SESSION --discard-transcripts` also removes its conversations — each only while it is the copy a closed run's verified archive holds (a finished workspace's session too: it starts fresh on wake); a changed one is kept, with why. |
| `sessions consent @mac SESSION --start-at-login` · `sessions consent ls` · `sessions consent revoke @mac SESSION`; `bot consent WORKSPACE/AGENT --start-at-login` · `bot consent ls` · `bot consent revoke WORKSPACE/AGENT` | Standing consent: a kept agent with No fence whose command bypasses its permissions starts by itself — at login, after a lost login — only with it. Given only at a terminal on this Mac, the agent's name typed (refused off a terminal or over ssh; never `--yes`, an environment value or a space file), or with the Start at login switch in this Mac's own browser. It covers every start Dozable makes by itself — the keeper's restart after a death too (without one it is not restarted: "stopped: restarting it needs your consent (…)") —; your own start still confirms. It is for the command's program, permission mode, model, folder and fence — a change to any voids it; its conversation id, `--resume` and display name are not part of it. Without one the agent waits: `sessions @mac` says "start at login needs your consent" (`--json`: `keep.waiting` `consent`, `consentNeeded`, `consent`). Kept in `<store>/consents.json`. |
| `run @mac --keep …` · `sessions keep @mac SESSION` · `sessions unkeep @mac SESSION` | Keep an agent on this Mac running: Dozable restarts its program when it exits or dies — quitting it (`/exit`) included — and never when it is quiet. After 2 s, then 10 s, 60 s and 300 s for quick deaths in a row (a run of 10 minutes starts the count again); a sixth quick death stops it ("stopped restarting after 5 restarts in N min"), and `sessions restart` starts it again. `sessions end` ends it with no restart ("it stays kept"); `unkeep` stops keeping it. A kept agent keeps the daemon running, and turns on the login item's rule (`daemon login-item on`). `--keep` with `-e` is refused: a restart never has an `-e` value. A command that can't start (the same non-zero exit twice, each within 5 s of its start) stops at once: "stopped: it can't start …", with its last line (`keep.lastLine`). An agent in no workspace that stops, or waits for your consent, and each restart with what it lost, are in `daemon status --json` `needsYou`. A workspace's agent too (or `workspace edit W --keep-agent NAME`). `sessions @mac` shows `kept · restarted 2× (last 09:02, after exit 137)`; `--json`: `keep` {state — `kept`, `restarting`, `stopped-restarting`, `waiting`, `ended-by-you` —, total, lastExit, lastExitAt, lastRestartAt, lastRestartBy, nextAt, stoppedWhy}. An older daemon refuses a keep (version) rather than not keeping. |
| `sessions status @mac SESSION [--json]` | A session on this Mac as a manager looks after it (read-only): state (`running`, `restarting`, `stopped-restarting`, `waiting`, `exited`, `ended-by-you`, `ended`, `gone`, `old-login`), kept, restarts and last exit, its last line, what its last restart lost, its conversation id and display name, what it waits for and why, and the fix with the exact command — the manager's, or the owner's (consent, a login, an account). `--json`: `AgentStatus`. A workspace's agents: `worker status W NAME`, `worker ls W --health`. |
| `sessions answer @mac SESSION trust\|bypass\|continue [--json]` | Answer only the question an agent's screen shows — Claude Code: its folder's trust, bypass permissions, or its first-run security notes; Antigravity: its folder's trust (only while its status and screen both ask); any other is refused and nothing is typed. You, a trusted agent, or a manager with `agent.health` over it; never automatic; recorded in Done for you. `--json`: `SessionAnswered`. |
| `sessions find-conversation @mac [SESSION] [--folder DIR] [--limit N] [--json]` | Re-discovery: the Claude conversations of an agent's folder (and `DIR`), newest first, each with its name, first and last lines, and whether another Claude holds it now; Claude's files are only read. `--json`: `ClaudeConversations.Listing`. Resume one with `sessions restart @mac SESSION --conversation ID [--folder NEW]` (a moved folder: its conversation is copied, never moved, for the new folder). |
| `daemon done-for-you [--undo ID] [--limit N] [--json]` | What agents did as you (kept an agent, granted a role, confirmed an unfenced start), newest first, who did it; `--undo ID` undoes one with exactly one action (unkeep, or the role taken back). This Mac only. |
| `sessions fg PLACE SESSION [--json]` | Continue a session's program after Ctrl-Z, as a shell's `fg` would — a program held by Dozable has no shell to give it one (Dozable also does it by itself a moment after your Ctrl-Z, when the program asks for `fg`). Continues a suspended or stopped program; nothing is typed. PLACE is `@mac` or a running sandbox. Refused for a fenced session stopped for a git config change: that is `sessions resume`. Ctrl-] z in an attached terminal does the same. `--json`: `SessionContinued`. |
| `sessions resume @mac SESSION` · `sessions @mac --quarantine SESSION` | A fenced session that changed a git config in a way it may not (a hook path, an fsmonitor, a pager, an unknown key) is stopped at once and the change taken out: `--quarantine` shows what was taken out; `resume` continues it (refused while such a change is there again). |
| `ls` · `inspect NAME` | Every sandbox: image, phase, RAM held, disk, sessions, network · everything as JSON. |

**RAM held** in `ls` is what the VM costs the Mac right now: the allocation, less what the memory
balloon returned after a wake — shown as `—` when the sandbox is off or hibernated.

### Session bridges

The daemon reads every attached terminal's output (`attach`/`run`/`up`, `doz ui`) for the sequences a
bridge owns and takes them out; each use is shown as a notice (over the bottom row for 3 s, then a
redraw; a toast in `doz ui`; a stderr line off a terminal). A bridge acts only while a terminal is
attached.

- **Clipboard (599):** OSC 52 copies reach the Mac clipboard — `SANDBOX copied N chars`. A READ is
  never answered and never reaches the outer terminal (logged once per session). 1 MiB per copy, 10
  copies per 10 s per sandbox. `sandbox.clipboard = write | off`; per sandbox with
  `doz config set --sandbox NAME sandbox.clipboard off`, `doz create --clipboard off`, or
  `clipboard: off` in `doz_project.yaml`. The risk — an agent can put a command on the clipboard — is
  why every copy is shown, and why the agent's facts say so.
- **Browser and sign-ins (599):** the guest's `xdg-open` (`$BROWSER`, `open`, `sensible-browser`;
  `/usr/local/lib/doz/bin`, first on every session's PATH, written at each boot) hands an http(s)
  URL to the Mac's default browser — `SANDBOX opened https://… in your browser`. A URL whose
  `redirect_uri` is `http://localhost:PORT` or `127.0.0.1:PORT` (1024–65535) gets the Mac's
  `localhost:PORT` forwarded into the sandbox's (each connection a guest `deckhold connect -p PORT`)
  until 3 s after the callback was answered, 10 min at most; one per sandbox. Refused: other
  schemes, the Mac's own loopback, > 3 per 10 s, > 2048 bytes. `sandbox.browser_bridge = on | off`,
  per sandbox as the clipboard (`--browser-bridge`, `browser_bridge:`). A login shell finds the shim
  through `/etc/profile.d/doz-browser-bridge.sh`.
- **tmux (599):** `sessions.tmux` (default off; `doz create --tmux`, `tmux: true`, per sandbox) runs each
  new session as `tmux -L doz-SESSION -f /usr/local/lib/doz/tmux.conf new-session -A -s SESSION CMD…`
  inside deckhold: attach/detach, sleep/wake, saved screens, browser terminals and both bridges keep
  working (mouse on, set-clipboard on). Limits: Ctrl-b and the mouse are tmux's; the kitty keyboard
  protocol and modifyOtherKeys do not fully pass through; the exit code is tmux's. No tmux in the
  image (an older doz's): the session runs without it and `run`/`up` say so.

### Agents, keys and accounts

The agent images (`claude-code`, `pi`) run as a normal user in `/workspace` and keep the agent's
login and history on a separate **state disk**, which survives shutdown, reset and re-bakes.
**Claude Code starts ready to work**: its launcher marks first-run setup done and passes
`--dangerously-skip-permissions` (the VM, proxy and key vault are the boundary). Keys never enter
the sandbox — inside it, `ANTHROPIC_API_KEY` / `CLAUDE_CODE_OAUTH_TOKEN` is a `doz_cred_…`
placeholder, never a command-line argument.

`-e DOZ_CLAUDE_PERMISSIONS=ask` (on `run`/`exec`) keeps Claude Code's own prompts; a `claude`
run as root always keeps them.

### The agent's environment prompt

At every session start the daemon tells the agent where it runs, from the sandbox's **current**
facts: a short **facts block** — a Dozable VM (not a container) on the user's Mac, its name
and size, `/workspace` shared from the Mac folder *X* or **isolated** (no folder is shared with the Mac), the network (deny by
default through the Mac's proxy; a refused host needs the user's rule), credentials (injected; never
log in) — appended to the agent's system prompt (Claude Code's launcher passes
`/run/doz/agent-prompt.md` with `--append-system-prompt`; pi's session gets
`--append-system-prompt /run/doz/agent-prompt.md`), and the **`doz` skill**
(`~/.claude/skills/doz/SKILL.md`, pi: `~/.pi/agent/skills/doz/`) with the details: what persists,
restore points, the network policy, sleep and hibernation, and what the agent cannot do from
inside. Dozable writes only those; the agent's own `CLAUDE.md` / `AGENTS.md` are never touched.

```bash
doz inspect NAME --prompt                           # what the next session gets (or why it does not render)
doz create NAME … --agent-prompt FILE [--agent-prompt-mode append|replace]
doz config set agent.prompt false                   # off: no facts block, no skill (removed at the next session)
doz create NAME … --no-agent-sudo                   # 594: no passwordless sudo for this sandbox's agent
doz config set sandbox.agent_sudo false             # …or for every sandbox without its own choice (next session / boot)
```

The agent has **passwordless sudo** by default (594, owner ruling): `sudo apt-get install -y PKG`
works in a fresh claude-code or pi sandbox (the images keep apt's package lists; the `agent` preset
allows Debian's archive). The rule is written at every boot and agent session start from the
sandbox's choice (`--no-agent-sudo`, `agent_sudo` in `doz_project.yaml`) or the setting — no image
is rebuilt to change it. Root inside the VM reaches no more than the agent: no network interface,
the same proxy and policy, no credential inside. (594 rebuilds the agent images once.)

Three layers: the built-in template, then **your own** — `agent-prompt.md` beside `doz.toml`
(`doz onboard` writes it all commented out; text outside a comment replaces the built-in one) — then
the sandbox's own (`--agent-prompt FILE`, or `agent_prompt` in `doz_project.yaml`), appended or
replacing. Variables are `{{name}}` from a closed list (`sandbox.name`, `sandbox.image`,
`sandbox.cpus`, `sandbox.memory`, `folder.shared`, `folder.host_path`, `folder.guest_path`,
`folder.description`, `network.mode`, `network.allowed_hosts`, `network.description`,
`account.name`, `credentials.description`, `mac.hostname`, `doz.version`); an unknown one is an
error — the session does not start, and `inspect --prompt` says why — never silently blank. A
claude-code image baked before 594 has no launcher support: `doz reset NAME` (or a new sandbox)
takes the new image.

### Accounts

A proxied sandbox uses one **account**: `mac` (this Mac's own Claude Code login, read-only,
renewed by the Mac's Claude Code), `setup-token` (`claude setup-token`, valid one year, in the
keychain), or `api-key` (an Anthropic API key).

```bash
doz account ls                                   # accounts, state, expiry, which sandboxes use them
doz account add work --setup-token --plan max    # paste the token (no echo), or pipe it in
doz account add ci --api-key                     # an API key (prompt or stdin), or: --keychain SERVICE
doz account use NAME work                        # this sandbox uses work
doz account use NAME default                     # follow the store's default again (none: no credential)
doz account default work                         # every sandbox on the default moves to work
doz account verify work                          # one tiny request to api.anthropic.com
doz account rename work team                     # its keychain item, the defaults and its sandboxes go with it
doz account set-plan team pro                    # a setup token's plan, without pasting it again
doz account add team --setup-token --force       # a new token under the same name (default, sandboxes, plan kept)
doz account rm work [--force]                    # also deletes the keychain item doz made
doz account keepalive on|always|off               # off by default: runs the Mac's `claude -p` when the login expires (always: even with nothing using the login)
doz try grok                                     # try an agent: a new empty folder, Locked + its model, attached; on exit sleep/delete/keep
doz try --ui grok                                # the same in the dashboard's Quick try (#/try/grok; doz ui started in the background if needed)
doz try grok --dry-run --json                    # the plan (also --dry-run on new, create, up)
doz search grok                                  # supported? exit 0 supported · 8 limited · 6 coming · 2 unknown (= doz agent available grok)
doz models --gateway openrouter sonnet           # a gateway's models (read on this Mac once a day; --refresh now); --provider X: its checked default
doz try opencode --provider opencode-zen         # OpenCode 2 on OpenCode Zen's free models: no key, no account (doz models --provider opencode-zen: each with its data terms)
doz guide try-fabric                             # how to use its agent or tool: this sandbox's facts, the first steps, tips (--json)
doz guide agy                                    # no sandbox of that name: the guide of a program doz hold knows on this Mac
doz account add grok --provider xai --from op://Dev/xAI/credential   # read on use from 1Password / aws:ARN / --from-command 'ARGV'
doz account show grok                            # where its key comes from and the last read — never the key
doz account refresh grok                         # read it from its source again now
doz account add search --custom --host api.search.example --env-var SEARCH_API_KEY --bearer   # a key for any host
doz account use NAME search --extra              # attach a custom key beside the account (--remove-extra)
doz create NAME --image claude-code --account work
```

A new proxied sandbox follows the store's default account (`mac` out of the box); Claude Code in
the sandbox shows the real plan (`CLAUDE_CODE_SUBSCRIPTION_TYPE`); there is **no silent fallback**
— a missing, expired or held credential is refused with a message saying what to do, never
switched to another account or an API key by itself. `doz key set NAME --claude-login` is
still `account use NAME mac`.

**Each agent says which accounts it can use** (``AgentImages/credentials(_:)``): Claude Code — `mac`,
`setup-token`, `api-key`; **pi — an `api-key` account only** (it reads `ANTHROPIC_API_KEY`, the
proxy's placeholder; a Claude subscription is never given to it). A create, `up`, `init` or
`duplicate` of pi with no such account stops before anything is made, saying what to do (`doz
account add NAME --api-key`, or `--account NAME`); on a terminal it offers the accounts that fit or a
hidden paste of a key. `--account none` is an explicit choice. The web forms offer only the accounts
that fit (the key field in the form when none do); an existing sandbox whose account does not fit
shows a banner with a picker, and its agent is told that no credential is attached.

### Your own recipes and community catalogues

A recipe is the YAML file that says how a tool is installed, run and what it may reach (the format:
`docs/recipes/RECIPE-FORMAT.md`). Besides Dozable's own, you can use recipes of your own and recipes from
community catalogues — each labelled everywhere it is shown ("yours", "community · NAME"), and none may use the name
of one of Dozable's own recipes.

```bash
doz recipe new mytool                            # a file to fill in: ~/.config/doz/recipes/mine/mytool.yaml
doz recipe new mytool --from opencode            # or a copy of one of Dozable's, renamed; fill in its maker, link and description
doz recipe check mytool                          # the minimum requirements for a community recipe, item by item; one verdict (exit 0/1)
doz recipe check mytool --full                   # also built and tried for real: a scratch store, fake keys, a stand-in model provider
doz recipe add ./tool.yaml                       # copy a file in as one of yours (after it passes the check)
doz recipe ls [--all]                            # yours and every source's: from, its STATE on this Mac, STATUS (in use or refused, why), checked
doz recipe ls --installed                        # every recipe installed (a baked image) or in use (a sandbox runs it), Dozable's too
doz recipe uninstall claude-code                 # its baked images removed (refused while a sandbox runs it); its settings kept
doz recipe uninstall claude-code --forget-settings   # … and its settings on this Mac too
doz recipe show mytool [--document]              # whose, what its bake installs and reaches, its check; --document: its compiled JSON
doz recipe rm mytool                             # kept unpublished so its sandboxes keep working (--forget drops it)
doz recipe source add https://example.com/v1/recipes.json --key BASE64   # shows the key's fingerprint and asks first
doz recipe source add URL --key KEY --fingerprint SHA256:…              # confirmed without a question (scripts)
doz recipe source ls                             # each catalogue: URL, key fingerprint, the catalogue in use, its recipes
doz recipe source rm example                     # its recipes kept unpublished for the sandboxes made from them
doz recipe source verify ./v1/recipes.json --key KEY                    # a publisher's check before publishing
doz recipe trust comtool                         # say yes to a community recipe's current version ahead (scripts)
```

A change is used at once when no daemon runs for the store, else from the next daemon start (`doz daemon restart`) — a
command always uses what the running daemon uses. Nothing is fetched from a community catalogue before you confirm its
key's fingerprint; a catalogue (signed with its publisher's own key) is used whole or not at all, and one that offers
a name already taken is refused. Before a sandbox of a community recipe is made, its plan says whose it is and what its
bake installs and reaches, and the CLI asks once per version of it (`doz recipe trust` answers ahead); your own recipes
are said, never asked. A recipe that is not Dozable's always installs exactly its pinned release, wears no maker's mark,
and is never counted in usage statistics. What the full check proves, and what it does not, is in `doz recipe check
--help`.

### Access

Every credential sandboxes may use as you, in one place — the onboarding's Access step, again
whenever you like:

```bash
doz access                                       # each choice and its state, after a LIVE check (= doz access show)
doz access --no-check                            # the last confirmation only (starts no daemon)
doz access set --github read                     # new sandboxes: git and gh signed in as you, read-only (push: also push)
doz access set --github push --github-source gh  # the token from this Mac's gh login (gh auth token)
doz access set --github read --github-key        # a token you give (no-echo prompt, or stdin): github.credentials = key
doz access set --remove-github-key
doz access set --ssh-agent on                    # forward this Mac's ssh-agent (github.com only)
```

- **Claude account** — the store's default account: this Mac's login is checked signed in; a key
  or a token gets the account check `doz account verify` makes. Choose it with `doz account default`.
- **GitHub as you** — `defaults.github` (`off`, `read`, `push`) with `github.credentials` (`gh` or
  `key`). The check reads the token the way a sandbox gets it, then asks `GET
  https://api.github.com/user` over the proxy's own TLS leg: **signed in as LOGIN** and the classic
  token's scopes, or — for a fine-grained token — how many repositories it can see.
- **SSH agent forwarding** — `sandbox.ssh_agent`: the Mac's ssh-agent is asked for its keys (what
  `ssh-add -l` shows): "the ssh-agent has N keys".

A check that fails says why and **keeps the choice** (not confirmed) — `doz access set` turns it
off. The last answers are in `<store>/access.json` (states and reasons, never a token); an answer
counts only for the choice it was given for. The default GitHub key is in the login keychain as
`doz-github` (a sandbox's own `doz key set NAME --github` wins over it). The choices are the
**defaults for new sandboxes** — `doz new`, `create`, `up`, Quick add, the forms; one sandbox can
differ (`doz create --github off|read|push`, `--allow`/`--network`, `doz net allow|deny NAME
github:as-you`, `doz config set --sandbox NAME sandbox.ssh_agent on`).

### Folder rules

```bash
doz ignore check NAME PATH…  # what each path is in the sandbox (locked, hidden, read-only, visible) and which line decides
doz ignore show NAME         # every rule with its line, the mode, warnings, whether the rules are in force now
```

A `.dozignore` at the root of a sandbox's folder (Docker's `.dockerignore` syntax and
`docker build`'s semantics: anchored at the root, `**` for any depth, `!` exceptions, the last match wins)
selects paths the agent must not use — `folder.ignore_mode` `lock` (the default: listed with no
permissions, every access refused, root too) or `hide` (not there). A `.dozreadonly` (same syntax) makes
paths read-only; `doz_project.yaml`, `.git/hooks` and the two rule files are read-only too. Names are
compared without case or Unicode form on a case-insensitive Mac volume. Served by a filtering view
inside the sandbox; no rule file, no view. `doz create`/`up`/`start` warn when a rule locks `.git` or
git-tracked files. Not a security boundary: root in the sandbox can get around it.

### Web ports

```bash
doz ports NAME                               # its forwarded ports: guest port, URL on this Mac, listening/stopped/failed
doz ports add NAME PORT [--title T] [--path P]   # forward another port (a dev server) — kept until removed
doz ports rm NAME PORT                       # stop forwarding a port you added
doz open NAME [PORT] [--print]               # open its first web port (or PORT) in this Mac's browser
```

A forward makes a port a program listens on inside the sandbox reachable on this Mac's `127.0.0.1` (and `::1`), never
the network, while the sandbox runs; it closes when the sandbox stops, sleeps or hibernates and comes back at the next
start or wake (and after a daemon restart). The Mac port is the guest's when free and 1024 or above, otherwise another
(said, and kept). A recipe's `ports@1` declares the tool's own (AIChat's playground). Inbound only: the network policy
and the proxy do not apply, and no credential crosses it. A port whose recipe declares `sign_in` (OpenCode web:
`opencode pair`) is opened signed in: the daemon runs the command in the sandbox and opens the one-time link it printed
at this Mac's port — the link is never printed, logged or kept; a failed sign-in opens the page as it is and says why.
`--print` prints the plain URL (no sign-in).

### The tools layer

```bash
doz tools NAME             # the tools Dozable manages in NAME from its settings: each one, why, its state
doz tools NAME --apply     # set them up again now (NAME must be running), shown as steps
```

The **tools layer** — tools a sandbox gets because of its settings, on every base, with no image
rebuild: `gh` for "Use GitHub as you" (a pinned linux-arm64 release, downloaded ONCE to the store's
`tools/` and accepted only with its pinned sha256, then copied in — no guest network; at
`/usr/local/lib/doz/bin/gh`, linked as `/usr/local/bin/gh` when free; removed when the setting is off), an
ssh client and github.com's published host keys (`/etc/ssh/ssh_known_hosts`, a managed block) for SSH
agent forwarding, tmux for `sessions.tmux`, and always git, curl and ca-certificates — packages from
apt/apk through the proxy, only when missing. A sandbox's first start shows each tool as a progress step
(`tools: gh 2.102.0 — for GitHub as you`); later starts and wakes re-check quietly (a setting turned on
while it slept is delivered then); never fatal. An image's preparation never runs it.

### Dotfiles

```bash
doz config set sandbox.dotfiles https://github.com/you/dotfiles   # every NEW sandbox gets them (or a folder on this Mac)
doz new --dotfiles ~/dotfiles      # this sandbox's own (create, try and up take it too; none: without)
doz dotfiles NAME                  # what is applied, at which commit, what it does, the last run (--json)
doz dotfiles NAME --update         # move to the newest commit and apply it (now when running, else at the next start or wake)
doz dotfiles trust [SOURCE] [--commit C]   # say yes ahead (for scripts): asked once per repository + commit otherwise
```

Your **dotfiles** — a git repository over https or a folder on this Mac that is one — fetched ON THE MAC with its own
`git` (a private repository uses the Mac's git login; no credential ever enters the sandbox) into the store's
`dotfiles/`, at a commit recorded per sandbox. Only the files of that commit go in (a tar on an exec's stdin, no guest
network), to `~/.local/share/doz/dotfiles`. At the sandbox's first start, as its user: the repository's install script
runs — the first of `install.sh`, `install`, `bootstrap.sh`, `bootstrap`, `script/bootstrap`, `setup.sh`, `setup`,
`script/setup`, at most 5 minutes, its output in the boot log — or, with none, every dotfile and dot-folder at its top is
linked into `~`: never over a file that is there (only over the image's stock copy from `/etc/skel`, kept as
`NAME.doz-stock`), never over Dozable's own (`~/.claude*`, `~/.codex`, `~/.pi`, `~/.config/opencode`, `~/.agents`, the
agents' launchers in `~/.local/bin`, `~/.local/state/doz`). A folder holding one of those (`.config`, `.local`) is linked
entry by entry. The guest remembers the commit it applied: later starts and wakes do nothing until `--update`. It is code
that runs in the sandbox, so doz asks once per repository and commit; off a terminal (and with `--yes`) it refuses,
naming `doz dotfiles trust`.

### A credential the guest brings itself

```bash
doz key policy NAME allow    # pass it, and flag it
doz key policy NAME strict   # refuse it (and deny the sign-in hosts too)
doz key policy NAME auto     # default: strict for a setup-token/api-key account, allow for mac
```

`allow` shows in the net log as `own credential (…, fp ab12cd34ef56)` — a fingerprint, never the
value — and flags the sandbox in `ls`/`key ls`. `strict` refuses with 403 and denies the Claude
sign-in hosts too, so a guest `/login` cannot finish.

### Keys given directly

```bash
doz key set NAME --anthropic                       # prompt (no echo), or: … < keyfile
doz key set NAME --anthropic --keychain SERVICE    # read from a keychain generic password
doz key ls NAME                                    # keys, account, state, expiry, policy, foreign fingerprints
doz key rm NAME --anthropic
```

A key from stdin or the prompt lasts only while the daemon runs — set it again after `daemon stop`.
Sessions survive a daemon restart with their credentials (a sha256 of each live placeholder is kept,
never the placeholder itself); `shutdown`, `reset` and `rm` revoke them.

### Network

A sandbox has **no network card**. Its only way out is a proxy in the daemon that checks every
connection against a policy and logs it.

| `--network` | allows | default for |
|---|---|---|
| `agent` | Anthropic's API and sign-in hosts; what Claude Code reaches on its own (`downloads.claude.ai` for updates, its two Datadog error-reporting intakes `http-intake.logs.us5.datadoghq.com` and `browser-intake-us5-datadoghq.com`); GitHub over HTTPS for git and Claude Code's plugin marketplace (`github.com`, `raw.githubusercontent.com`, `codeload.github.com`, `objects.githubusercontent.com`, `github-cloud.githubusercontent.com` for Git LFS files); `pi.dev` (pi's updates); plus package registries — never `api.github.com` (`fd` and `rg` are in the image) | `claude-code`, `pi` |
| `bake` | package registries only (npm, apt, apk, PyPI) | `lab` |
| `locked` | nothing | |
| `open` | everything, still proxied and logged | |
| `nat` | a normal NAT network card, not proxied, no log | |
| `none` | no network at all | |

**What the agent can do (597).** A proxied sandbox's policy is a set of plain-language
**permissions**, each a switch: *Talk to its AI model* (`model`, always on), *Sign in* (`sign-in`),
*Update itself* (`update` — downloads.claude.ai, pi.dev, the agents' own npm packages), *Install
software* per ecosystem (`install:system` apt/apk, `install:node`, `install:python`, `install:go`,
`install:rust`, `install:java`, `install:ruby`, `install:dotnet`; `install` = all), *Use GitHub*
(`github`), *Send error reports* (`error-reports` — Claude Code's Datadog intake), *Browse the web*
(`web`, any site — warns first), plus sites you allow (`site:HOST`). Presets are combinations:
**locked** = the model only; **standard** (`agent`) = model, update, system packages + the base's
language packages, GitHub, error reports; **open** = everything. A policy stores the permission
NAMES — the hosts behind them come from the running doz, so an update that adds a host reaches every
sandbox that has the permission. Your own site rules win over permissions. `--network bake` stays a
policy of rules (image preparation).

```bash
doz net NAME                                         # the checklist (= doz net show NAME), and what was refused lately
doz net allow NAME install:python site:api.example.com   # live; web / open ask first (--yes)
doz net deny NAME update github site:example.com
doz net allow NAME standard|locked|open              # a preset
doz net permissions                                  # every permission, what it means, its hosts
doz create NAME --allow web,site:api.example.com --allow=-error-reports   # on top of defaults.permissions
doz net policy NAME                                  # the raw rules (every rule evaluated, yours first)
doz net policy NAME --allow github.com --allow '*.githubusercontent.com'
doz net policy NAME --deny example.com --remove github.com
doz net policy NAME --preset open
doz net log NAME [--denied] [--follow]              # host, verdict, rule, bytes; never contents
```

A refused connection to a known permission's host is offered as "the agent tried to install Python
packages (PyPI) — doz net allow NAME install:python"; an unknown host as `site:HOST`. The setting
`defaults.permissions` (standard · locked · open, or `+web,-error-reports`) is what a new proxied
sandbox gets. A name the policy cannot allow does not even resolve. Current limits: IPv4 only, HTTP/1.1 on hosts
the proxy decrypts, UDP refused, no port forwards from the Mac into a sandbox yet.

### Restore points and images

Restore points are instant, disk-only copies (APFS clones) — they cover the disks, not memory.

```bash
doz point take NAME [POINT] [--note …]      # a running sandbox pauses for milliseconds
doz point ls NAME
doz point revert NAME POINT                 # shuts down; a "before revert" point is taken first
doz point fork NAME POINT NEWNAME           # a new sandbox from that point (cold-boots on start)
doz point rm NAME POINT
doz point save-image NAME [POINT] --as myimage [--note …]    # a custom image (a template)
doz up other --image myimage
# 594: a POINT is its name (≤ 64 characters, stored as typed — longer is refused), its id, or the start
# of either when only one point matches; revert / rm check the point exists BEFORE asking.

doz image ls                   # built-in images and templates, whether each is baked here (for this build),
                               # and an agent image's version: claude-code 2.1.227 (2.1.285 available — preparing)
doz image ls --tree            # the lineage: OCI base → image → template → sandboxes, with sizes
doz image bake claude-code     # prepare it now (joins a preparation already running; minutes, needs network)
doz image log claude-code      # how it was built: inputs, every command/script verbatim, files written, checks, output (--json)
doz image rm NAME              # sandboxes already made from it keep working
```

`image pull` / `push` answer "not yet" (exit 7). `image ls --tree` shows each disk's size, the
bytes it shares with its parent (APFS clones) and its own (what removing it frees).

**Agent versions.** Each recipe's `version` (`recipes.anthropic.claude-code.version`,
`recipes.earendil-works.pi.version`; `images.claude_code_version` before) is `latest` (the default) or an exact version. `latest` is resolved when the image is PREPARED — one npm registry lookup
(remembered for an hour, `<store>/agent-versions.json`) for the version and its sha512 integrity;
the bake installs that exact version, integrity-checked, and the version is in the image spec and
its bake key. A create or a first start uses the image already prepared. 594 W28 (owner ruling): an
image is never rebuilt by itself — a newer release, or an image an older doz made ("prepared by an
older doz — this doz's image adds: sudo, package lists"), is said by `image ls` (STATUS), the Images
page, `doctor` and `create` (`--rebuild` / `--use-current`; a terminal asks); `doz image bake NAME`
rebuilds (existing sandboxes keep their disks; new ones and `doz reset` use it). Offline, the
prepared image is used; `latest` with no image and no network fails, naming an exact version to set.
A sandbox keeps its root disk: `doz reset NAME` moves it to the image's current version. Claude Code
never updates itself inside a sandbox (`DISABLE_AUTOUPDATER`, `DISABLE_UPDATES`).

### Saved disks and duplicates

```bash
doz image save NAME DISK [--from-point P] [--note …]   # the root disk, now (a live sandbox pauses for ms) or a point's
doz image ls                                          # saved disks among the images: BASE · AGENT "saved disk" (kind "custom" in --json)
doz image rm DISK [--yes]
doz create other --image DISK

doz duplicate NAME NEW [--from-point P] [--folder DIR | --isolated] [--cpus N] [--memory M]
                       [--network agent|bake|locked|open|nat|none] [--account A] [--copy-state]
```

A **saved disk** is a sandbox's ROOT disk saved as an image: everything installed or written there
(`/root`, `/etc`, `/usr`, `/opt`, caches) — **never its state disk** (the agent's logins and
history).

**Moved (757):** `doz template create NAME --as DISK`, `doz template ls` and `doz template rm DISK` were these commands.
For one release they still work: each forwards to `doz image save | ls | rm`, prints one notice on stderr
("`doz template` now means workspace templates; sandbox disks are `doz image save|ls|rm`") and, with `--json`, gives
the same answer with `"deprecated": "doz image save"` (`… ls`, `… rm`) added — to the object, or to each row of a list.
`doz template` is then workspace templates. **Duplicate** makes a new sandbox from an existing one's disk (an APFS clone) with a new
name and any of a new folder (made when it does not exist) or `--isolated`, CPUs, memory, network or
account; its state disk starts fresh unless `--copy-state`. Keys are not copied.

### Resources

```bash
doz resources [ls] [--json]                        # everything Dozable uses: disk to the byte, memory, CPUs, traffic, kernels
doz resources rm ID… [--dry-run] [--yes] [--json]  # delete what can go (ids as doz resources lists them)
doz resources clean [--dry-run] [--yes] [--json]   # the safe set: re-creatable AND unused
doz resources kernel kernel:VERSION|pinned          # the kernel NEW sandboxes boot
```

`doz resources` is an **account**: every byte of the store is on a row — sandboxes (root disk, state
disk, snapshot, restore points, saved screens, boot logs), images and saved disks, caches (the download
cache, base disks, the guest init, kernels, preparation leftovers), logs and metrics, stray files,
Dozable's own records — and the total is what `du` counts; a last row, **unattributed**, is what no
row explains and should be 0. Each row has three numbers: its **size** (allocated, as `du` counts
it — an APFS clone in full each time), what deleting it **frees** (the blocks only it holds —
a clone frees only what it does not share) and what **uses** it. Outside the store it shows the
settings file, the keychain entries (names only), the CLI and the project folders — never deleted
here. Then the memory each sandbox with a VM holds (after the balloon), the daemon's and the UI's, the
CPUs given to sandboxes, each sandbox's proxy traffic (today and in all) and the kernels (version,
digest, size, current, and the snapshots that need each).

`rm` and `clean` first show the plan — each item, what it frees, what it costs later
("re-prepared when next needed (about 3 min, needs network)") and what is refused and why — and ask
once (`--yes` skips it; `--dry-run` deletes nothing). The deletion runs in the daemon as one operation,
waiting until nothing that uses the store's disks is under way. What is refused: a sandbox and its
disks (remove it with `doz rm`), anything outside the store, Dozable's own records; the current kernel
and the guest init while any sandbox is paused, asleep or hibernated (their snapshots need them —
allowed once all are off); an image while it is being prepared (and the download cache and base
disks while any is); a stray folder that is a sandbox's shared folder. Restore points, saved screens and
boot logs are deletable; templates too, with a warning that they cannot be re-created; logs are
cleared and metrics' history is cleared. **clean** deletes only what is re-creatable and unused — the
download cache, base disks, kernels no snapshot needs and new boots do not use, images no sandbox was
created from in `resources.clean_unused_days` (30) days, leftovers — never templates, sandboxes,
restore points, logs, settings or keys. `resources kernel` changes `kernel.path`: it applies to
sandboxes created from now on; existing ones keep theirs, and a wake keeps its snapshot's kernel.
`doz image rm` stays as it was.

### The daemon

```bash
doz daemon [--foreground] [--idle-timeout MIN]   # run it by hand
doz daemon stop                                    # hibernates everything running (a line each, then a summary), then exits
doz daemon restart                                 # stop it (sandboxes hibernate) and start it again — on this doz's build, after an update
doz daemon status                                  # is one running, and what does it hold? never starts one (no daemon: the store, the hold, the login item); login: live|dead (since …)
doz daemon login-item [status|on|off]              # start the daemon when you log in: ONE login item in ~/Library/LaunchAgents, only with on
doz daemon upgrade-check                           # after an upgrade: is a daemon of an older build still running?
doz daemon dismiss ID                              # dismiss a notice of this Mac's Needs you that only informs (daemon status --json: needsYou[].id); one that needs you clears with its cause
```

**The login item.** Nothing is written to `~/Library/LaunchAgents` unless you say `on` (the setting
`daemon.login_item`: ask — the default —, on, off). Then one plist for the store runs `doz daemon start
--login-item` at login and every 15 minutes: it starts the daemon from your desktop session the usual way and exits
(launchd never runs the daemon itself). `doz daemon stop` keeps it stopped until a doz command or the next login;
`doz uninstall` and `doz nuke` remove it.

**A lost login.** macOS can end your login without restarting the Mac (WindowServer quitting under memory pressure);
what ran in it keeps running with no DNS, user lookup or Keychain. `doz daemon status` says `login: dead (since …)`
(`--json`: `login` live|dead|background, `loginDead`, `loginSession`, `loginSince`, `health`, `oldLoginSessions`) and
`doctor`'s "live login" row warns, with what to do, and names programs still running from an older login. When you log
in again, the login item's job asks that daemon to hand over: its sandboxes hibernate, its kept agents are ended to be
resumed, and a daemon started in your new login resumes each kept agent with its conversation and flags; agents that
were not kept are listed as left in the old login (`sessions @mac`, `daemon status`), never restarted silently. A hold
from `doz daemon stop` counts only in the login it was written in. DNS or the model's API failing in a live login is
network trouble: said, nothing restarted.

**Upgrades.** `brew upgrade doz` (or `make install-cli`) puts the new build next to the running
one; the daemon keeps running its own copy until `doz daemon stop`, and Homebrew's post-install runs
`doz daemon upgrade-check` to say so. When Homebrew then removes the previous version (`brew
cleanup`), the running daemon and its sandboxes keep running, but a start, a wake or a new sandbox is
refused plainly ("this daemon's program … is gone — `doz daemon stop`, then retry"), and the daemon
exits by itself once nothing runs.

Started for you by the first command that needs it; runs detached (`<store>/daemon.log`,
`<store>/daemon.sock`); keeps running (`daemon.always_on`; off: exits after `daemon.idle_timeout_minutes` idle minutes, default 5, `$DOZ_DAEMON_IDLE`; 0 disables it and is warned). `ls`,
`inspect`, `point ls`, `image ls`, `net policy` (shown) and `key ls` read the store directly when
no daemon runs, so **looking never starts one**. If it crashes, the next command starts a new one:
sleeping sandboxes are restored with their sessions, hibernated ones are untouched, and running
ones are reported as died with their disk checked at the next start.

### The menu bar app

```bash
doz app install [--dest DIR] [--open]   # put Dozable.app (it comes with doz) in /Applications — or ~/Applications, or DIR
doz app status                          # the copy that came with doz, the installed ones, which run (changes nothing)
doz app uninstall [--dest DIR] [--yes]  # quit and remove the installed app (the daemon keeps running)
```

Dozable.app shows the daemon's state in the menu bar, starts, stops and restarts it, and opens the
dashboard — by running `doz` itself, so it follows every rule the commands follow. It comes with doz and
updates with it: after `doz upgrade`, its menu offers "Update Menu Bar App", which is `doz app install --open`.
The install is verified first (signature, identifier, version) and swapped in by rename. `doz uninstall`
removes it too.

### Updates

```bash
doz upgrade --check                               # is a newer doz available on your channel? (exit 10 when it is)
doz upgrade -y                                       # install it: brew upgrade for Homebrew, the signed download for a tarball install
doz upgrade --channel beta                        # switch channel (stable, beta, canary) — for Homebrew, the formula
```

doz looks for a newer release at most once a day (and when `doz ui` starts) in a feed signed with Dozable's own
key, and installs only what verifies — never an older build. The setting `updates.mode` decides what happens:
`notify` (the default — one line on your terminal and a banner on the dashboard, with the command to run), `auto`
(it also installs the update, only while no sandbox runs and no session is attached; then: restart to apply,
`doz daemon restart`) or `off`. `updates.channel` is stable, beta (beta and stable releases) or canary (every build
first); a Homebrew install has one formula per channel — `doz`, `doz-beta`, `doz-canary` — and `doz upgrade -y
--channel` switches between them, keeping your store, sandboxes and settings. Never with `--json`, `-q`, or when
not on a terminal.

### The web UI

```bash
doz ui [serve] [--open | --no-open | --print-url] [--new-link] [--store DIR]   # a local dashboard for everything above; Ctrl-C stops it
doz ui link [--rotate] [--store DIR]                  # a fresh one-use sign-in link for the running UI
doz ui open NAME | --workspaces                       # open a workspace's page (or the Workspaces page); starts doz ui in the background when none runs
doz ui --detach [--store DIR]                         # run it in the background (log: <store>/ui.log), open it, return
doz ui stop [--store DIR]                             # stop the store's running UI (detached, or in another terminal)
```

One UI per store, one tab (594 W19): `doz ui` while one runs reuses it, opening a tab only when none
of its pages is open; a restarted `doz ui` takes the store's last port and keeps its pages' sessions
(`<store>/ui.sessions`, 0600; the cookies' digests, never the cookies), so an open page reconnects by itself and no tab
opens. `ui.open_browser` = `auto` (default) | `always` | `never`; `--open` / `--no-open` override it.
`--new-link` (or `doz ui link --rotate`) signs every page out for a new link. The page watches the daemon
(594 W18): its footer shows the link to `doz ui` and the daemon's state and build, and a banner says when
the daemon stopped (hibernated; Start daemon), died (the sandboxes that were running are shut down) or
came back as another build — and, when the daemon and `doz ui` differ, which is the older (594 W20: an
older daemon gets Restart daemon, which hibernates its sandboxes and starts `doz ui`'s build; an older
`doz ui` is to be restarted). While `doz ui` itself is gone the page is paused under an overlay (594
W21) and reconnects by itself; the banners stay in front of it.

A browser dashboard for sandboxes, images, accounts, metrics, activity and doctor, with the
lifecycle and every other action. Each sandbox has its own page (a child of Sandboxes in the
navigation): a control bar, its terminals filling the page, and a details panel. **All sessions**
is a grid of live, read-only views of every session; **Images** has a Lineage view, and both views show
each image's own and shared size and %; **Resources** is `doz resources` as a page (its total in the
navigation), with multi-select, one confirmation and **Clean up**; **Operations**
lists what the UI asked the daemon to do. It listens on `127.0.0.1` only. Each link works once and is
exchanged for a strict session cookie; `Host` and `Origin` are checked exactly. An account's API key
or setup token may be typed in a masked field (the wizard, Accounts & keys) while
`ui.allow_secret_entry` is on (the default): one CSRF-checked POST body, stored as `doz account add`
stores it, never echoed; off, the page shows the command. A sandbox's own key (`doz key set NAME
--anthropic`) likewise, on its page (Keys & account; `POST /api/v1/sandboxes/NAME/key`, held by the
daemon as `doz key set` holds it). **Open in Terminal** runs
`doz attach` in your default terminal app. The UI is a client of the daemon, like any other
command, so it can't do anything the CLI can't.

A store that was never onboarded opens on the **setup wizard** — Welcome (the checks inline), Base image, Models &
keys, GitHub & SSH, Folder rules, Usage statistics and Stay in touch (official builds), First sandbox — the same
steps as `doz onboard` (always reachable again from **Onboarding** in the navigation — marked with a dot until the
store is onboarded — or **Doctor › Run onboarding again**). The base is prepared in the daemon from Base image on, its
progress a strip at the foot of every later step (Details: a popover; a failed download: Retry), and **Operations**
lists the daemon's preparations whoever started them (the CLI
too). A sandbox's page shows its environment prompt as the next session gets it, and whether
`/workspace` is shared (or the **isolated** badge). New sandbox and Duplicate
name the sandbox from its image (`claude-sandbox`, `-2` when taken) and offer **Shared
folder** — `<defaults.projects_dir>/<name>` by default, made when missing, with **Choose…** opening
the Mac's own folder picker — or **Isolated** (nothing on the Mac is shared).

### The dashboard for your other browsers (the LAN option)

```bash
doz ui --lan [--detach|-d] [--port N] [--bind lan|loopback|ADDRESSES] [--no-invite] [--store DIR]   # the same dashboard on your network too (ui.lan); Ctrl-C (or doz ui stop) stops it
doz ui share [--store DIR]                             # an invite for one more browser: a QR code, a code and a link (a terminal only)
doz ui devices [--json] [--store DIR]                  # the browsers let in: name, first and last seen, from where, which browser
doz ui revoke ID | --all [--store DIR]                 # remove a browser: signed out at once (its terminals close)
doz ui rename ID NAME [--store DIR]                    # name a browser
doz ui status [--json] [--store DIR]                   # running? where, open pages, and on your network: where, browsers, open invites
doz ui log [-n N] [--json] [--store DIR]               # what the other browsers did (the audit log)
```

ONE process and ONE port serve this Mac's browser and, with the LAN option (`ui.lan`, off by default — set only on the
Mac), the other browsers of your network (the port: `ui.port`, else `serve.port`, 7443). Who asks is decided per
request: only a loopback connection to exactly `127.0.0.1:<port>` with no forwarding header is this Mac's browser
(signed in by the link, everything allowed); every other browser is a device (`<store>/serve/`, 0700 — `devices.json`
holds each browser's cookie digest, never the cookie). It listens on every network interface of the Mac and Tailscale
(`serve.bind = lan`) — never on a sandbox's network, and a connection from a sandbox network is dropped before a byte
is read; the daemon's egress proxy refuses the dashboard's port on the Mac's own addresses to proxied sandboxes. A
browser gets in once with an invite (a 256-bit link token in the URL fragment, an 8-character code, the QR code of the
link — whichever is used first, within five minutes) and stays in until it is revoked. Everything the Mac's browser
does works, except typing a key or token over plain HTTP (403 `secret-over-http`) and what opens a window on the
Mac's own screen (the folder pickers, Open in Terminal: 403 `mac-screen`). Each request's own origin is derived from
its `Host` (the Mac's names and addresses) or, only from a `serve.trusted_proxies` peer, from `X-Forwarded-Proto` /
`X-Forwarded-Host` (a `serve.public_origins` entry); `Origin` must equal it; `Sec-Fetch-Site` same-origin or none.
Over https through a trusted proxy the cookie is `__Host-` and `Secure`, and keys may be typed. `doz doctor`
fetches each public origin with a one-use token to prove it reaches this dashboard. Announced with Bonjour
(`serve.advertise`). Remote changes, terminals, admissions and refusals go to `<store>/serve/audit.jsonl`. The
earlier name, doz serve, is a hidden alias of `doz ui --lan` for one release (its subcommands still work).

### The dashboard on your tailnet (Tailscale)

```bash
doz ui publish tailscale [--name NAME] [--port N] [--wait SECONDS] [--adopt-state DIR] [--json] [--store DIR]   # the dashboard at https://<name>.<your tailnet>.ts.net
doz ui publish status [--json] [--store DIR]           # the node (running, signed in, name, address), what it serves, the settings, the address's check
doz ui unpublish tailscale [--logout] [--store DIR]    # off your tailnet; this Mac only again (--logout: also sign the node out and remove its state)
```

`doz ui publish tailscale` gives the dashboard its own address on your tailnet, `https://<name>.<your tailnet>.ts.net`,
with Tailscale's certificate, in one step. It runs Dozable's OWN Tailscale node: a userspace `tailscaled` from Homebrew's
`tailscale` formula (`brew install tailscale`; it need not be linked — the Mac's own `tailscale` command and the
Tailscale app are never run or changed), its state and socket in the store (`<store>/tailscale/`), kept running by a
LaunchAgent of yours (`~/Library/LaunchAgents/com.dozable.tailscale.<8 hex>.plist`, RunAtLoad and KeepAlive). Its name is
`dozable-<this Mac's local hostname>` (`--name` changes it). The first time, it shows Tailscale's sign-in link and waits
(`--wait`, 300 s) until you approve it; not approved in time, the node keeps running — run the same command again to
continue. Run again on a signed-in node, it re-applies everything. In the same step it sets the dashboard up for it: a
fixed `ui.port` (kept when set; else the running dashboard's, or a free one), `ui.lan true`, `serve.bind loopback`,
`serve.public_origins` the address, `serve.trusted_proxies 127.0.0.1,::1` (never `serve.chat`), and restarts the
dashboard (or starts it in the background). Tailscale serves 443 to the dashboard's port; port 80 goes to a socket in the
store where the dashboard answers every request with a redirect to the https address. Another device still gets in
once with an invite: `doz ui share` on this Mac. `--adopt-state DIR` takes over a node you started by hand (its state
folder is copied; stop its tailscaled first). `doz doctor` adds rows for the node, its sign-in, 443 pointing at the
dashboard's port, port 80's redirect, and the address itself (`dashboard via https://…`). While published, the daemon keeps the
dashboard running (at its start — so at login with its login item — and when it stops unexpectedly), never after
`doz ui stop` until the dashboard is started again.

### Your Macs (the machine picker)

```bash
doz ui macs [ls] [--json] [--store DIR]                # your other Macs: name, address, when each was last seen, the last check
doz ui macs add NAME ADDRESS [--no-check] [--json] [--store DIR]   # keep one by its dashboard's address; it is checked once
doz ui macs rm NAME [--store DIR]                      # forget one (nothing on that Mac changes)
doz ui macs check [NAME] [--json] [--store DIR]        # does each answer now? one request each, to its address
```

The dashboard's brand row, "Dozable · <this Mac> ▾", opens Your Macs: this Mac first, then each Mac you added. Picking
one opens its address in a new tab — a plain link to its origin, where that Mac's own sign-in applies (`doz ui share`
on that Mac): no key, cookie or link of this Mac's is ever passed, kept or shown, and neither the page nor the daemon
calls the other Mac. The list is yours; nothing is discovered. `<store>/macs.json` (0600) holds names and origins only.
ADDRESS is a Tailscale name or a LAN address, perhaps with a port (`mini.example.ts.net`, `mini.local:7443`,
`http://192.168.1.20:7443`): without a port, 7443 over HTTP, or https for a `.ts.net` name. Refused before anything is
written, and never repeated back: a sign-in link, a query, a path, a user name or password, and this Mac's own
dashboard. Whether a Mac answers is checked only by `add` (unless `--no-check`) and `check`: `GET /` with no cookie,
no redirect followed, three seconds at most; it answers when that is a Dozable dashboard. `ls` never starts the daemon.

### Chat

```bash
doz chat on [--name NAME]                       # chat on (chat.enabled): the daemon runs the chat server and keeps it running
doz chat off                                    # it stops; rooms and messages are kept
doz chat status [--json]                        # on, ready, its ports (as the running server has them), you, the participants
doz chat add NAME [--kind KIND] [--webhook [--webhook-entry E] | --inbox [--session S]] [--to-file F | --from-stdin]   # a participant and its token (shown once)
doz chat add A B C --to-dir DIR [--kind KIND] [--webhook | --inbox]   # several at once, all or nothing; each token in DIR/NAME.token (0600)
doz chat set NAME --deliver inbox|poll|webhook [--webhook-entry E] [--kind KIND] [--session S]   # how it is reached; token, rooms, history kept
doz chat set NAME --role decider|none           # the decider role (asks): only the owner gives it; an agent's name too; not you
doz chat remove NAME                            # it leaves every room; its token is refused at once
doz chat remove A B C [--yes]                   # several at once, all or nothing (asked once)
doz chat who [--json]                           # name, kind, token, how it is reached, rooms, presence; a kept agent's KIND ends "· kept" (--json: bot: true), a decider's "· decider" (--json: roles)
doz chat token NAME --new | --from-stdin [--to-file F]   # replace a participant's token
doz chat webhook set E [--from-file F]          # a webhook agent's entry: address, then Authorization value (login keychain)
doz chat webhook status [E] | remove E
doz chat import PATH [--dry-run] [--add-missing] [--replace]   # another chat's history (chat off first)
doz chat rooms | room NAME @MEMBER… | send ROOM TEXT | read ROOM [--last N] [--follow] [--with-log]   # as you, on your own socket
doz chat rooms [--gone]                         # each room and its members, then (closed: its workspace is finished) or (archived); --gone: the tombstones
doz chat room archive ROOM [--loose] [--dry-run] [--yes]       # its whole history copied into the store and verified, then read-only (owned rooms; --loose: one no workspace owns or links)
doz chat room rm ROOM [--loose] [--dry-run] [--yes --confirm ROOM]   # removed for good once its archived copy verifies (the name typed); a tombstone stays
doz chat room close ROOM --loose              # a loose room closed to new messages (still readable) — a workspace's rooms close at its finish
doz chat room open ROOM --loose               # opened again
doz chat read ROOM --since T [--until T] [--json]   # every message of a window, no cap, oldest first; an ask shows "ask #N · open" (or how it ended) above its text
doz chat ask ROOM QUESTION [--option ID=LABEL[::DESC]]… [--multi --min N --max N] [--no-free-text] [--decider NAME]… [--reason T] [--expires 2h|TIME] [--about JSON] [--questions FILE|-] [--wait] [--json]   # ask, as you; --wait: exit 0 decided, 10 declined, 11 expired, 12 withdrawn
doz chat decide ROOM ASK [ANSWER…] [--text WORDS] [--decline] [--answers JSON|-] [--json]   # ASK: #N, N or the start of its id; the answer an option's id, letter or label, or words
doz chat withdraw ROOM ASK                      # an ask you asked
doz chat asks [ROOM] [--json]                   # the open asks of your rooms: #N ROOM FROM AGE TITLE (deciders; expires in …)
doz chat export ROOM --to DIR [--since T] [--until T] [--json]   # ROOM.jsonl, attachments/, manifest.json — swept for tokens
```

Participants added or removed (one or a batch) and a replaced token are taken by the running chat server without a
restart: its pid and restart count stay, and a removed participant's token is refused at once (its waiting receive ends
with 401). A new participant is in no room until it is invited; a name removed and added again is back in the rooms it
was in. A port, a delivery or a webhook entry still restarts it. `T` is ISO 8601 (or a day), Unix seconds, or a time ago
(`30m`, `2h`, `7d`). `read --since` and `export` need the running chat server, which runs while the daemon does: with no
daemon they are refused, and nothing starts one. An export folder is new or empty, outside the store, 0700 with 0600
files; every file is swept before it is written — a live chat token is replaced by "[a chat token of NAME, removed by
doz]" and named with its fix, never its value.

You take part through your own socket in the store (no token for you exists); every agent has its own token and uses
the page port (`chat.page_port`, `/agent/…`) or the line port (`chat.line_port`). `chat.remote_listen` and
`chat.remote_agents` open both ports on this Mac's Tailscale address to the machines named — as agents with a token
only. The dashboard's Chat page acts as you; another browser of `doz ui --lan` gets chat only as `serve.chat`
(off | read | write, off by default) allows. An agent is changed with `doz agent`, never `doz chat`: `chat remove`,
`chat token` and `chat set` on an agent point to `doz agent retire`, `doz agent token --new` and `doz agent set --deliver`, and
`chat add` refuses an agent's name or a retired one. Exit codes: 0 ok · 1 failed · 2 no such participant or room · 4 already
exists · 6 chat is off or not ready · 64 usage.

### Agents

An agent is a lasting identity in chat: its program, its model and account, where it runs and how the chat server
reaches it, with a token of its own. `doz bot` is the earlier name of `doz agent`; it keeps working, with the same
subcommands, exit codes and `--json`.

```bash
doz agent new NAME --program P [--model M] [--isolation vm|fenced|unfenced|elsewhere] [--deliver inbox|poll|webhook] [--webhook-entry E] [--session S] [--skills a,b] [--instructions-file F|-] [--account A] [--avatar V] [--to-file F]
doz agent new NAME --from claude:ID|claude:self --no-fence [--where mac] [--keep|--no-keep] [--role R] [--session S] [--dry-run] [--now] [--timeout 60s] [--quiet-wait] [--wait|--no-wait] [--yes] [-- COMMAND]
doz agent new NAME --cancel                       # a move still waiting for its turn to end, cancelled
doz agent ls [--retired] [--json]                 # NAME  AGENT · MODEL  ISOLATION  REACHED  MANAGES (doz agent alone does the same)
doz agent show NAME [--instructions] [--json]     # its record, where its token is, its rooms (while chat runs), its instructions' size; --instructions: their text
doz agent set NAME [--model M] [--account A] [--avatar V] [--skills a,b] [--instructions-file F] [--isolation I] [--deliver D [--webhook-entry E | --session S]] [--to-file F]
doz agent retire NAME [--yes]                     # it leaves chat, its token is refused, its name stays with its old messages
doz agent adopt NAME --program P [flags] [--yes]  # an existing participant becomes an agent you keep: its token is replaced
doz agent token NAME [--new [--to-file F]]        # where its token is; --new replaces it
doz agent available [THING] [doz search's options]   # the programs an agent can run: the same listing and exit codes as doz search
```

`--from VENDOR:ID` makes (or binds) the agent from a conversation a program already holds — a Claude Code you started in a
terminal — and moves it into Dozable on this Mac: the same conversation, Remote Control session, name, folder, flags (but
`--resume ID`) and environment (but the terminal's own variables). It waits for the turn to end (a countdown, `--timeout`,
default `agent.move_timeout`; cancelled with nothing done at zero; `--now` refuses instead), ends the terminal's copy with
a hang-up (SIGTERM next; never SIGKILL — if it does not end, nothing starts), starts it as `@mac/NAME` and checks the
conversation. It is kept running by default (restarted when it dies, resumed at login as itself) when the caller may keep
it — you, an agent that runs as you, a trusted agent; otherwise moved unkept, the plan saying who may (`--keep` insists and
is refused below that, `--no-keep` opts out). A workspace or group whose manager names it binds the seat to its session
(nothing new started; resumed when it has ended). `--no-fence` is required; only `claude:` is supported, every other vendor is refused saying why. The plan is
shown and confirmed first (`--dry-run` shows it only; `--json` prints `AgentFromPlan`); the move is the daemon's — with no
terminal the command returns once accepted (`--no-wait`), and `doz agent show NAME` (`--json`: `move`) follows it. Exit
codes: 0 done or accepted · 2 no such conversation · 3 two holders, not idle with `--now`, the plan changed, cancelled · 4
the name is taken or retired · 5 not confirmed · 6 not possible here (the vendor, the place, the fence) · 64 usage.

`--program` is also `--agent`, its earlier name. `--isolation` is `fenced` unless given; `unfenced` only when named, and it
shows as "acts as you" wherever it shows. An agent that runs on this Mac (vm, fenced, unfenced) has its token kept in your
login keychain — one item per agent — and never shown: `--to-file` is for an agent elsewhere, whose token is shown once on
a terminal or written to a new file only you can read, and never kept. No option takes a token; no `--json` carries one.
Moving an agent to or from elsewhere replaces its token. `--deliver` is `poll` unless given (`inbox` for a Claude Code
agent; `webhook` needs `doz chat webhook set NAME` next). With chat off, a new agent takes part once chat is on. A held
agent's change is refused where the login keychain is locked. `retire` and `adopt` ask first; `--yes` is required with
`--json` or with no terminal. A retired name is never taken again (`agent new`, `agent adopt`, `chat add`). `ls` and `show`
answer from the store without starting the daemon; `doz agent show NAME` for a program rather than an agent you keep
(`doz agent show claude-code`) says so and points to `doz agent available NAME --details` (exit 2). Exit codes: 0 ok · 2
not found · 4 already exists, or a retired name · 6 the daemon or the keychain unavailable · 64 usage (a missing `--yes`
included). `doz agent ls --json` prints the agents you keep (`{"bots": [...]}`); before 0.60.11 the hidden `doz agent ls`
printed `doz search`'s listing. When an agent running in a started workspace gets new instructions, a new model or a new
account, the daemon says so as you in that workspace's main room ("mira's instructions changed; they apply from mira's
next session") — its running session keeps what it started with.

### Permissions: what agents may do

What an agent may do in Dozable — not to be confused with `doz net permissions`, which is what a sandbox's network may
reach. One list of permissions (`workspace.read`, `agent.start`, `agent.stop`, `worker.start`, `worker.stop`,
`isolation.unfenced`, `net.allow`, `secret.use`, `keychain.use`, `folder.read`, `folder.write`, `delete`, `room.manage`,
`chat.read`, `chat.post`, `chat.decide`, `workspace.sleep`, `workspace.finish`, `run.open`, `run.finish`, `workspace.archive`, `workspace.delete`,
`bot.manage`, `grant.give`, `spend`, `sudo`), each answered `allow`, `ask` or `never`. A role bundles answers (`manager`,
`worker`, `member`, `decider`, `admin`, and the presets `cautious-manager` and `trusted-manager`); an agent's role in a
workspace is the one the workspace's record gives it ("worker (from the workspace)") — nothing is written for it. A grant
gives a role, or one permission's answer, in exactly one scope. A ceiling — this Mac's, an agent's, a workspace's, and
Dozable's own above them all (another workspace, Dozable's settings, a new account, key or token, the ceilings
themselves) — is the most an agent may ever get.

```bash
doz permissions show [W] [--agent A | --bot B | --mac] [--roles] [--json]   # each permission's answer, its source (role, ✎ grant, ▲ ceiling, default) and ENFORCED
doz permissions grant SUBJECT ROLE | PERM=allow|ask|never … (--in W | --room W/R | --group G | --everywhere) [--until DATE] [--request-id ID]
doz permissions revoke SUBJECT ROLE|PERM … [--in W | --room W/R | --everywhere]
doz permissions ceiling (--mac | --in W | --bot B) [PERM=ask|never …] [--clear PERM]   # no PERM: the ceiling as it is
doz why AGENT PERM [--in W] [--room R] [--json]   # the five steps, and what decided (also: doz permissions why)
doz grant SUBJECT …                               # = doz permissions grant (doz grant give …)
doz grant ls | why | revoke …                     # = doz permissions show | why | revoke
doz agent ceiling NAME [PERM=ask|never …] [--clear PERM]   # = doz permissions ceiling --bot NAME
```

SUBJECT is an agent of the workspace or one you keep by its name, `bot:NAME`, `agent:W/NAME`, or `role:ROLE` (every agent with
that role in the scope). How an answer is found: (1) any never wins — a ceiling's, or your explicit never in any scope that
applies; (2) a permission grant, the most specific scope first (room > workspace > workspace group > everywhere; within one, the agent > the
agent you keep it is > a role); (3) the roles in the most specific scope that has any, combined to the more permissive answer; (4) nothing
says anything: ask (`sudo` and `isolation.unfenced` fail closed: never; an unknown permission: ask); (5) the strictest
ceiling caps it (an ask ceiling turns allow into ask). A grant `--until` a date ends then and stays listed "ended DATE".
Refused: an unknown permission (with the list), the `owner` role (yours, never an agent's), `admin` anywhere but
`--everywhere`, `chat.decide` (deciders are made in chat, by you only), a role the workspace's record gives (change the
workspace), two scopes at once, a `--until` in the past. Every change is one line of `<store>/grants/log.jsonl` by `you`
(and of the workspace's log for a workspace's grant); the everywhere grants and this Mac's ceiling are
`<store>/grants/grants.json`, a workspace's in its `workspace.json`, an agent's ceiling in `bots.json`.

**Permissions constrain agents, never you**: nothing you run is ever checked against them. They are enforced where an agent
reaches Dozable — the run journal and the work description, through dozchat with its own chat token; `show`'s ENFORCED
column says "yes — through dozchat" for those permissions, "not yet — an agent reaches only the journal and the work
description" for every other (or "promise — acts as you" for an unfenced agent). `show` and `why` answer from the store and never start the daemon. Exit codes: 0 ok · 2 not found · 6
the daemon unavailable · 64 usage. The daemon checks an agent's request at its door; the hidden `--as W/AGENT` makes a
command's requests as that agent would (a preview and test path on your own socket — it only narrows): one its permissions
do not allow is refused with exit 9, not permitted ("worker.start for mira in demo would ask; Asks come later" — Asks come
later; or "… is never: " and what decided), then who may — you, a superadmin, or an agent granted it, with the grant command.

### Workspaces

A workspace is an environment set up for getting work done: its agents, its rooms, the brief that says what the work is
for, and any folders it works on (usually projects). Work starts only once it is fully set up.

```bash
doz workspace new [NAME] [--brief TEXT|- | --prompt-file F|-] [--preset blank|remotion-video] [--worker TASK]… [--ref PATH|URL]…
                  [--new-folder] [--folder DIR[:ro|:rw]]… [--room EXISTING | --no-room | --room-name R] [--invite NAME]…
                  [--from-project] [--adopt AGENT]… [--manager AGENT [--manager-isolation fenced|sandbox|unfenced]]
                  [--worker-isolation fenced|sandbox] [--network locked|standard|open] [--site HOST]… [--dry-run] [--start]
                  [--request-id ID]                # no NAME: the next free workspaceN; the description optional; vm = sandbox
doz workspace new [NAME] --template ID [--manager AGENT] [--folder DIR] [--yes]   # from a workspace template: its files in ~/doz-workspaces/NAME, set up and started
doz workspace templates [ID] [--files] [--json]  # the workspace templates doz carries (solo, solo-sandbox, build-review, fix-it, video)
doz workspace create NAME …                     # an alias of new: the same flags, the same answer
doz workspace ls [--loose] [--json]             # NAME  STATE  AGENTS  ROOM ("idle · you · manager mira (fenced)"), then the loose agents
doz workspace show W [--brief] [--json]         # its brief, folders, room and agents
doz workspace show W --can-do [--agent A]       # what each agent can do: isolation and control, folders, network, secrets by name, its room — live or at the next start
doz workspace show W --network [--agent A]      # what it can reach and hold: each agent's network, what it was refused lately, this Mac's ports, secrets held (by name), accounts
doz workspace show W --folders                  # its folders, the files changed since the start (never a program run there), restore points
doz workspace show W --space [--json]           # the space file that defines it: up or down, its run, its brief; the file's size and sha256 (--json: its text too)
doz workspace start W                           # the set-up check, the brief posted as your first message (once), the manager started
doz workspace stop W [--dry-run] [--yes] [--if-plan SHA]      # everything stops: every agent's process ends (stopped, not asleep); nothing removed (asks [y/N])
doz workspace manager stop W                    # the manager alone ended; its record, conversation and room kept; workers run on
doz workspace sleep W [--dry-run] [--yes] [--if-plan SHA]     # every agent asleep: a sandbox hibernated, a session ended (its conversation kept)
doz workspace wake W [--dry-run] [--yes] [--if-plan SHA]      # back in the same sandboxes and conversations
doz workspace finish W [--no-archive] [--dry-run] [--yes] [--if-plan SHA]    # everything stops; the run archived; says what it removed and kept (standing: nothing removed) (asks [y/N])
doz workspace run W [GOAL] [--source KIND[:REF]] [--follows RUN] [--no-start]   # a new run (one at a time: run-open, exit 3): the goal (else the brief) posted, the agents started
doz workspace retro W [RUN] --propose --addendum TEXT  # a proposal to add TEXT to the work description (from RUN, default the last); you are asked in its room
doz workspace decide W PROPOSAL apply|decline    # decide a proposal (once: proposal-decided, exit 3); its Ask closes with the outcome
doz workspace proposals W [--json]               # its proposals: open, applied or declined, and how
doz workspace journal W [RUN] [--json]           # a run's journal (the open run by default): its entries in order, corrected ones marked
doz workspace journal W add KIND [TEXT] [--data JSON] [--ref R]… [--attach FILE]… [--attach-ref FILE]… [--supersedes N]   # an entry in the open run
doz workspace journal W --follow [--after-wseq N | --after RUN#SEQ] [--until-finish] [--json]   # the workspace's lines as they happen (needs the daemon)
doz workspace wait W --for journal.KIND [--after RUN#SEQ] [--timeout S]   # until such an entry is written (one already there counts); 124 on the timeout
doz workspace feeds W [--json]                     # its feeds and where each one's notices go (the room, the manager, you, off)
doz workspace feeds W --dry-run --kind K --severity S   # where one notice would go; posts nothing
doz workspace feeds W --emit KIND [--severity S] [--dedupe KEY] [--to NAME|owner] [--text T] [--action-command C]   # a notice from the test feed
doz workspace wait W --for ready [--timeout S]  # until every agent of the workspace is running
doz workspace reopen W [--no-start] [--dry-run] [--if-plan SHA]   # the old name of run (--dry-run / --if-plan: reopen's plan, nothing started)
doz workspace archive W [--remove-sandboxes [--no-keep-templates]] [--no-archive] [--dry-run] [--yes] [--if-plan SHA]   # rooms read-only, anonymous workers retired (the name typed)
doz workspace restore W [--dry-run] [--if-plan SHA]           # archived → finished, its rooms writable again
doz workspace delete W [--remove-sandboxes [--no-keep-templates]] [--bin-folders] [--dry-run] [--yes] [--if-plan SHA]   # finished or archived only (the name typed)
doz workspace adopt W SANDBOX|@mac/SESSION [--as NAME] [--no-token] [--request-id ID]   # as a worker; its sessions get its chat token
doz workspace release W AGENT                   # loose again
doz workspace edit W [--prompt-file F] [--add-ref X]… [--remove-ref X]… [--add-folder DIR[:ro]]… [--remove-folder DIR]… [--make-room]
                  [--manager AGENT [--manager-isolation fenced|vm|unfenced] | --no-manager] [--if-brief SHA256]
                  [--keep-agent NAME]… [--no-keep-agent NAME]…   # an agent on this Mac kept running (restarted when it dies), or no longer
doz workspace edit W --space-file F|- --if-match SHA256   # save over the space file it was made from, only if it is still the one you read; never applied (up applies it)
doz workspace edit W --addendum TEXT [--run RUN]  # add TEXT to the work description directly — no proposal, no Ask
doz workspace log W [--since T]                 # what happened and who did it (T: ISO 8601, or 30m, 2h, 3d)
doz workspace log W --limit N [--before I]      # one page, the newest N (1–500); --before the page's first: the page before (--json: first, more)
doz workspace rename W NEW                      # its room keeps its own name
doz workspace runs W [--json]                   # its runs: each run to its finish, its goal and source, its archive's status and size, the timesheet's totals
doz workspace runs W --archive RUN              # a closed run's archive written again (when it could not be written at its finish)
doz workspace runs W --frames RUN [--json]      # a space's run in frames: its state each time it changed (never a message), its archive checked now
doz workspace plan [-f FILE] [--profile P]… [--json]  # what up would do with a space file: the steps, what down will do, the summary (every risky setting with its file:line)
doz workspace up [-f FILE] [--profile P]… [--yes] [--no-run] [--dry-run] [--json]  # set it up from the file: the plan, every unfenced agent confirmed on the terminal, then each step (a new run when none is open; --no-run: none)
doz workspace down [W] [-f FILE] [--purge] [--no-archive] [--yes] [--dry-run] [--if-plan SHA] [--json]  # the same as finish, for every workspace; a runs space removes what the run made (archived and hash-checked first); --purge: what persists too (a workspace made without a space file: its lasting identities retired, their kept memory removed after its copy); --json: kind WorkspaceFinish, removed, kept, purged, archive
doz workspace config [FILE] [--profile P]… [--json]    # a space file merged (its defaults files, the file, its override, ${VAR}), each value with its source
doz workspace state W [--json]                  # any workspace now: each thing's state and each agent's condition (a space workspace: beside its file), what waits for you, the sha; --json: kind WorkspaceState, schema 1, agents.NAME.condition, identities[] {name, lifetime, memory, token.issuedAt}, sessions[] {identity, place, state, since}
doz workspace doc W [--json]                    # any workspace's document: what should exist, as a space/3.2 file (YAML); --json: kind Document, schema 1, document.lives always present
doz workspace doc W --write FILE [--force]      # the document written as a space file you keep (under your home; never the store, ~/.claude or ~/Library) — nothing applied
doz space plan|up|down|config …                 # the same: doz space is the space-file commands under a shorter name
```

### Workspace groups

Several workspaces run side by side under one group manager. A group refers to its members and never owns them: adding or
removing a workspace never starts, stops or changes it, and a workspace is in one group at a time (a group and a workspace
never share a name). The group manager is an agent you keep (`doz agent new NAME`, Fenced unless you choose otherwise, or
one made from a conversation you already run, `doz agent new NAME --from claude:ID` — its session and Remote Control are
left as they are). It belongs to none of the workspaces: it holds a **seat** in each member — it is in the member's main room and reads
it (the Agents feed is posted there), it may read the member and its journal and post there, and it asks before it starts
or ends anything (the `group-manager` role). A member with no manager of its own reports to the group manager (the seat
holds the `manager` role there too, and notices for "manager" reach it). The group room, named after the group, holds the
group manager, each member's manager and you.

```
doz group new G [--manager AGENT] [--folder DIR] [--yes] [W …]   # the group, its manager and first members; a No-fence manager acts as you: confirmed, or --yes
doz group ls [--json]                             # each group: its manager, members and room
doz group show G [--json]                         # its manager (how it runs, and its role apart: "no superadmin"), each member and who watches it
                                                  # ("isodiag (its manager)", "gm (the group manager — town has no manager)"), the seats, the room,
                                                  # its services and schedules
doz group add G W …                               # members added: the group manager invited to each main room (a seat)
doz group remove G W …                            # members taken out: the seat goes, nothing else of the workspace changes
doz group start G [--yes]                         # the group manager run: a kept session on this Mac in the group's folder (bound, not
                                                  # started, when it already runs); group new/add never start anything
doz group stop G                                  # a person's stop, never a crash: not kept until the next start
doz group edit G --defaults FILE | --clear-defaults   # shared defaults: the lowest layer of each member's plan at its next up
doz helper promote W NAME --directs A,B           # NAME directs those helpers (records only; nothing restarts); doz helper demote W NAME
doz group split G W --lead NAME [--helpers A,B] --as NEW [--dry-run | --if-plan SHA | --yes]
                                                  # the lead and its helpers become NEW, a member it manages: the same sessions,
                                                  # conversations and tokens; invited to #NEW; their grants moved; the plan first
doz group rm G [--release-members]                # the group gone (its room stays, with its history); its members are untouched
doz permissions grant NAME ROLE --group G         # a grant in every member; one in a workspace or a room overrides it
doz service add NAME --group G --folder DIR -- COMMAND …   # the group's own service: Fenced unless named, from the group's own
                                                  # folder or a member's folder (any other refused, saying why); it outlives any member
doz schedule add NAME --group G --to MANAGER (--every … | --at …) (--prompt … | --prompt-file …)
                                                  # a prompt typed into the group manager (its own session on this Mac) when
                                                  # due and it is idle — the same rules as any schedule
```

A grant on a group sits between everywhere and a workspace: `room > workspace > group > everywhere`. For a No-fence group
manager the role is recorded and shown, never enforced (it uses your socket as you). Making an agent trusted
(`superadmin`) stays yours: an agent's own token never does it; an agent that runs as you is you to Dozable, so it is
allowed while `trust.agents_act_as_you` is on — and recorded as given by that agent for you, never as plainly yours.
Exit codes: 0 ok · 2 not found · 3 it still has members, a service or a schedule · 4 exists (a second group, a group that
exists) · 6 the daemon unavailable · 64 usage · 65 a name that can't be a group's.

### Services

```
doz service add NAME --in W|--group G|--mac --folder DIR [--port N] [--health http:/PATH|tcp|command:CMD] [--tailnet HTTPS_PORT]
                [--secret-file FILE]… [--env-file VAR=FILE]… [--no-fence [--yes]] [--no-start] -- COMMAND …
                                                 # a program the daemon keeps running from a folder of its owner, Fenced unless named;
                                                 # a port another program or service holds is refused, naming it
doz service add NAME --in W|--mac --launchd LABEL [--port N]   # a program launchd already runs: shown as managed elsewhere, never started or stopped
doz service ls [--in W | --group G] [--json]     # each service: owner, state, port, health, Fenced or No fence, the folder it runs from
doz service show NAME [--json]                   # one in full: what it runs (a secret is a file's path or a variable's name, never its value), where it starts
doz service logs NAME [-n N] [--follow]          # what it printed: the last lines on its screen; --follow keeps printing what is new
doz service start|stop NAME                      # a person's start (the restart count starts again) or stop (never a crash: not restarted until started)
doz service pause NAME --for 10m                 # a deploy window: nothing restarts it meanwhile; after it, started if it is not running
doz service rm NAME                              # stopped, its tailnet mapping cleared, forgotten
```

### Schedules

```
doz schedule add NAME --in W|--group G|--mac --to AGENT (--every 15m | --at ":04,:19,:34,:49" | --at "09:00,17:30")
                 (--prompt TEXT | --prompt-file FILE) [--quiet-hours 20:00-06:00] [--zone Area/City]
                                                 # a prompt the daemon types into the agent (a workspace's, or a session on this Mac) when due
                                                 # and it is idle; sends due while it works collapse to one; quiet hours and --at in its zone
doz schedule ls [--in W | --group G] [--json]                # each schedule: owner, agent, when, quiet hours, zone (this Mac's when none), next, last outcome
doz schedule show NAME [--json]                  # one in full, with its last outcomes (delivered, collapsed, skipped-busy, skipped-quiet, agent-down, prompt-missing)
doz schedule edit NAME [--to A] [--every … | --at …] [--prompt … | --prompt-file …] [--quiet-hours … | --no-quiet-hours] [--zone …]
                                                 # changed; used at its next send, nothing restarted
doz schedule pause|resume NAME                   # nothing sent until resumed; a resume starts from now
doz schedule run-now NAME                        # sent now: quiet hours and a pause do not hold it, the agent being idle does
doz schedule rm NAME                             # forgotten
```

`doc W` (`workspace-doc`) answers for every workspace and starts no daemon: a workspace made with `new` or the dashboard's
wizard has its document generated from its record (`from: record`, `x-dozable.lifetime: standing`) — its brief, folders (the main
one marked), agents (a manager or a worker from an agent as `external: {bot}`, an adopted session as `external: {session}`,
an adopted sandbox as `external: {sandbox}`, a worker as an owned agent whose task is its `prompt`), rooms
(owned, or linked by their full name) and defaults; one made from a space file has the file as its last `up` merged it,
with what was added or adopted since (`from: space-file`) and its lifetime as written — `runs` when it says none. It never
holds a secret's value (a reference only), a grant or the workspace's phase. It is a `doz: space/3.1` document, its
lifetime always said under `x-dozable` (not a key of the format yet), like any other key the format does not carry yet
(docs/engineering/workspace-model.md). `--json` is `{kind: "Document", schema: 1, workspace, from, document, notes?}` —
`document.x-dozable.lifetime` always present (never a top-level `document.lifetime`),
`document.doz` `space/3.1`; `notes` names what the document cannot say yet. `--write FILE` writes the
YAML by temp-and-rename, no link in its path; exit 4 (`already-exists`) when FILE exists and `--force` is not given, 65
(`invalid-value`) for a place it may not write; 2 for no such workspace.

Space files (`NAME.workspace.yaml`, the format `space/3` or `space/3.1` — space/3 with `brief: {text}` / `{file}`, `about`
(`about.title` in place of the top-level `title:`, which still reads with a note), `layout`, `network`, a folder's `main`
and an agent's `restart`, `network` and `external: {sandbox}` first-class; the lifetime stays under `x-dozable` in either
version, never required, and a top-level `lifetime:` in a 3.1 file is 65; a 3.1 key under `doz: space/3` is 65 naming the
fix, the version line; their `x-dozable` form is read for one release, each use a note): without `-f`/FILE, the one `*.workspace.yaml` in this folder — a `*.space.yaml`, the older name, is read
too, forever; for one NAME with both, `NAME.workspace.yaml` is read and the other ignored, a warning saying so (in `--json`, a
problem of severity `warning`) — (two or more names: exit 64, naming them). The CLI reads the file, every `extends:` defaults file, `NAME.workspace.override.yaml` and `${VAR}` (the
environment, then the `.env` beside it); the daemon receives one merged document with each place's origin and the sources'
sha256 (`workspace-up-plan`, at most 256 KiB) and never opens a file. Every problem is printed at once as `file:line`, the
message and a hint; an error exits 2 and nothing is done. `plan` and `up --dry-run` answer in-process with no daemon
(`factsKnown` false: what only a running daemon knows is "not known") and change nothing. Exit codes: 0 up could run ·
2 a problem in the file or an external thing missing · 3 chat off or the workspace archived · 4 a workspace of that name
made without a space file, or an agent live elsewhere · 7 not in this version (an owned service, a preset other than standard
or bypass, secrets for an owned agent) · 64 usage.

`state W` (`workspace-state`, a workspace made from a space file) lists each agent, chat member, service, sandbox, folder and
room the file declares with its state now — `gone` is a run's thing that down removed, as it should be; `missing` one that
should be there and is not (drift) —, what the workspace or the chat server holds named like the space but not in the file,
and what waits for you (a permission prompt, a failed sandbox, an up that stopped at a failure); never a chat message's
text. It is built from the merged spec `up` recorded, never the file. With no daemon running none is started and every
state is "not known". `--json` is the document the dashboard's space view reads (`SpaceState` version 1): its `sha` covers
everything but `sha` and `observedAt`, so the same facts give the same sha. Exit 2: not a workspace, or not made from a
space file.

`show W --space` names the space file the workspace was made from and, read now under the brief's rules (no link, a
regular file of yours under your home), its size and sha256 (`--json`: its `path`, `text`, `sha256`, `bytes`). `edit W
--space-file F|- --if-match SHA256` saves F over that file — always the one the workspace records, never another path —
only while it is still the one whose sha256 you read; changed since: nothing is written (exit 3). Saving never applies
it: `doz workspace up -f FILE` does. The text must start with `doz: space/3`. `runs W --frames RUN` shows a space's run
as it went: its state each time it changed (recorded by the daemon on events — a program's status, a sandbox's phase,
a change of the workspace — never on a timer, and never a message), at most 2,000 frames or 16 MiB a run (then only the
last state is kept after it), with its archive checked now once the run is down; a run from before frames were kept shows
its last state. These three answer with no daemon running and start none.

`show --can-do`, `--network` and `--folders` answer from the store when no daemon runs and start none (what each agent was
refused lately is then "not known"); `--json` adds `reach` or `folders` to `show`'s answer. Nothing they print is a secret: a
held secret is its name, where it goes and (one given with `--secret`) a fingerprint — a chat token's never. What changed in a
folder is found by a bounded look at file times — never by running anything there, git included — and says which folder, never
which agent; a deletion is not seen.

The first `--folder` is the main one; folders are optional (`--from-project` reads the project file in the main folder,
so it needs one). With chat on, `new` makes a room named after the workspace (refused when one exists — `--room NAME`
links it instead); nothing is posted in it until the work starts. `ls`, `show` and `log` answer from the store without
starting the daemon. A sandbox or session is in one workspace at most; `doz rename` and `doz rm` of a sandbox carry its
workspace's record along. `doz ls --json` and `doz sessions NAME|@mac --json` carry `workspace` on an adopted one.
`doz workspace ls --json` carries each workspace's `folders`, its `places` (where its agents that have not ended run, as
you type them: `wsa`, `@mac/wsu`), `space` (`{file, up}` — the space file that made it and whether it is up; absent for
one made without a file), `lastAt` (when its log's last line was written; absent with no log) and, from a running daemon, `working` (the agents whose program is working now); `show
--json` carries each agent's `startedBy` (`you` or `doz`), a sandbox place's `session` (a worker sharing a sandbox) and
its `activity` (`working`, `idle`, `blocked` or `error`) while it runs — `working` and `activity` from what the daemon
already knows, absent when answered with no daemon; the text is unchanged. Exit
codes: 0 ok · 2 not found · 3 archived, not fully set up, its manager running, or its brief changed since `--if-brief` ·
4 already exists, already in a workspace, or the agent already runs in another live workspace · 6 the daemon or chat
unavailable · 64 usage.

**Making one: the dry run.** `--dry-run` shows what `new` would make — a few lines (its brief, folders, room, manager,
new workers' isolation, network) — every refusal at once ("It cannot be made yet:"), what `doz workspace start` would
still need once it is made ("Before it can start:", each with its fix: the brief, the room, a folder, the manager's agent),
and the commands that make it: `doz workspace new … --prompt-file - <<'DOZ_BRIEF_…'` with the brief as a heredoc (the
delimiter never appears in the text; with `--start` also `doz workspace start NAME`). Nothing is written, no room is
made, the keychain is not read (a locked one shows only at the start) and no daemon is started: with none running, chat
is judged from its setting and whether a room of that name exists is checked when it is made. It exits 0 when nothing is
refused, else with `new`'s exit code; `--json` prints the plan (`refusals`, `refusalCode`, `gaps` — each `{item, why,
fix}` —, `notes`, `lines`, `commands`, `startCommand`, `presets`). The dashboard's New workspace wizard asks the same
question (`workspace-plan`). `--new-folder` makes the empty folder `<defaults.projects_dir>/NAME` (`~/doz-workspaces/NAME`)
0700 and makes it the main folder — offered, never forced: with no folder the manager works there anyway.
`--worker-isolation` is where new workers run by default (`fenced`, or `vm`; never unfenced by default — a worker is
unfenced only when `doz worker add … --isolation unfenced` names it), recorded as `defaults.isolation`; `--network` is the
workspace's network preset (`defaults.network`; locked unless given), and the room is always added; `--site HOST`
(repeatable, at most 16; a host name or `*.domain`, no port) adds a site every agent it starts may reach on top of the
preset (`defaults.sites`; a preset's own sites join them). `--from-project` fills
the preset in from the main folder's `doz_project.yaml` (never written back); a `--network` that differs is refused.
`--start` is `new` and then `doz workspace start NAME` — two requests: a refused start leaves the workspace made and
setting up, with its gaps. While a workspace is setting up, `show` (and `--json`'s `gaps`) lists what its start would
still need, without reading the keychain.

**One command: `--brief`, `--preset`, `--worker`.** The brief is exactly one of `--brief TEXT` (as given), `--brief -`
(standard input, its trailing line breaks dropped) and `--prompt-file F|-` (as it is); both: exit 65; neither: exit 64.
`show W --brief --json` gives it back as `briefText`. `--preset P` is one of the dry run's `presets` (`remotion-video`,
`swift-tests`, `mac-admin`, `research`, `blank`): it fills the manager's isolation (with `--manager`), new workers'
isolation, the network and its sites (`remotion-video`: `remotion.media`, where a render downloads Remotion's browser)
and, for `research`, read-only folders — only where no flag (and no `--from-project`) gave a value;
another name exits 65 `invalid-value`, its message naming the presets, and nothing is made. `--worker TASK` (repeatable, at
most 16, each at most 16 KiB) declares a worker: recorded on the workspace (`declaredWorkers`, each `{name, task,
declaredAt}`, named the first free `botN` then), logged `worker-declared`, listed by `doz worker ls W --json` in `agents`
with its `task`, `condition: "not-started"` and `declared: true`, and by `workspace state W --json` as `not-started`.
Declaring needs no chat or room (only `--no-room` with `--worker` is refused, 65); with chat off the set-up check has the
gap "its declared worker needs chat", so the start refuses (exit 3) as it does for a manager, and the worker stays declared. `doz workspace start W` starts each after the
manager, as `doz worker add W NAME --task TASK` would, with the workspace's default isolation (its name taken since: the
next free `botN`); the answer's `workers` names those started, a `notes` line each one that did not (it stays declared;
the next start tries again). The dry run's lines name each declared worker and its commands carry the `--worker` flags.
New in these answers, additively: `kind` and `schema` — `Workspace` (show, new and every change), `WorkspaceStarted`
(start), `WorkerListing` (`worker ls`), each schema 1; `worker ls`'s rows also carry each agent's `condition`.

**Retrying safely: `--request-id ID`.** `workspace new`, `worker add`, `workspace adopt` and `permissions grant` take an id
of yours for the request (1–128 of `A-Z a-z 0-9 . _ : -`; anything else exits 65 `invalid-value`). The daemon keeps each
id with a fingerprint of the request's arguments (a sha256 per field — never a value) and its first successful answer, for
24 hours, in `<store>/requests/` (one 0600 file per id, kept across a daemon restart; expired ones pruned, at most 1,000).
The same command again with the same id and arguments answers that first answer with `"replayed": true` added (exit 0)
and does nothing again; the same id with other arguments exits 3, `request-id-reused`, the message naming what differs
(`--brief`, `NAME`), never its value. A first try that failed is not kept: a retry runs for real. Ids are per command (`r-1`
for `new` and `r-1` for `worker add` are two), and two requests with one id at once never both run (the second waits and
is answered the first's answer). `grant --until 2h` is compared as typed. `--start` with `--request-id` covers the `new`
only. An older daemon ignores the id.

**Editing the brief.** While the workspace is setting up, `edit --prompt-file` only replaces the brief (the start posts
it). Once the work has started, each new brief is also announced in the main room as **your message** — "I edited the
work:" and the new text with its references — and logged (`edited the work`, `announced the edit in ROOM`); with chat off
the edit is kept and says "not announced: chat is off". `--if-brief SHA256` changes it only if the brief is still the one
whose sha256 you read (`doz workspace show W --json`, `brief.sha256`); otherwise nothing is written ("changed since you
opened it", exit 3). The log names each action in words (`doz workspace log W`); `doz chat read ROOM --with-log` shows the
log of the workspace the room belongs to among its messages, by time — an entry naming a room only in that room, the rest
in the main room; never posted (with `--follow`, the first page only; not with `--json`).

**The manager.** `--manager AGENT` records one agent as the workspace's manager — nothing is posted or started.
Its isolation is **fenced** on this Mac by default, **vm** (a micro VM named after the workspace) when you say so or the
agent's default is vm, and **unfenced** only when named with `--manager-isolation unfenced`: it then acts as you, and
`show`, `ls` and `--json` (`actsAsYou: true`) say so. An agent elsewhere is refused (it runs on its own machine), and so is a
retired one. `edit --manager` replaces it and `--no-manager` removes it, neither while it runs.

`doz workspace start W` runs **the set-up check** first and refuses, listing every gap with its fix, until the brief is
there, the room exists (with chat on — a manager needs chat), every folder and adopted agent's place is there, and its
manager's agent is ready: its token held by Dozable and readable, reached by polling (a fenced or VM manager is refused
for inbox — `doz agent set AGENT --deliver poll` — and any manager for webhook), its program Claude Code or Codex (on
this Mac's PATH unless it runs in a VM), and no other session or sandbox of its name. Then the agent is invited to the
main room, the brief (and its references) is posted as **your first message** — once: a start after a stop never posts
it again — and the manager is started with a first prompt telling it to read its START file (who it is, its room, how
to use `dozchat`, its skills and instructions, the brief). Its token never appears in an argument, a record, a log or
`--json`: a fenced or VM manager holds a placeholder the proxy swaps (`CHAT_TOKEN`, and a file named by
`CHAT_TOKEN_FILE`); an unfenced one reads a 0600 file in a 0700 folder under your temp folder, deleted at stop. For now
an agent runs in one live workspace at a time: starting a second is refused ("mira already manages launch-video, which is
running…"). `doz workspace manager stop W` ends the manager alone and keeps its conversation; the next start resumes it
(`doz workspace stop W` stops every agent). With no
manager, `start` posts the brief and you drive. `doz agent ls` shows what each agent manages ("demo (running)").

**Workers.** A worker is an agent brought up in a started workspace to do one task.

```bash
doz worker add W [NAME] --task "…" [--agent claude-code|codex] [--isolation fenced|vm|unfenced] [--sandbox X] [--session S]
               [--cpus N --memory M] [--from-agent AGENT] [--room LABEL]… [--allow-tool T]… [--keep] [--dry-run] [--request-id ID]
               # --keep: its program on this Mac is restarted when it dies, never when it is quiet (not with --isolation sandbox)
doz worker ls W [--all] [--json]                # NAME  ROLE  LIFETIME  BOT  PLACE  ISOLATION  CONTROL  NETWORK  STATE  TASK — every agent
doz worker ls W --health [--json]               # each agent's health, problems first: state, kept, restarts, its conversation, the fix (read-only)
doz worker answer W NAME trust|bypass|continue  # answer only the question its Claude screen shows (its folder, bypass, its security notes) — never automatic
doz worker status W NAME [--json]               # one agent's health: state, kept, restarts and last exit, its last line, what was lost, its conversation id and display name, what it waits for and why, the fix — the manager's or the owner's, with the exact command
doz worker end W NAME [--rm]                    # its session (or its own sandbox) ends; the run's identity leaves chat, a lasting one is kept
doz worker reset W NAME [--yes]                 # a lasting identity's kept memory cleared (refused while its session runs)
```

**Identities and sessions.** Every agent is an identity (who it is: name, role, kind, its participant or the agent you keep it is, its token by
reference, its memory, who owns it) and, while it runs, a session (its program in a place). `add W NAME` makes a
**lasting** identity of the workspace (`lifetime: workspace`): `end` ends its session and keeps it — a member of its
rooms, with its memory, its token revoked — and `add W NAME` again brings it back as itself (its id, its participant with a
new token, its memory). `add W --task …` with no NAME, and a worker declared at `new`, makes one of the **run**
(`lifetime: run`): it goes with its session, and at the run's finish. A daemon-made token is new at each start
(`workspace start`, `run`, a wake of a stopped session) and revoked at `down`; one you take with `doz chat token NAME
--new` is yours (never replaced by Dozable). Memory: a lasting identity's fenced session's memory is kept in the store when
its session stops, sleeps or ends and seeded into its next fenced session; only `worker reset W NAME --yes` or `workspace
down W --purge` (after its copy in the store's archive verifies) removes it. `add --json` answers `identity: {name, id,
role, kind, lifetime, bot, place, memory: {present, files, bytes, path}, token: {issuedAt, revokedAt, heldBy}, hasSession}`;
`ls --json` and `workspace show --json` carry `identities` and each agent's `lifetime`.

`add` is refused while the workspace is setting up ("W is still setting up — doz workspace start W first", or declare it at
`doz workspace new --worker TASK`), finished,
archived or starting, and without chat ("a worker needs chat — doz chat on"). It joins the main room (and each room named
with `--room`, by its label) and is started with a first prompt telling it to read its START file: who it is and its task,
its room, who directs it (the manager when one runs, else you), how to use `dozchat`, its skills (`chat-worker`,
`chat-room-member`, an agent's own), an agent's instructions, what it can do where it runs, and the task in full; it says in the
room that it is up. Dozable posts nothing there. With no NAME it is the run's — the first free `botN`, a participant that
polls, gone at its end — and `--from-agent AGENT` makes it that agent (`--from-bot` is its earlier name) (its name, token, skills and instructions; `--agent` and
another NAME are refused). A NAME that is an agent's, a participant's or a live worker's is refused.

It runs in the narrowest place unless you say otherwise: **fenced** on this Mac by default, as the session `W-NAME`
(`--session S` names it); **vm** — a sandbox of its own, `W-NAME`, made with the workspace's main folder, `--cpus` and
`--memory` — when you say so or the workspace's or the agent's default is vm; **in a sandbox of the workspace** that runs
(`--sandbox X`: an adopted agent's or another worker's, never the manager's; its page port must already be open to it —
`doz net allow X host:PORT` — and it holds at most four secrets), where it is a participant of its own but shares X:
workers there can read each other's placeholders; **unfenced** only with `--isolation unfenced` — it then acts as you, and
`ls` and `--json` say so. It works in the workspace's main folder (else `<projects_dir>/W/NAME`); its network is the
workspace's default, else locked; it reaches only the chat server's page port of this Mac, opens no URL and copies to no
clipboard. A fenced Claude Code worker may use only `dozchat` without asking; `--allow-tool T` adds a tool (fenced Claude
Code only). Refused together: `--cpus`/`--memory` without vm, `--sandbox` with `--isolation`, `--cpus` or `--session`.

Its token never appears in an argument, a record, a log or `--json`: an anonymous worker's is made by the daemon and held
only as a launch secret of its place (an agent's stays in its own keychain item); a fenced or VM worker holds a placeholder
(`CHAT_TOKEN`, and a file named by `CHAT_TOKEN_FILE`; in a shared sandbox its own pair, `CHAT_TOKEN_<NAME>`, given to its
session as `CHAT_TOKEN`); an unfenced one reads a 0600 file in a 0700 folder under your temp folder. For now an agent runs in
one live workspace at a time, as a manager or a worker: `add --from-agent` and `workspace start` refuse the other
("otto already works in wk, which is running…"). `doz agent ls` says "works in: W".

`end` ends its session — or stops its own sandbox, its disk kept — and, for an anonymous worker, removes it from chat: its
token is refused from then on and its old messages keep its name. An agent's token is kept and it stays in the room. Its
session's record (or its sandbox) is kept unless `--rm`, which also deletes the place of a worker already ended; in a
shared sandbox only its session ends. Its name is free again. `ls` shows every agent — the manager, the adopted ones and
the workers (`--all`: the ended ones too) — with what isolates it: fenced `proxy · placeholders · guard`, vm
`micro VM · proxy · placeholders`, unfenced `no proxy · no placeholders · no guard · acts as you`, and `shares X` in a
shared sandbox; it answers from the store without starting the daemon. `doz workspace manager stop W` stops only the
manager; `doz workspace stop W` stops every agent, workers included.

**The lifecycle: check, then ask.** `stop`, `sleep`, `wake`, `finish` (and `down`, the same), `reopen`, `archive`, `restore` and `delete` each look first
— the same plan the dashboard draws, answered from the store when no daemon runs — and print what they would do to each
agent (where it runs, what it is now, what it becomes, how it comes back), what is kept and what goes (with sizes: the
memory given back, a sandbox's disk and restore points, a folder's path), how many change at once (`ui.batch_concurrency`;
the rest wait their turn), what would be refused (every reason at once) and the commands that do the same one agent at a
time today. `--dry-run` stops there: nothing written, no daemon started; `--json` prints the plan, whose `sha` the verb
carries back (`--if-plan SHA` to act only on a plan you saw — one that changed is refused, exit 3). Then it asks: nothing
for sleep, wake, reopen and restore; `[y/N]` for stop and finish; the workspace's name typed on the terminal for archive and
delete. `--yes` skips the question; with no terminal, or `--json`, and no `--yes`, nothing is done (exit 5, `error.fix` the
command with `--yes` as argv).

Stop ends every agent's process — each sandbox shut down (its disk kept), each session on this Mac ended (its record and
conversation kept) — and removes nothing; each agent is `stopped`, not asleep, until `wake`. What is asleep or stopped
already is left as it is (exit 0). Finish — and `down`, the same command — answers `kind: WorkspaceFinish`, schema 1, with
`removed` and `kept` (folders by their absolute path, rooms `room/NAME`, agents `agent/NAME`, sandboxes `sandbox/NAME`) and
`archive`; the text always says both. A standing workspace (made without a space file, or `x-dozable.lifetime: standing`)
removes nothing, its scratch folders included ("finished; nothing removed (standing)"), but what says
`x-dozable.lifetime: run` itself — archived and hash-checked first; a runs space file removes what it made for the run, each
after its archived copy verifies. `workspace state --json` carries the workspace's `phase` (`setting-up`, `running`,
`asleep`, `stopped`, `finished`, `archived`). `doz down SANDBOX` (a sandbox's hibernate) says what it kept.

Sleep hibernates each sandbox (its memory given back, its programs and screens kept) and ends each session on this Mac,
keeping its record and conversation (an unfenced agent's token file is deleted); an agent elsewhere runs on its own machine,
untouched. Wake brings each back in place: the same sandbox (one shut down boots and its agent continues its conversation),
the same conversation on this Mac (a program with none starts fresh; an anonymous unfenced worker gets a new token); the
manager as `start` brings it, the brief never posted again. Finish stops everything and keeps the rooms writable and every
token; no worker can be added until `doz workspace run` opens the next run. Archive does finish's steps, makes its rooms read-only as you
(their history kept) and retires its anonymous workers (their tokens refused from then on); an agent keeps its token and its
rooms. Restore opens the rooms the archive closed and leaves it finished; retired workers stay ended. Delete is refused
unless it is finished or archived, and while anything of it runs ("finish it first — doz workspace finish W"); it removes
the record, brief and log, forgets its sessions' records, releases adopted sandboxes and sessions loose and retires its
anonymous workers; its rooms stay, archived with their history (the chat server cannot delete a room), and so do its agents,
their tokens, templates and every folder.

**Nothing on disk without its flag.** `--remove-sandboxes` (archive, delete) removes only the sandboxes Dozable made for this
workspace — a manager's or a worker's own, never an adopted one or one a worker shares — keeping a template of each first
(`NAME-tpl`) unless `--no-keep-templates`; `--bin-folders` (delete) moves to the Bin only the folders the workspace MADE (`--new-folder`'s, a space file's scratch
folders), never deletes them, and keeps every other one — a folder you gave it, one another workspace or sandbox uses, one
outside `defaults.projects_dir`, one that now leads elsewhere through a link — the plan and the result naming each kept folder
and why; your home folder and the store are refused by name. Exit codes: 0 ok · 1 not every
agent reached its target (what did is kept; run it again) · 2 not found · 3 not in this state (finished, archived, setting
up, busy, still running) or changed since you looked · 5 not confirmed · 6 chat off (archive and restore make their rooms'
change as you) or the daemon unavailable · 64 usage, or a folder the Bin refuses.
Exit codes: 0 ok · 2 not found · 3 setting up, finished, starting, a sandbox stopped, or ended already · 4 a name taken,
or the agent live in another workspace · 6 the daemon or chat unavailable · 64 usage.

**Adding one: the dry run.** `add … --dry-run` runs the add's own checks and shows what it would do — the worker's name
(the first free `botN` when none is given), its agent program and account (by name: `mac` is this Mac's own login; an
unfenced one has none of ours — it acts as you), where it runs and what isolates it, its folder, network and rooms, what
a fenced Claude Code worker may do without asking — or the first thing the add would refuse ("It cannot be added: …",
the add's own sentence), then the command that adds the same worker, printed exactly (`doz worker add W [NAME] --task
'…' …`; a task over 1 KiB as `--task="$(cat task.txt)"`, with a note to save it as `task.txt`). Nothing is written, no
participant is made, no keychain item is read and nothing is started; with no daemon running none is started, chat is
judged from its setting, and whether its place already exists (or a `--sandbox` runs and reaches the chat server) is
"checked again when you add". It exits 0 when nothing is refused, else with the add's exit code; `--json` prints the plan
(`worker-plan`: `name`, `agent`, `account`, `isolation`, `place`, `session`, `sandbox`, `folder`, `network`, `control`,
`rooms`, `allowTools`, `actsAsYou`, `shares`, `director`, `command`, `problem` — `{field, text, code}`, the field the
refusal is about —, `notes`, `lines`). The dashboard's Add a worker page asks the same question.

### Settings

```bash
doz config [show]          # Dozable's own settings: each value, its source (flag, env, mac, default) and default,
                           # and one line: the recipes in use and installed
doz config show --all      # every setting, every recipe's included (--json always has every one)
doz config show --agent claude-code   # one recipe's settings: value, SOURCE, RECIPE DEFAULT
doz config get KEY         # one value (--json: with its source and default)
doz config set KEY VALUE   # write it to this Mac's file (checked against its type and range)
doz config set --agent claude-code version 2.1.290   # a recipe's option by its name
doz config unset KEY       # back to the default (commented out again)
doz config init            # write the file: every setting listed, commented out at its default
doz config path            # ${XDG_CONFIG_HOME:-~/.config}/doz/doz.toml
doz config show|get|set|unset --sandbox NAME …   # one sandbox's own value of a per-sandbox setting
                                                  # (sandbox.clipboard, sandbox.browser_bridge, sessions.tmux,
                                                  #  sandbox.agent_sudo, approvals …) — it wins over its project's and this Mac's
doz config set|unset --project DIR KEY [VALUE]   # the project's doz_project.yaml (approvals, clipboard, …)
```

One settings file, `doz.toml`, lists Dozable's own settings grouped in sections (`[ui]`, `[daemon]`,
`[store]`, `[defaults]`, `[agent]`, `[telemetry]`, `[resources]`, `[sandbox]`, `[images.lab]`,
`[kernel]`), each with a description and `# key = default` commented out; only what you set is
uncommented. A recipe's own settings (its agent's `version`, `approvals`, `memory_mib`, `network`, and
any it declares) are a `[recipes.VENDOR.PRODUCT]` block, written only while one of them is set. Their
names before 0.37.34 (`images.claude_code_version`, `claude.permissions`, `[images.claude-code]`, …) are
still read and taken by `doz config`; the first write after the upgrade moves them and keeps the old
file once as `doz.toml.0.37.bak`. Precedence: a command-line flag, then its environment variable, then a
sandbox's own value, then its project's, then this file, then the default (the recipe's own, or
Dozable's). `ui.boot_view_on_start` (default `false`) keeps the web UI on the boot console (tab zero,
Console) after Start instead of switching to the agent's tab; the UI's **Settings** page edits the same file (a host path, or a value the environment
sets, is read-only there). The file is written whole, atomically, `0600`; an unknown key is a
warning, and a file that doesn't parse is ignored (and never overwritten) until it's fixed. Not
settable, by design: the web UI's security limits and checks, the terminal's paste cap and tickets,
the guest binaries, and credentials.

### Usage statistics and sign-up

```bash
doz telemetry [show] [--json]   # whether this doz sends anonymous usage statistics, why, the install id,
                                # and exactly what it would send (after the next command, and today so far)
doz telemetry reset             # a new random install id; the day's counts forgotten
doz signup [--email ADDRESS] [--interest release-news|tool-news|early-access|tips …] [-y]
                                # optional: news from Dozable by email (asked on a terminal); confirmed first
```

Official builds (Homebrew, the release download) send anonymous usage statistics — said, with a
choice, in the setup (`doz onboard`, the dashboard's wizard): at most once a
day, counts and ranges about how Dozable itself is used, with a random install id — never a name,
path, host, command argument, file or anything from inside a sandbox. Any one of these turns them
off: `doz config set telemetry.send_anonymous_usage_stats false` (or `$DOZ_SEND_ANONYMOUS_USAGE_STATS`),
`DO_NOT_TRACK=1` (always wins), or `--no-send-anonymous-usage-stats` on one command
(`--send-anonymous-usage-stats` turns them on for one). Builds from the open-source repository send
nothing and have no sign-up of their own (`doz signup` names the website). `doz telemetry` itself
never sends.

### Numbers and diagnostics

```bash
doz metrics [--csv] [--image X] [--days N] [--no-steps]   # count, median, p90, min, max, failures
doz timeline [catalog] [--json]                             # this Mac's history: its name, each source, how long it is kept
doz timeline query FILE|- [--json]                          # a timeline/1 query (JSON) answered: rows, events or bins, metrics
doz timeline tail FILE|- [--resume TOKEN] [--json]          # follow a query live (needs the daemon; starts none)
doz timeline retention [--json]                             # each source's days (timeline.SOURCE), what is held, the file's size
doz timeline prune [--dry-run] [--json]                     # remove what retention no longer keeps (hourly by itself)
doz timeline rebuild [--clean] [--yes]                      # read every record again into the history file
doz doctor                                                  # macOS, Apple silicon, entitlement, kernel, store, daemon, Claude login
doz events [NAME]                                           # follow phases and timed steps live
doz console NAME [--follow]                                 # the boot console (kernel + init); --follow keeps printing it
doz console NAME --list | --steps [--boot N] [--json]       # the kept boots (daemon.boot_logs_kept, 5): steps + console of boot N (1 = latest)
```

### The manual

Every `doz` carries the manual of its own version (`libexec/doz/manual/`, beside the executable): read offline, no
network, no daemon. Online, the same version's: `https://dozable.com/v/VERSION/llms.txt`.

```bash
doz docs                    # the version, the manual's folder, its index (llms.txt) and this version's URL; the pages
doz docs PAGE               # a page's Markdown, by name or number (doz docs workspaces, doz docs 37); unknown: exit 65, the list
doz docs --path             # only the folder, on one line
doz docs [PAGE] --json      # {"kind":"DozDocs","schema":1,"version","local","llms","url"} (a page: "DozDocsPage", with "markdown")
```

### Scripting

Every command takes `--json` (machine-readable output; errors as
`{"error":{"code","message"}}`), `--store DIR` (default `$DOZ_STORE`, else the settings'
`store.path`, else `~/Library/Application Support/doz`), `-v` (every progress step),
`-q` (none) and `--progress auto|plain` (on a terminal: a spinner and download bars, or one line
per step; not a terminal, `--json` or `NO_COLOR`: always plain) and `--[no-]send-anonymous-usage-stats`
(official builds: usage statistics for this command, or not).
JSON documents only ever gain fields.

`doz --help` starts with the three workspace commands (`doz workspace new`, `doz workspace state`, `doz worker add`)
and a pointer for agents, before the full list: an agent whose tool cuts the output still sees them.

```
doz skill show doz [--json]   # the doz skill: a SKILL.md for an agent that drives doz (--json: {kind: Skill, schema: 1, name, path})
```

The skill ships inside doz (`DozableKit_DozableKit.bundle/skills/doz/SKILL.md`, beside the executable in every
layout); doz installs it nowhere. An unknown name exits 2 (`not-found`), naming the skills there are.

| exit code | meaning |
|---|---|
| 0 | ok |
| 1 | failed |
| 2 | not found |
| 3 | not possible in this phase |
| 4 | already exists |
| 5 | not confirmed |
| 6 | daemon unavailable |
| 7 | not implemented yet |
| 8 | supported, but not with what was asked (`doz search`) |
| 9 | not permitted: a request made as an agent (`--as W/AGENT`) that its permissions do not allow — never yours |
| 64 | usage |
| *program's own* | `exec`, `run`, `attach` (125 = doz itself failed) |

| environment | overrides the setting | |
|---|---|---|
| `DOZ_STORE` | `store.path` | the store directory |
| `DOZ_DAEMON_ALWAYS_ON` | `daemon.always_on` | keep the daemon running with nothing open |
| `DOZ_DAEMON_IDLE` | `daemon.idle_timeout_minutes` | daemon idle timeout, minutes (only with `daemon.always_on` off) |
| `DOZ_KERNEL_CACHE` / `DOZ_KERNEL` | `kernel.cache` / `kernel.path` | a shared kernel cache / an explicit kernel |
| `DOZ_SUBNET` | `defaults.nat_subnet` | default subnet for `--network nat` |
| `DOZ_PROGRESS` | `ui.progress` | `animated` or `plain` progress |
| `DOZ_SEND_ANONYMOUS_USAGE_STATS` | `telemetry.send_anonymous_usage_stats` | official builds: anonymous usage statistics on or off |
| `DO_NOT_TRACK` | — | `1`: no usage statistics, whatever the setting or a flag says |
| `XDG_CONFIG_HOME` | — | where `doz/doz.toml` is (default `~/.config`) |

### Troubleshooting

| symptom | try |
|---|---|
| "cannot boot a VM" / entitlement | `doz doctor`; reinstall (`brew reinstall doz`, or `make install-cli` — both are signed). |
| "this daemon's program … is gone" | An upgrade removed the previous version under a running daemon: `doz daemon stop`, then retry. |
| First start is slow | It is preparing the image, once per store — `doz onboard` (or `doz image bake …`) does it ahead of time; `-v` shows the steps. |
| A start or wake failed, or its boot flew past | `doz console NAME --list`, then `doz console NAME --steps [--boot N]` — each kept boot's steps (✗ with why) and its kernel console; **Boot log** in the web UI. |
| An agent's sessions do not start: "the agent prompt does not render" | A `{{variable}}` that is not on the list in `agent-prompt.md` or the sandbox's own prompt — `doz inspect NAME --prompt` names it. |
| Start over from nothing | `doz uninstall` (it lists what goes; a Homebrew `doz` is left to `brew uninstall doz`), then `brew install dozable/tap/doz` and `doz onboard`. |
| An agent says it has no key / 401 | `doz key ls NAME` — a stdin key is gone after the daemon stopped; set it again or use `--keychain`. |
| A package install fails | `doz net NAME` names what was refused and the permission that allows it (`doz net allow NAME install:python`, or `site:HOST`); the raw log is `doz net log NAME --denied`. |
| A sandbox shows as died | The daemon crashed while it ran — `doz start NAME` checks the disk and cold-boots it. |
| Anything else | `<store>/daemon.log` and `doz events`. |

### Not yet

Moving a *running* sandbox to another Mac (a cold move — shut down, copy, start — works but has no
command yet), image pull/push, port forwards, IPv6 and HTTP/2 through the proxy, and an idle
auto-suspend scheduler.
