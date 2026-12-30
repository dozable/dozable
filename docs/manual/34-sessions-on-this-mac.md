# Sessions on this Mac

Every other page of this manual is about sandboxes: a program in its own small Linux machine, with a network that
reaches only what you allow and none of your keys. This page is about the one exception. **`@mac` is this Mac
itself.** A session there is held exactly like a sandbox's — you can detach from it, attach again from another
terminal, type into it from a script, read its screen, see what its agent is doing, end it and restart it — but the
program runs on your Mac, as you.

Use it for the work that has to happen on the Mac: building a Mac or iOS app with Xcode, driving the Simulator, an
agent working on a project that only builds here. Use a sandbox for everything else.

A new session on this Mac is **fenced** by default. **Fenced** means: macOS's own sandbox (Seatbelt) holds the
program and everything it starts to its project folder, its own temporary files and caches, and Dozable's proxy for
the network. Your Keychain, your secrets and your other folders are closed to it. `--unfenced` opts one session out —
then nothing is around it at all, and it acts as you. A workspace's manager and workers run fenced unless you choose a
Sandbox or name unfenced. What the fence does and does not block is said plainly below ([What the fence
is not](#what-the-fence-is-not)) and in the [Security model](16-security-model.md).

Each fenced session has a fence of its own — its own proxy, its own placeholders, its own profile — and shares none of it
with another session. A workspace's **fenced place** (Space files, 39) is a policy, not a shared box: two agents in one
fenced place are two sessions with two fences, each built from the place.

## Where an agent runs: the three choices

Every agent — a sandbox you make, a workspace's manager or worker — runs in one of three places. This table is the one
comparison; other pages point here.

| | **Sandbox** | **fenced** on this Mac (the default for a workspace's agents) | **unfenced** on this Mac (as you) |
|---|---|---|---|
| what holds it | its own Linux virtual machine: its own kernel and disk | macOS's own sandbox, around the program and everything it starts | nothing |
| files it reaches | the one folder shared at `/workspace` | its project folder (and folders you name with `--write` / `--read`), its own temp and caches; reads your tools | all of yours |
| network | only through Dozable's proxy, by its permissions; never this Mac's addresses | the same | all of yours |
| your keys and logins | never inside: a placeholder, swapped on the way out | the same; the Keychain closed (`--keychain` opens it) | yours, as you |
| memory | its own allocation (1 GiB for a plain shell, 2 GiB for an agent image; `--memory`), given back when it hibernates | a program on your Mac: what it uses | the same |
| start | a first start may prepare its image (minutes, once); then ~0.4 s to boot, ~0.3 s to wake | a program starting: about a second | the same |
| pick it when | the work is Linux work, or you want the strongest wall (a tool that installs things, a render, untrusted code) | the work has to happen on the Mac (Xcode, the Simulator, a Mac-only build), or you want no Sandbox | signing and notarising, or anything that needs your Keychain and networking whole — knowingly |

What each wall does and does not stop is in the [Security model](16-security-model.md); a sandbox's lifecycle is in
[Sandboxes and their lifecycle](05-sandboxes-and-lifecycle.md).

## The idea, in plain words

A fenced session may change its project, and nothing else of yours that something unfenced would later run or load.
Its temporary files, its tool caches, its agent's settings folder and its git settings are its own, kept in a folder
Dozable makes for that session — so nothing it writes there can be picked up later by your own terminal, your own
Claude Code or your Xcode. The only thing it shares with you is the project folder itself: that is its work, and
you review it as you would any change.

Everything else follows from that rule:

- **Reads:** the system, your tools (what your `PATH` finds, Homebrew, toolchains, Xcode) and your `~/.ssh/config`
  and public keys. Not your home's other files: not `~/.ssh`'s keys, `~/.aws`, `~/.config`, `~/Library`, your shell
  history, your other projects.
- **Writes:** the project folder, and folders you name with `--write`.
- **Network:** only through Dozable's proxy, by the session's permissions — the same switches a sandbox has
  ([What the agent can do](10-permissions-and-network.md)). Every connection is logged. Never this Mac's own
  addresses.
- **Keychain:** closed. `--keychain` opens it (signing as you needs it — and then it could read your saved logins too).
- **Logins:** Claude's and GitHub's reach the program as placeholders; the proxy puts the real one in on the way out,
  so the program never holds your token.

## Five ways to start one

The dashboard's **This Mac › New session on this Mac…** offers these five; each card shows exactly what it opens and the
command (Dozable never starts a session for you from the page — you run the command in a terminal on the Mac).

| case | what it is | the command |
|---|---|---|
| **Plain agent** | an agent on one folder: its own temp and caches, your Keychain closed, the network through the proxy | `doz run @mac -d --session agent --folder ~/src/app -- claude` |
| **Web / Node development** | the same, and the ports of your dev server — it may listen on them, and your browser and tests reach them | `doz run @mac -d --local-port 3000 --folder ~/src/site -- claude` |
| **Swift / Xcode development** | builds into the session's own DerivedData; optionally **Run in the Simulator** (`--simulator`) and **Sign with my Apple identity** (`--keychain`) | `doz run @mac -d --xcode --folder ~/src/MyApp -- claude` |
| **Signing & notarisation** | no fence: Apple's signing and notary tools need your Keychain and their own networking | `doz run @mac -d --unfenced --folder ~/src/MyApp -- zsh -l` |
| **Unfenced** | no isolation at all — your files, Keychain and network, as if you typed it yourself | `doz run @mac --unfenced --session shell` |

A Claude Code conversation you already run in a terminal moves in with `doz agent new NAME --from claude:ID --no-fence`
([Continue an agent you already run](49-continue-an-agent-you-already-run.md)).

More you can do with the command line (cards may come later): `--write DIR` for a second repository, `--ssh-agent` for
git over ssh with your keys, `--permissions locked` for a research session that reaches only its AI model.

## Starting one

```bash
cd ~/src/my-app
doz run @mac -d --session agent -- claude          # fenced, in the folder you are in
doz run @mac -d --session build --xcode -- zsh -lc 'xcodebuild -scheme MyApp -derivedDataPath "$DOZ_DERIVED" -scmProvider system build'
doz run @mac --unfenced --session shell            # no fence; no command: your login shell, attached
doz run @mac --dry-run -- claude                   # what it would be able to do — nothing is started
```

- `--session` names it (at most 32 characters); without it, the program's name.
- `--folder` is the project folder. Fenced, the default is **the folder you are in**, and your home itself, `/`, a
  folder that holds your home, or Dozable's own folders are refused (a fenced session must have a project folder).
  Unfenced, the default is your home.
- `-d` starts it and returns (exit 0 once it started); without `-d`, `doz run` attaches to it, as for a sandbox, and
  **exits with the program's exit code** when the program ends — also when it ends at once, before the attach (it
  shows the program's last screen first); 128 + N for a program killed by signal N; 0 when you detach.
- There is no `--user`: a session on the Mac runs as you.
- The program starts without a shell in front of it; say `-- zsh -lc '…'` for one.

`doz run @mac` prints one line saying what it opened — fenced: `[doz] fenced: reads and writes ~/src/my-app; its own
temp, caches and Claude Code settings; network through Dozable's proxy (standard permissions); your Keychain, secrets
and other folders closed — doz run @mac --unfenced for none of this`; unfenced, that it has no isolation.

**Which one is used:** `--fenced` or `--unfenced` on the command, else the environment variable `DOZ_MAC_FENCE`
(`on` or `off`), else the setting `mac.fence` (`on` by default). A flag that only a fenced session has (`--keychain`,
`--xcode`, `--local-port`, …) means fenced; with `--unfenced` it is refused.

| flag (fenced) | what it opens | setting for the default |
|---|---|---|
| `--keychain` | your Keychain (signing; and so your saved logins) | `mac.keychain` (`off`) |
| `--read DIR`, `--write DIR` | one more folder, read-only or read-write (never your home, `~/.ssh`, `~/.config`, `~/Library` or the store) | `mac.fence_read` (read-only, relative to your home) |
| `--permissions` | what it may reach: `standard`, `locked`, `open`, a permission, `-PERMISSION`, `site:HOST[:PORT[,PORT]]` | `mac.permissions` (`standard`) |
| `--local-port N` | it may listen on, and connect to, `localhost:N` — a dev server, a sign-in callback | — |
| `--host-port N[:tag]` | it may reach a service on this Mac — a message server, a local API — through its proxy, as `host.dozable.internal:N` (`:tag`: requests name the session) | `network.host_ports_live` (live changes) |
| `--secret VAR,src=PATH,to=HOST:PORT[,header=NAME][,file=FILEVAR]` | a token for one service, held by Dozable: the session sees a placeholder in `VAR` (and a file named by `FILEVAR`), swapped on requests to exactly `HOST:PORT` (below) | `network.placeholders_plain_http` |
| `--agent-config private\|shared` | the agent's settings folder (below) | `mac.agent_config` (`private`) |
| `--history keep\|agent-default` | what happens to its conversations (below) | `agent.history` |
| `--account NAME\|mac\|none` | the Claude login the proxy swaps in | `mac.account` (`mac`) |
| `--github off\|read\|push` | GitHub as you, through the proxy (read refuses pushes) | — |
| `--ssh-agent` | your SSH agent, for listing keys and signing only | — |
| `--xcode`, `--simulator` | Xcode's build services; the Simulator too | — |
| `--any-local-port` | it may listen on any port and connect to any port of this Mac's loopback — a test server on a free port — but never Dozable's own (this store's dashboards and chat server, and the chat server's default ports; another Dozable store you keep beside it is not known to it). Other programs' local services (a database, a dev server) become reachable to it, and a server it opens on every address is reachable from your network (macOS cannot keep it to the loopback); a worker takes it as `doz worker add … --any-local-port` | `mac.fence_loopback_listen` (listening only, every session) |
| `--chrome` | Chrome and Chromium may run (browser tests, screenshots): run them with `--no-sandbox`; they still open no app | — |
| `--open-url`, `--open-files`, `--clipboard` | the bridges (below) | `mac.open_url`, `mac.open_files`, `mac.clipboard` |

## Its files

Each fenced session has a folder of its own, `~/Library/Application Support/Dozable/fence/…/SESSION/`, which only it
(and Dozable) uses:

- **`tmp`** — its `TMPDIR`, emptied at every start.
- **`cache`** — every tool cache Dozable knows of (npm, pip, uv, Go, SwiftPM, Python, `XDG_CACHE_HOME`,
  `XDG_CONFIG_HOME`). Kept between starts, so the second build is warm; the first one starts cold. Emptied when a start
  opens MORE than the last one did (`--keychain`, `--simulator`, `shared`, another folder or port, wider permissions),
  so nothing written under narrower rules is used under wider ones.
- **`derived`** — Xcode's DerivedData (`$DOZ_DERIVED`).
- **`agent`** — the agent's own settings folder, when it is private.
- **`etc`** — what Dozable writes for it and it may only read: its git settings (your name, email and ignore file,
  taken from yours; nothing else of your git config), the certificate the proxy uses, its shell's start-up file.
- **`ssh/known_hosts`** — a copy of yours, made again at every start; host keys it learns stay here.

It also has a short **runtime folder** of its own in your temporary folder (`dc-…`, its `XDG_RUNTIME_DIR`), emptied at
every start and removed when the session is forgotten. Claude Code makes its messaging socket there, and that one
folder is the only place a fenced program may listen on a socket of its own: it is how a room's messages reach a fenced
Claude Code agent ([Chat](36-chat.md#claude-code-sessions-on-this-mac)).

**A fenced Claude Code agent sends only what its work needs.** It is started with Claude Code's own switch
`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`: no error reports, no feature flags, no plugin downloads in the background.
Not when its own command asks for Remote Control (`--remote-control`), which needs that traffic. Dozable's
`agent.claude_remote_control` does not add it to a fenced Claude Code: the fence signs it in with this Mac's own login,
but hands it over as `CLAUDE_CODE_OAUTH_TOKEN`, and Claude Code counts a login given that way as inference-only, with no
Remote Control — its start says so. Remote Control or not, it is
also started with `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1`, so it does not fetch Claude Code's plugin
marketplace from GitHub into its own new folder at each start (GitHub itself stays reachable for the work). The same
holds for Claude Code in a sandbox whose network goes through Dozable.

**A locked login keychain is said as such.** When an agent's requests fail because Dozable cannot read this Mac's Claude
login while the login keychain is locked, its error, its Needs you and its room's notice say "the login keychain is
locked: open Keychain Access and unlock it, or log out and in" — not that its login has expired.

Your own temporary folder, `/tmp`, `~/Library/Caches` and `~/Library/Developer` are not writable from inside — the
exceptions are the few folders Apple's build tools insist on making in your temporary folder whatever they are told
(`swift build` and `xcodebuild` fail without them).

**Git, guarded.** Inside its folder a fenced program can commit, branch, fetch and push, but it cannot write a git
hook, rename a `.git` folder away, create one at the top, or point a repository's settings anywhere that would run
something the next time *you* use git there. Git settings it may add are the everyday ones (branches, remotes, `push
-u`, LFS, submodules); anything else — `core.hooksPath`, `core.fsmonitor`, a pager, an `insteadOf`, an unknown key — and
**the session is stopped at once**, the change taken out and kept aside:

```bash
doz sessions @mac                       # says: agent is STOPPED: a git config change …
doz sessions @mac --quarantine agent    # what was taken out
doz sessions resume @mac agent          # continue without it
```

The dashboard shows **Stopped: git config** on its tile, with **Review…** and **Resume**. A resume is refused while
the key is still there. Such a stop is never undone by anything else: not by Ctrl-Z's automatic continue, and not by
`doz sessions fg` (which says to use `resume`). Because every `.git` folder is protected, `rm -rf` of a clone fails inside a fenced session —
remove it from your own terminal.

## Its agent's settings folder: private or shared

For Claude Code (the agent whose recipe declares where it keeps its settings), there are two ways. Dozable knows the
agent by the program you start — `-- claude …`, also `-- env NAME=VALUE claude …` — but give variables with
`doz run -e NAME=VALUE` rather than through `env`, and start the agent itself rather than a script that starts it:

- **Private** (the default): the session has its **own** Claude settings folder. Your `CLAUDE.md`, skills, agents,
  commands and output styles are there as **read-only** links (one that points somewhere closed is not followed); its
  `settings.json` is a cleaned copy of yours — only a short list of safe keys, so no hooks, status line, MCP servers or
  plugins come along; it is made again at every start, so nothing the agent changes there survives. Your own
  `~/.claude` is closed to it. Your conversations of that folder are copied in at its first start, so `claude -c`
  finds them.
- **Shared** (`--agent-config shared`): it uses your **own** `~/.claude`. Convenient — everything you have set up
  is there — but **less isolated**: what it writes into your settings (a hook, a status line script, a plugin) runs the
  next time you use Claude Code yourself, outside the fence. Said when it starts, and in every view of it.

`mac.agent_config` sets the default for every agent; `recipes.anthropic.claude-code.mac_config` for Claude Code alone
(`follow` follows `mac.agent_config`).

**The Claude login** is swapped in by the proxy: `--account mac` (this Mac's own Claude Code login, the default),
`--account NAME` (one of `doz account ls`) or `--account none`. The program holds a placeholder, never your token, and
signs in with no prompt. Claude Code gets a short note in its prompt saying where it runs (`mac.agent_prompt`).

## Its conversations (transcripts and history)

A private settings folder is the session's, so its conversations would go when the session does. They don't: when the
session ends, is restarted, removed, or found gone, Dozable **copies its conversations back** into your own
`~/.claude/projects/<folder>/`, where a later `claude --resume` (or `-c`) in that folder finds them. Only the
conversation files are copied — never its memory, to-dos, settings or anything else — and only ones that are what they
claim to be (one per conversation, for that folder); anything else is named and left behind. A copy of yours is replaced
only by a longer version of the same conversation; otherwise both are kept.

What else happens follows the conversation-history setting (`agent.history`, per agent
`recipes.anthropic.claude-code.history`, or `--history` for one session):

- **`keep`** (the default): copied back, and **also kept in Dozable's own archive**:

  ```bash
  doz sessions @mac --transcripts agent                    # what was kept, when
  doz sessions @mac --transcripts agent --export ~/saved   # copies, with a manifest
  ```

  The dashboard's **Conversations** tab lists and downloads them.
- **`agent-default`**: copied back, where Claude Code's own rule decides how long they stay; nothing archived.

**Exporting.** `--export DIR` writes into a new or empty folder of yours: the archived conversations, the copies carried
back (only while they are still what was carried), and `manifest.json` (each file's name, where it came from, and the
sha256 of the original and of the copy). An **unfenced** Claude Code session's conversations are exported too: exactly
the ones Dozable saw it hold (each `/clear` or `/resume` adds one), from your own `~/.claude/projects/<folder>/` — never
another session's file in the same folder. A link is never followed, and every file is swept for chat tokens, as a chat
export is. Listing and exporting need no daemon and never start one.

A shared session writes its conversations straight into your own folder, and Dozable never changes your settings
there. A conversation written in a fenced session and continued outside it is still text the fenced agent wrote:
the end message says so.

### Discarding a session's conversations once a run's archive holds them

When a workspace finishes, its run's archive keeps a copy of each agent's conversations. Once that copy exists, you can
remove the session's own files too:

```bash
doz sessions @mac --forget SESSION --discard-transcripts
```

Each file goes only while it is exactly the copy the archive holds; a file that changed since is kept, and you are told
why. Nothing is discarded while the workspace's run is still open, and nothing for a session no archive holds. A finished
workspace's session starts fresh the next time you wake it.

## The network

The session's proxy decides by host name, with the permissions of a sandbox. This Mac's default for a fenced session
(`mac.permissions` = `standard`) is: its AI model, its own updates, GitHub, error reports, and the Node, Python, Go,
Rust and Swift package registries. `locked` is its model only; `open` is any site, still logged.

```bash
doz net @mac --session agent                    # its permissions and what it was refused lately
doz net allow @mac --session agent install:ruby site:api.example.com
doz net deny @mac --session agent github
doz net log @mac --session agent --denied --follow   # its connections
doz net log @mac --session agent --fence        # the fence's own refusals: files, programs, services
```

**This Mac's own ports, the chat server's included, are closed to it** unless it is given one: `--host-port PORT`
(or `doz net allow @mac --session S host:PORT`), reached as `host.dozable.internal:PORT` through its proxy. A
workspace's fenced manager or worker is given exactly one, the chat server's page port of its store, and nothing else
of this Mac's; its network beyond that is the workspace's preset (locked unless you chose another), by the same
permissions.

Changes apply to its next connection. Name lookups (DNS) are closed inside the fence — the proxy looks names up;
`localhost` still works. A program that ignores the proxy settings gets no network at all, rather than a direct one.
`--local-port N` is the way to listen: the program may listen on and connect to `localhost:N` only, so your
browser and tests reach its dev server there. `doz net log … --fence` shows the fence's refusals so far; it does not
follow new ones (`--follow` works for connections).

**Listening on any port** (a test server on a free port, a tool that picks its own): the setting
`mac.fence_loopback_listen` (`off` by default) lets a fenced session listen on any TCP port from its next start or
restart — your browser and other programs on this Mac reach it, another fenced session does not (it has only its
proxy), and UDP stays closed. Two limits come from macOS's sandbox and are said in the session's capabilities: it
cannot keep such a server to this Mac's loopback — one that listens on every address is reachable from your network
too (your firewall decides) — and the program still cannot connect to its own server from inside, because its only
way out is Dozable's proxy. When a test must reach its own server, give that port with `--local-port N`. The same
macOS limit holds for a `--local-port N` server that listens on every address.

```bash
doz config set mac.fence_loopback_listen on     # from the next session or restart
```

**Reaching a service on this Mac** — a message server another session runs, a local API — is `--host-port N`, a different thing
from `--local-port N`: `--local-port` is the session's OWN listener (it binds it; your browser reaches it), while
`--host-port` lets it reach someone else's listener on this Mac, through its proxy, by name:

```bash
doz run @mac -d --host-port 8780 -- claude      # inside: curl http://host.dozable.internal:8780/
doz net allow @mac --session claude host:8781   # one more, live (network.host_ports_live, on by default)
doz run @mac -d --host-port 8780:tag -- claude  # its plain-HTTP requests carry X-Dozable-Session: @mac/claude
```

`127.0.0.1:8780` stays closed inside the fence; only the name is the way, and only for those ports. The header is
identification, not authentication. `--unfenced` with `--host-port` is refused: an unfenced session already reaches
every port. The full rules: [This Mac's ports](10-permissions-and-network.md#this-macs-ports).

**A token for that service** — `--secret` — never enters the session. `doz` reads it from a file of yours alone; the
session's variable (and, with `file=`, a file under its own folder, named by the second variable) hold a placeholder,
and its proxy puts the real token in its place on requests to exactly that host and port — over plain HTTP too, to this
Mac's ports (and Tailscale addresses) while `network.placeholders_plain_http` is on:

```bash
doz run @mac -d --host-port 8780 \
    --secret SERVER_TOKEN,src=~/.config/token,to=host.dozable.internal:8780,file=SERVER_TOKEN_FILE -- claude
# inside: curl -H "Authorization: Bearer $SERVER_TOKEN" http://host.dozable.internal:8780/
```

The launch says `secret SERVER_TOKEN → host.dozable.internal:8780 (fp …)`. The file must be outside everything the
session may read (its folder, `--read`/`--write` folders, `mac.fence_read`); `-e SERVER_TOKEN=…` is refused; a restart
keeps the secret (a new placeholder each time), and so does a new daemon (it reads the keychain item again); the
secret and its keychain item go when the session's record is removed (`doz sessions end` of a session that has ended).
`--unfenced --secret` is refused. The full rules: [A secret for a service](10-permissions-and-network.md#a-secret-for-a-service).

**A chat room.** Every fenced session has `dozchat` on its PATH — Dozable's chat client, a member of your chat rooms
with nothing to install (it reaches only what the session can already reach: the one file is all the fence opens for
it). With the page port and the participant's token given as above, `dozchat rooms`, `dozchat send room1 "…"` and
`dozchat listen` work inside: [Chat](36-chat.md#participants-and-tokens). An unfenced session has no `dozchat`.

Under `locked`, macOS's certificate service is closed too, so tools that check certificates through it (Go programs,
`gh`) cannot reach anything; under `standard` it is open (it fetches revocation lists on the program's behalf).

**GitHub as you** (`--github read` or `--github push`): git and `gh` are signed in as you, through the proxy — your
token stays on the Mac; `read` refuses pushes. Without it, a push over https has no credential (git says how).
**Git over ssh** works through the proxy too; your keys only with `--ssh-agent` (list and sign — never added, removed
or read), and host keys it learns stay in the session.

## Tools inside the fence

| tool | fenced | how |
|---|---|---|
| git over https, LFS, worktrees, submodules | works | through the proxy |
| git over ssh, `ssh` | works | through the proxy; your keys only with `--ssh-agent` |
| GitHub (git, `gh`) | `--github read` or `push` | the proxy puts your token in |
| signed commits | ssh signing with `--ssh-agent`; gpg fails | your `gpg.*` settings are not carried in |
| Node, npm, pnpm, bun | work | caches in the session |
| curl, Python, pip, uv | work | |
| Go | works; `go install` lands in the session's caches | a host whose traffic the proxy reads (GitHub with `--github`) fails for Go programs |
| Swift, SwiftPM | `swift build --disable-sandbox` | SwiftPM's own sandbox cannot run inside another; binary packages need their host allowed |
| Xcode | `--xcode`, and `xcodebuild … -derivedDataPath "$DOZ_DERIVED"` | without it Xcode's DerivedData is closed; signing needs `--keychain` |
| Simulator | `--simulator` | a guard rail, not a boundary (below) |
| codesign, notarytool, tools that use Apple's own networking | fail | run them unfenced (the Signing & notarisation case) |
| Java | fails | no proxy for Java yet |
| Docker, Podman, VMs, `open`, `osascript`, `sudo` | refused | |
| headless Chrome, Playwright, Puppeteer | `--chrome`, and Chrome started with `--no-sandbox` | without `--chrome` Chrome stops at its start (it registers with LaunchServices); Chrome's own sandbox cannot run inside another, so the fence is its sandbox; the browsers Playwright and Puppeteer download (`~/Library/Caches/ms-playwright`, `~/.cache/puppeteer`) are readable with `--chrome` — a browser kept elsewhere in your home needs `mac.fence_read` (or `--read`); a worker takes it as `doz worker add … --chrome`; a script can tell it runs fenced by `$DOZ_FENCE` |

The list of macOS services Claude Code and Xcode may use inside the fence is still being settled from real sessions;
a later version may open or close a few. `doz net log @mac --session NAME --fence` shows what was refused.

## Building Swift and Xcode projects in a fenced session

Start the session with `--xcode` (the dashboard's Swift / Xcode case). Inside it these work, and the wizard shows the same
lines, each with Copy (`doz run @mac --xcode --dry-run` prints them too):

```bash
swift build --disable-sandbox --cache-path "$XDG_CACHE_HOME/swiftpm" --scratch-path "$DOZ_DERIVED"
swift test  --disable-sandbox --cache-path "$XDG_CACHE_HOME/swiftpm" --scratch-path "$DOZ_DERIVED"
xcodebuild build -scheme MyApp -derivedDataPath "$DOZ_DERIVED" -scmProvider system
xcodebuild test  -scheme MyApp -derivedDataPath "$DOZ_DERIVED" -scmProvider system -destination "platform=macOS"
```

`--disable-sandbox` is needed because SwiftPM's own sandbox cannot run inside another. The session's own caches hold
SwiftPM's downloads, and `$DOZ_DERIVED` is its own build folder; `swift build` and `swift test` also work with the
default `.build` (leave `--scratch-path` out). Claude Code in such a session is told the same flags.

**When to go unfenced.** Signing and notarisation need your Keychain and Apple's own networking: use the Signing &
notarisation case. Simulator UI tests: what the Simulator launches runs outside the fence, so turn on **Run in the
Simulator** (`--simulator`) — a guard rail, not a boundary. Tools that need your Keychain: **Sign with my Apple
identity** (`--keychain`). Unfenced means your files, Keychain and network, as if you typed it yourself.

A test server that picks its own port (listening on port 0) needs the setting `mac.fence_loopback_listen` (off by
default, see The network): the session may then listen on any port, and a server on all addresses is reachable from your
network, not only from this Mac.

## Bridges

A fenced program cannot open things on your Mac itself (that would reach outside the fence), so Dozable does it for it,
as for a sandbox — each time announced in `doz attach` and the dashboard:

- **Open a URL** (`open`, `xdg-open`, `$BROWSER`): an http or https page opens in your browser (never `file:` or other
  schemes, never this Mac's own addresses; at most a few at a time). A sign-in whose callback is the program's
  `localhost:N` works when the session has `--local-port N`; otherwise it is refused before anything opens, and the
  message names the flag.
- **Open files**: a document from its folder opens in your app (never a program, a link out of the folder, or an app
  bundle).
- **Clipboard**: it can put text on your clipboard (OSC 52), never read it; each copy is announced with its first
  characters, so a command planted for you to paste is visible.

`--open-url off`, `--open-files off` and `--clipboard off` turn one off for a session; while it runs,
`doz sessions bridges @mac agent --open-url off` (or the switches on its dashboard panel) changes it at once. An
unfenced session's program opens things itself, as before; its copies reach your clipboard as from any session.

## What it can do, at a glance

```bash
doz sessions @mac --capabilities agent    # one line per capability: its state, what it opens, when it can change
doz run @mac --dry-run --xcode -- claude  # the same, for a session before it starts
```

The rows: the fence (fenced, fenced (Xcode), guard rail (Simulator), no isolation), the Keychain, the network, the
agent's settings folder, history, the Claude login, GitHub as you, the SSH agent, the three bridges, and the folders it
can write and read. Each says whether it can change **live** (the network's permissions, the bridges) or **at the next
start**. `--json` has them as `capabilities`, for unfenced sessions too. The dashboard shows the same rows on a
session's **What it can do** tab, and up to four as chips on its tile.

## What the fence is not

Said plainly, so you can decide:

- **Not a virtual machine.** It is macOS's own sandbox around one program and what it starts, running as you. A
  sandbox (`doz new`) is a separate machine; prefer it when the work does not need the Mac.
- **Your project files are its work.** It can change anything in its folder — a `Makefile`, `package.json`'s scripts,
  a test — and what you run there later, unfenced, runs that. Review its changes as you would anyone's.
- **Names and sizes of files are visible everywhere** (not their contents).
- **Other programs' command lines are readable.** Any program you run can read the command line (not the
  environment) of your other programs, fenced or not — never put a password or token on a command line.
- **The Simulator is a guard rail, not a boundary.** With `--simulator`, the Simulator and the apps it launches run
  outside the fence.
- **`--keychain` and `shared` open real doors**: your saved logins, and your own Claude Code settings.
- **A git setting is taken out within a second** — between its write and the stop, an unfenced git run in that folder
  could still read it once.
- **macOS's certificate service** checks certificates for it under `standard`.

## Looking, typing, attaching

```bash
doz sessions @mac                            # the sessions: state (fenced, no isolation …), what the agent is doing, folder, command
doz sessions @mac --json                     # each with its folder, argv, when it was opened, its fence and capabilities
doz attach @mac build                        # Ctrl-] opens the menu: switch, watch, restart, end, keep running, detach
doz attach @mac build --watch                # read-only: nothing typed reaches it, its size is never yours (Ctrl-] c takes control)
doz sessions screen @mac build               # its screen as text, now
doz sessions send @mac agent --text 'run the tests' --enter
doz sessions wait @mac agent --until idle,done,blocked,error --timeout 90   # has it stopped working?
doz sessions wait @mac agent --until waiting,your-turn                      # does it need me (settled)?
doz sessions status @mac agent               # … attention: waiting on you (question) for 2m
doz sessions ref @mac agent --copy           # a paragraph another agent can act on, on the clipboard (Ctrl-] y in a terminal)
doz sessions fg @mac agent                   # continue its program after Ctrl-Z, as a shell's fg would (Ctrl-] z attached)
```

**Ctrl-Z.** A program held here has no shell above it, so the `fg` that Claude Code asks for after Ctrl-Z ("… has
been suspended. Run `fg` …") can never come. About a second after your Ctrl-Z, Dozable continues such a program itself
and says so in the frame. It does this only when you pressed Ctrl-Z while that program was in front, the screen then
asks for `fg`, and nothing of it is stopped on purpose. Nothing is typed into it. A held login shell's own jobs, and
programs that use Ctrl-Z for something else, are left alone. `doz sessions fg @mac S` (or **Ctrl-] z**) continues a
suspended or stopped program at any time, except a fenced one stopped for a git change (above): that one continues only
with `doz sessions resume`. See [Terminals and sessions](07-terminals-and-sessions.md#ctrl-z-in-a-session).

`doz sessions @mac --json` gives a running session's `cwd` too when its program is no longer in the folder it started
in (a shell that `cd`s) — read from the process only, nothing is run in the folder. The frame of an attached terminal
shows that folder after the session's name ([Terminals and sessions](07-terminals-and-sessions.md)), and `doz sessions
ref @mac S --as folder` gives it.

`doz sessions @mac` has an ATTENTION column beside AGENT: **waiting on you** (with why), **your turn** (it finished
and you have not looked yet), **working**, **idle**, or — for a program that says nothing. An attached terminal's
frame says the same, its "◆ waiting on you" flashing when it starts waiting and a turning "⠋ working" while it works, and the dashboard too (see
[What it needs from you](07-terminals-and-sessions.md#what-it-needs-from-you)).

These are the same commands as for a sandbox's sessions ([Terminals and sessions](07-terminals-and-sessions.md)).
Looking (`doz sessions @mac`, `screen`) never starts a daemon. `doz ls` ends with one line for this Mac: how many run,
fenced or not.

### When the program is not running

A session on this Mac is more than its program: its record keeps the command, the folder, the fence, its grants and the
conversation, and the program comes and goes. When the program ends while you are attached with `doz attach` — Ctrl-C
twice in Claude Code, `/exit`, a crash, or `doz sessions end` from another terminal — the terminal stays attached. Over
the bottom of its last screen it draws a panel that says what happened and what comes next:

```
 ─ deckosaurus · not running ──────────────────────────────
   Claude Code exited (exit 0) at 08:41.
   Kept: restarting in 2 s — the same conversation.

   r restart now    e end (no restart)    d detach
 ──────────────────────────────────────────────────────────
```

What it says, by state:

| It says | When | What comes next |
|---|---|---|
| Kept: restarting in N s | kept, and its restart is due (it counts down) or under way | the new program, in this terminal |
| Kept, and waiting before it restarts | kept, and it waits for something (your login, your consent, a question, its conversation open elsewhere) | that thing; or you |
| Kept, but stopped restarting | kept, and it died too often | you (`r`) |
| Kept to restart only when it fails | kept with `restart: on-failure`, and it exited cleanly | you (`r`) |
| Ended by you | you ended it (`doz sessions end`, or `e` here) | you (`r`) |
| Not kept | not kept, and its program ended | you (`r`, or `k` to keep it running) |

The keys (only those that apply are offered):

- **r** restarts it now — exactly `doz sessions restart @mac SESSION` (Claude Code continues the same conversation). Its
  new program appears in this terminal.
- **e** ends it while a kept restart is pending — exactly `doz sessions end @mac SESSION --yes`: the restart is
  cancelled, the session stays kept and is not restarted until you start it.
- **k** keeps it running and starts it — exactly `doz sessions keep @mac SESSION`, then the restart.
- **d** (or Ctrl-] twice) detaches, with exit status 0. Ctrl-] still opens the menu, to move to another session.

A terminal that is watching (`--watch`, or **w** in the Ctrl-] menu) only looks: **r**, **e** and **k** do nothing there
(the panel says so) until you take control with Ctrl-] **c**. With the frame on (`ui.terminal_frame`), the panel takes
the whole screen while it shows, and the frame's row comes back with the program.

Each key goes to the daemon as its command does; if the daemon refuses (a permission, a session that changed), the
panel says why. When another terminal or the keeper starts the session again, its program appears here too. Resizing
the terminal draws the panel again at the new size.

**It moves only while you watch.** With room for the Dozable wordmark and 256 colours or more, the wordmark grows from
the ground, stands, and sinks back, again and again — but only while someone is plausibly watching: the terminal has
focus (when it reports focus), the Mac is unlocked and its screen is yours, you used it in the last minute and a half,
and you pressed a key in this terminal in the last five minutes. Otherwise it stands still, and so it does with
`ui.motion reduced` (`doz config set ui.motion reduced`, or `DOZ_MOTION=reduced`), with colour off and in 16 colours;
`ui.motion always` animates it whenever it shows (a recording, a demo). Each
cycle it is drawn and erased in another style — the pixels growing from the ground, a scan line, letters sliding in and out,
rows from alternate sides, a game of pong played where the word stood, a sine wave, rain, a typewriter,
a wave of visitors marching across, a starfield the word assembles out of, a beetle nibbling the letters, a moth that
lands on one, ants carrying the pixels, a spider on its thread, and a bulldozer that shoves the word off the edge — which
now and then also clears the word in place of another style's own ending — and a steam train that sets the letters
down, followed by a bullet train that tears them away;
`ui.wordmark_animation` keeps one style (or `random`).

**For an agent (or a script).** The panel is drawn only in an attached terminal; it is never part of the session, so
nothing typed with `doz sessions send` can press its keys (a session with no program refuses `send`: "not running").
`doz sessions screen @mac SESSION --json` carries the same facts as data in `panel`: `state` (as in the table above),
`reason` (`crashed` for a non-zero exit), `program`, `exitCode`, `at`, `kept`, `restartIn` (seconds, during a kept
countdown), `pending` (`restarting` when a restart is under way), `why`, `says` (the panel's lines) and `actions` — exactly
the keys the panel offers, each with its `key`, `id`, `label`, `does` (the panel's own words) and `command` (what to run
instead of pressing it; none for detach). While no program runs, `panel` is the source of its state (`status`, which
the program reports, has none). Without `--json`, one line on stderr says the same in words.

This is for `doz attach` on a terminal. A foreground `doz run @mac … -- CMD` still ends when its program does, with the
program's exit code, and so does `doz attach` when its output is not a terminal (a pipe or a file). A sandbox's sessions
end the attach as before.

## What `@mac` is, and is not

- **It is a place, not a sandbox.** Its name starts with `@`, so it can never be a sandbox's name (those are `a-z`,
  `0-9` and `-`). Only the session commands take it — `doz run`, `doz attach`, `doz sessions` — and `doz net` for a
  fenced session (`--session`). Every other command (`doz exec`, `doz start`, `doz sleep`, `doz key`, …) refuses it.
- **Its environment is built new.** The program gets `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`, `LANG`, `LC_*`,
  `TERM=xterm-256color`, `COLORTERM=truecolor` and `PATH` — nothing else of the environment `doz` was started from.
  `PATH` is your login shell's, read once. A fenced session adds its own: the proxy, its caches, its certificate, its
  agent's settings folder (and no `SSH_AUTH_SOCK` unless `--ssh-agent`); an unfenced one gets your `SSH_AUTH_SOCK`. Add
  what you need with `-e NAME=VALUE`. The markers that tell a program it runs inside Claude Code (`CLAUDECODE`,
  `CLAUDE_CODE_*`) are never passed on, and `-e` refuses them; a fenced session also refuses `-e` of a login
  (`ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, `GH_TOKEN`, …) — the proxy brings those.

## In the dashboard

`doz ui` lists these sessions on its **Sessions** page (`#/sessions`, near the top of the sidebar, with how many wait on
you) together with every sandbox's — see [Sessions](06-the-dashboard.md#sessions). A session that is an agent of a
workspace is also under that workspace in the sidebar. Each one is a row: its picture, what its agent is doing, its
program, where it runs — the Mac's name and its folder, `m1max · ~/src/my-app` —, one isolation chip (**Fenced** or
**No isolation**; **permissions bypassed** too when its own command line bypasses them) and what made it (**doz hold**,
**doz run** or **workspace W**). **Mac** in the filter shows only these.

- **A click on a row** opens its pane at the top of the page, **watching**: nothing you type reaches it. The pane's head
  says where it runs and its chips — **Fenced**, **Fenced (Xcode)**, **Guard rail (Simulator)**, **Keychain open**,
  **Shared config**, **GitHub: push**, or **No isolation** — and marks for news: network waiting for a daemon, refusals
  seen, **Stopped: git config**. Its tabs: the screen, **What it can do** (the capabilities; the bridges' switches
  change live), **Network** (its permissions, read-only, with the `doz net` commands; its connections and the fence's
  refusals), **Conversations**. Its address is `#/sessions/mac/SESSION`.
- The pane's two-state toggle, **Watching** | **Controlling**, says which it is and switches: Controlling attaches for
  real (the row's **⋯ › Control** does the same). It is offered only to a browser that may type into these sessions, and
  only while the session runs.
- **⋯** (on the pane and on the row) holds the rest: **Restart…** and **End…** (each asks first), **Keep running** (or
  **Stop keeping it running**; this Mac's own browser only), **Forget…** for an ended one in no workspace, and **Put in
  a workspace…** for a loose one.
- **Ended sessions leave the list.** They fold into **Recently ended** below it, closed until you open it: the newest
  few, each with **Restart…** and **Forget…**, and **Clear ended…** (this Mac's own browser only), which forgets every
  ended or gone one that is in no workspace: the dialog names each, says a gone one can no longer be restarted, and their
  conversations are carried back first. Nothing is forgotten by itself; a running session, or one that is an agent of a
  workspace, is never forgotten here (its workspace forgets it). In a terminal: `doz sessions @mac --forget-ended` (it
  lists them and asks once; `--dry-run` only says, with no daemon; `--yes` does not ask) or `--forget SESSION`. A second
  run forgets nothing.
- **New session on** the Mac's name **…** (this Mac's own browser) is the five-case guide above (its folder starts as the
  newest session's, never a temporary folder): it shows the command, **Copy**,
  and **Open in Terminal** for the plainly fenced cases (Plain agent, Web / Node, Swift / Xcode without the Simulator
  or the Keychain, private settings). Anything with less of a fence is copy-only, so no single click starts it.
- **When one starts waiting on you** — a permission, a question, a sign-in — a notification in the corner names it on
  whatever page you are, with **Open**; see [When an agent waits on you](06-the-dashboard.md#when-an-agent-waits-on-you).

**Your other browsers** (the dashboard's LAN option, [The dashboard on your other devices](25-doz-serve.md)) do not get
these sessions unless you say so — a browser on your network typing into one is typing on your Mac. The setting
`serve.mac_sessions` decides, on the Mac (never from a browser):

| `serve.mac_sessions` | what another computer's browser may do |
|---|---|
| `off` (the default) | nothing — Sessions lists only the sandboxes' sessions |
| `watch` | list them and watch them (read-only); no typing, no Restart, End, Resume or bridge switches |
| `interactive` | everything this Mac's own browser does with them, except New session, Keep running and Forget |

```bash
doz config set serve.mac_sessions watch        # applies at once
```

This Mac's own browser (`doz ui` on the Mac) always has them. A sandbox never reaches any of it.

## Bypass only when asked

Dozable never adds a flag that skips an agent's permission questions for a session on the Mac. If the command you give
asks for it itself — `claude --dangerously-skip-permissions`, `claude --permission-mode bypassPermissions`,
`codex --dangerously-bypass-approvals-and-sandbox` — that is your choice and it is allowed, and the session is marked
**permissions bypassed**: once on `doz run`'s output, and in `doz sessions @mac` (and `"bypassed": true` in `--json`)
for as long as it is listed. Fenced, the fence still holds; unfenced, such an agent can harm your Mac.

The one exception is **`doz hold agy`** (Antigravity): it runs
`agy --dangerously-skip-permissions --settings '{"enableTerminalSandbox":false}'` — its approvals off and its own
terminal sandbox off, because that sandbox blocks the network, builds and `.git`. It is marked **permissions bypassed**
like any other. `doz hold agy --fenced` keeps the same command inside Dozable's fence. A session that runs a plain `agy`
(one started as `doz hold agy -- agy`, or before `agy` was a built-in) keeps its own command until you ask:
`doz hold agy --restart-built-in` restarts it with the built-in's flags — the same exception, so the same rules for who
may (you, an agent that runs as you, or a trusted agent).

## Antigravity (agy) on this Mac

`doz hold agy` holds Google's Antigravity CLI in a session of its own, in the folder you are in (`my-app-agy`):

- **Its state** shows in the AGENT column (idle, working, done, blocked, error), and `doz sessions wait @mac my-app-agy
  --until idle` waits for a turn to end. Each start shows **blocked: needs sign-in** for a moment, then idle — never
  "waiting on you" (a sign-in counts only once it has lasted a few seconds). Its answers and the titles its model writes
  are never shown or kept; only a question it blocks on is.
- **Its folder** is trusted for that session only (the setting `agent.pre_trust`, on by default): the folder is given
  in the session's own settings — nothing is written to `~/.gemini`. With `doz config set agent.pre_trust false` agy
  asks "Trust this folder?"; the session shows blocked, and `doz sessions answer @mac my-app-agy trust` answers it (only
  while that question shows).
- **It starts full screen** (the setting `agent.agy_full_screen`, on by default): the mouse works in it, and you select
  text by holding Shift or Option. `doz config set agent.agy_full_screen false` starts it inline, without the mouse.
  Your own `altScreenMode` in a `--settings` after `--` is kept. Every start counts: a restart, the panel's `r`, a kept
  agent's restart, `--restart-connected`, a fenced one. A command whose `--settings` is a file cannot be made full screen
  from outside; the start says so ("not full screen: its --settings is a file") — put `"altScreenMode":"always"` in it.
- **Your own settings join its one `--settings`**: `doz hold agy -- --settings '{"model":"…"}'` merges your keys into
  the built-in's (yours win), so agy gets exactly one. A settings FILE is refused there; `doz hold NAME -- agy --settings
  FILE …` runs your own command as you give it.
- **An older plain-agy session**: when the session in this folder runs `agy` without the built-in's flags, `doz hold agy`
  says so in one line and attaches as before (or shows the panel), restarting nothing. `doz hold agy --restart-built-in`
  restarts it with them — permissions bypassed (marked), its own terminal sandbox off — and its conversation continues
  (`-c`); `doz hold --list` then says **hold (the built-in agy)**. Run again, it says nothing needed restarting.
- **Remote Control** (the setting `agent.agy_remote_control`, on by default): every start of an agy session, fenced too,
  turns on agy's own Remote Control (`--remote-control` at the end of its start; the saved command stays as it was), and
  the session's capabilities say **Remote Control: on**. `doz config set agent.agy_remote_control false` leaves it to
  agy's own settings. Dozable never types into agy to turn it back on. A workspace's manager and workers get it too, while
  `agent.workspace_remote_control` is on (the default); a space file's own `remote_control` wins.
- **A restart continues its conversation**: `doz sessions restart @mac my-app-agy` starts it with `-c`, agy's newest
  conversation in that folder (a `--conversation ID` in its command is kept; `--conversation ID` on the restart picks
  one). When another agy session runs in the same folder, it starts fresh instead, and says so — `-c` could open the
  other one's conversation.
- **An attached terminal** gets agy's status reports as they are written, so a terminal that reads them (Deckosaurus does) can show what agy is doing, for example in its tab title. Other terminals ignore them.
- **Fenced** (`doz hold agy --fenced`): agy needs three things a fence closes, so you give them by name —
  `--any-local-port` (its language server listens on a free port of this Mac's loopback; without it a fenced agy is not
  started, and the line says why), `--keychain` (its sign-in is in your Keychain; without it agy asks you to sign in)
  and Google's hosts in its permissions (`--permissions standard,site:daily-cloudcode-pa.googleapis.com,…` — the start
  lists the ones refused and the `doz net allow` words). For example: `doz hold agy --fenced --any-local-port --keychain
  --permissions standard,site:daily-cloudcode-pa.googleapis.com,site:aicode.googleapis.com,site:www.googleapis.com,site:oauth2.googleapis.com,site:jetski-webchannel.googleapis.com,site:play.googleapis.com`.
  It runs with a home of its own: your agy settings, keys and installation id are copied in at each start (your
  `~/.gemini` is only read, never written), and its conversations stay in that session — `agy conversations list` in
  your own terminal does not show them.
- `doz guide agy` prints this in short.

## Holding an agent from another app's terminal

Some apps give their own terminals a way for an agent to reach them — a command the agent runs to open a file in the app,
say. A program `doz hold` holds runs outside that terminal, so the app would not know it. An app that offers a handoff
sets `AGENT_HOST_HANDOFF` in its terminals, and then `doz hold claude` (or `agy`, `codex`) started there:

- asks the app what the agent needs (its variables, a folder on its PATH, a few lines for Claude Code's prompt, its
  model) and starts the agent with them — checked first; nothing that would change how the session itself is built is
  taken;
- tells the app which program it is, and says `[doz] connected to <the app>`;
- reconnects it each time you come back to it from one of that app's terminals (`doz hold claude` again, or
  `doz attach @mac SESSION`) — it then reaches the app you attached from. Detaching changes nothing;
- tells the app how to attach to it again (this `doz`, and the store it uses), so an app that restores its terminals
  can re-attach the session in the same tab after the app restarts — as one more viewer, never taking it from another;
- restarts it into the terminal's app with **Ctrl-] r** (or the panel's r) — a session started without the handoff is
  told so at attach. `doz hold claude --restart-connected`, run in one of the app's terminals, does the same without the
  menu: it restarts a session that started without the handoff into this terminal's app (its conversation continues)
  and attaches, or attaches and says why it restarted nothing. `doz hold --list --json` says which sessions started
  with a handoff (`startedWithHandoff`).

The app decides whom it lets in; Dozable only hands it the program's process number. The lines for the prompt are
passed on the agent's command line, which other programs of yours can see (`ps`): an app must never put a secret there. A fenced session never takes a
handoff (it says "fenced: not connected"). `doz config set mac.terminal_handoff off` turns it off.

## Sleep, logout, restart

- **Sleep and closing the lid: kept.** Each session is held by its own small process (`deckhold-mac`), which simply
  pauses with the Mac.
- **The daemon: not needed to keep them.** The holders are not the daemon's children. `doz daemon stop` says how many
  sessions on this Mac keep running; the next daemon finds them again (same program, same screen). A fenced session's
  network waits for a daemon: its connections are served when one runs again.
- **Logout and restart: gone.** Logging out or restarting the Mac ends every program, sessions on the Mac included.
  Afterwards `doz sessions @mac` lists them as **gone**; `doz sessions screen @mac NAME` shows the screen saved last,
  and `doz sessions restart @mac NAME` starts the same program again in the same folder. The variables you gave with
  `-e` are not kept (they might be secrets): give them again with a new `doz run`.
- **Claude Code comes back on its own conversation.** Dozable notes which conversation a Claude Code session holds
  (from Claude's own record of it, nothing else of its folder) and a restart resumes exactly that one: a session
  started as `claude --session-id ID --remote-control admin` restarts as `claude --resume ID --remote-control admin` —
  the same conversation, and with it the same Remote Control session. **Remote Control is on by default**: every start of
  a Claude Code session you hold or run here adds `--remote-control` at the end of its command (the setting
  `agent.claude_remote_control`; not when its command has it, runs a subcommand or `-p`; not when it is fenced — it gets
  this Mac's login as `CLAUDE_CODE_OAUTH_TOKEN`, which Claude Code counts as inference-only, and its start says so). A workspace's manager and
  workers get it too, while `agent.workspace_remote_control` is also on (the default); a space file's own
  `remote_control: true` or `false` wins over both. The saved command stays as it was, and a dropped Remote Control is turned back on as for one you asked for
  (`mac.remote_control`). Off: Claude follows its own settings. A session that never talked is opened again with
  its `--session-id`; with nothing known, Claude continues the folder's newest conversation (`--continue`), or starts
  a new one when the folder has none. `--fresh` starts a new conversation.
- **A restart that fails says why.** When the program dies at once (within two seconds), `doz sessions restart`
  fails with "exited at once (exit N)" and the program's own last lines, and `doz sessions screen @mac NAME` shows
  that run's screen — never an older one.
- **A program that ended keeps its last screen.** `doz sessions screen @mac NAME` of an ended session shows what it
  left on its screen, and says "ended (exit N)" — until you end (forget) or restart it.
- **A restart keeps the session's mode.** A fenced session restarts fenced, with the same grants and its folder made
  again; one opened unfenced — every session opened before fenced became the default included — restarts unfenced.
- **An upgrade keeps fenced sessions talking.** A fenced session reaches the chat client (`dozchat`) and Dozable's git and
  ssh helper through the path of the installed `doz` that an upgrade keeps (for Homebrew, the formula's `opt` folder),
  and when the daemon starts after an upgrade it points every running fenced session at the new version, without
  restarting it. A session started by a version before this one reaches the new chat client at once; its git over ssh
  needs one restart of the session.
- `doz sessions end @mac NAME` ends a program (hang-up, then terminate, then kill; fenced, every process of its fence,
  even ones that detached). Ending one that has already ended or is gone forgets it.
- **A kept agent comes back by itself.** `doz run @mac --keep` (or `doz sessions keep @mac NAME`) has Dozable restart
  the program whenever it exits or dies, never when it is quiet: [Keep an agent running](45-keep-an-agent-running.md).

## After an upgrade: sessions on an older doz

An upgrade moves the daemon to the new doz at `doz daemon restart`, but each session keeps running the doz it started
with — its holder, the small process that owns its terminal, stays on its old build (even after Homebrew deleted that
build's folder) until the session restarts. A terminal left attached across the upgrade keeps its own build too, until
it attaches again. Dozable says so wherever the session shows:

- `doz sessions @mac` adds **on an older doz (0.60.87)** to the session's STATE (**on an older doz** when the version is
  not known, **on another build of 0.60.92** for two builds of one version), and one line under the table names the way
  to bring them up to date. `--json` has `"holder": {"version": "0.60.87", "current": "0.60.92", "behind": true}` on each
  running session; an ended or gone session has no `holder`. A session on a NEWER doz than the daemon's (an older
  daemon answers) says **on a newer doz (…)** and is never marked.
- An attached terminal's frame shows an amber **↻** just before the mouse mark, and **Ctrl-]** says what it runs and
  that **r** restarts it on the doz running now ([Terminals and sessions](07-terminals-and-sessions.md#the-frame-a-row-of-your-terminal-for-dozable)).
- `doz attach @mac NAME` prints one note before it takes the terminal (not with `-q`).

To bring one up to date: `doz sessions restart @mac NAME` (or **Ctrl-] r** in it). It ends the program and starts it
again on the doz running now, in the same folder, with the same command and mode; an agent continues its conversation
("restarted session NAME on this Mac on doz 0.60.92 — its conversation continues"). Only the turn in progress is lost,
so restart an agent while it is idle.

To bring them all up to date at once: `doz sessions restart @mac --outdated`. It lists what it would restart and what it
skips, with why, asks once, then restarts each onto the doz running now, one at a time, every one continuing its
conversation:

```
$ doz sessions restart @mac --outdated
would restart 2 sessions onto doz 0.60.92: docs, review
  skipped api (doz 0.60.87): it is working
  skipped notes (doz 0.60.87): its prompt holds text you have not sent
  skipped shell (doz 0.60.87): it reports no state, so doz can't tell whether it is busy or holds unsent text — restart it yourself: doz sessions restart @mac shell (or Ctrl-] r there)
Restart docs, review? Each continues its conversation; what they do now is lost [y/N] y
restarted docs (doz 0.60.87) onto doz 0.60.92 — its conversation continues
restarted review (doz 0.60.87) onto doz 0.60.92 — its conversation continues
```

- **Never one that is busy.** Each session is looked at twice, about a second apart, right before its own restart: a
  Claude Code agent only when its screen is idle (an empty prompt box, no turn under way, no question); a program that
  reports its state (agy, the fake agents of a script) only when it is idle or done and nothing is typed on its prompt.
  One that is working, waits for you, asks a question, stopped with an error, or holds text you have not sent is skipped,
  with why. A program that reports nothing — a shell, an editor — is never restarted by it (doz can't tell whether it is
  busy): restart it yourself. Run it again later for the ones it skipped.
- **Kept stays kept, fenced stays fenced.** Each restart is exactly `doz sessions restart @mac NAME`: the same command,
  folder, mode and conversation. A stopped-for-git session, a workspace's agent while its workspace is changing, and the
  session that runs the command itself (an agent asked to run it) are skipped.
- `--dry-run` shows the plan only (with no daemon running, nothing is started to work it out); `--yes` does not ask;
  `--json` gives `restart`, `restarted`, `skipped` (each with `reason` and `why`) and `failed`; naming sessions
  (`doz sessions restart @mac --outdated docs review`) narrows it to them. It never attaches. It exits 1 when a restart
  failed.
- **The run is the daemon's.** Stopping the command (Ctrl-C) does not stop it: the sessions it started on are restarted
  all the same. A second run while one is under way is refused (exit 3).
- **It is yours.** An agent with its own token (`--as`) restarts one session at a time (`doz sessions restart @mac NAME`,
  with the **agent.health** grant); a Claude Code agent of yours may run it, and Done for you lists each session it restarted.
- `doz daemon restart` ends with a line counting the sessions still on an older doz, and `doz doctor` shows them as a
  warning (never a failure). In the dashboard, Sessions shows a small amber **↻ older doz** chip on each such session of
  this Mac; its tooltip names both versions, and a click opens the usual Restart, which says it comes back on the doz
  running now.

## Upgrading from a version without the fence

- Sessions you opened before keep running, and keep their mode when restarted: unfenced.
- A new `doz run @mac` without a flag is now fenced. A script that needs the old behaviour — calling `doz` from inside
  the session, using your Keychain, reaching any host, writing outside its folder, running from your home — passes
  `--unfenced` (or set `doz config set mac.fence off`). A fenced session's refusal says what was refused and names
  `--unfenced`.
- An older `doz` does not know `--unfenced`: check `doz run --help` before relying on it in a script.

## The Keychain, and a daemon started over ssh

An unfenced program (or a fenced one with `--keychain`) uses your login Keychain only when the doz daemon runs inside your
logged-in session. A daemon started from an ssh connection runs where the Keychain is locked: `doz doctor` says so, and
the fix is `doz daemon restart` from a terminal on the Mac itself. macOS may also ask about a session's program on behalf
of `doz` ("doz wants to access your Documents folder") — the dialog names `doz` because it started the holder.

Attaching over ssh to a daemon the Mac's login started is fine: see
[From another computer: ssh](07-terminals-and-sessions.md#from-another-computer-ssh), which also covers the
`~/.zshenv` line that lets `ssh MAC doz a` find `doz`.

## Uninstalling

`doz nuke` ends every session on the Mac. `doz uninstall` asks whether to end them (`--yes` ends them); left running,
no `doz` can reach them again once the store is gone.
