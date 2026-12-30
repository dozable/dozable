# Terminals and sessions

A **session** is a terminal program running inside a sandbox: a shell, `claude`, `pi`, a dev server.
Sessions live in the sandbox, not in your terminal: you **attach** to one, **detach**, come back
later from another terminal or the browser, and it keeps running the whole time — even while the
sandbox sleeps or hibernates.

## Concepts

- **The image's own session** is called `claude`, `pi` or `shell` (a login shell) depending on the
  image. `doz up` and `doz attach NAME` use it.
- **Several people or windows can view one session.** What's typed in either shows in both.
- **The screen is kept inside the sandbox**, so attaching from anywhere shows the current screen at
  once, redrawn for your window's size.
- **Bridges.** A session's terminal is also how a program reaches your Mac for two things: copying to
  your clipboard, and opening a web page in your browser. Both are shown to you every time and can be
  turned off. See [the clipboard](#the-clipboard) below and
  [Signing in from a sandbox](11-signing-in-from-a-sandbox.md).
- **The agent says what it is doing.** Claude Code and pi tell Dozable when they are working, waiting
  for you or done, and the dashboard and `doz ls` show it. See
  [what the agent is doing](#what-the-agent-is-doing).

## In the terminal

```sh
doz attach                        # choose a session from every session you have (also: doz a)
doz attach --waiting              # straight to the one that has waited on you longest (also: doz a -w)
doz attach my-app                 # the sandbox's own session (opened first when it is not running)
doz attach my-app server          # a session by name
doz run my-app -- htop            # a NEW session running a program, attached
doz run my-app -d --session worker -- bash -lc 'make watch'    # start one in the background
doz sessions my-app               # list them
doz sessions restart my-app codex # end its program and start it again (an agent continues its conversation)
doz sessions end my-app worker    # end its program
doz sessions send my-app worker --text 'make test' --enter   # type into a session, from a script
doz sessions screen my-app worker # what its screen shows now
doz exec my-app -- ls /workspace  # a one-off command: no terminal, output and exit code pass through
```

- `run` starts the program with no shell in front of it; write `bash -lc '…'` if you want one. It
  exits with the program's exit code.
- `exec` is for scripts: no terminal and no input; stdout, stderr and the exit code pass straight
  through. On agent images it runs as the agent's user in `/workspace`; `--user root` for root.
- **`exec` stops a command after 120 s** unless you pass `--timeout SECONDS`: the command is killed and `doz` exits 124
  (`"timedOut": true` in `--json`), saying so on stderr with what to do instead. Anything the command left running
  (a browser a render started, say) is reaped by the sandbox's init, never left `<defunct>` — in a sandbox started
  with 0.52.55 or later; one booted by an older build reaps from its next start. The time counts from when `doz`
  started, a wake or a start included. For a long
  job — a build, a test suite, a video render — give it room (`doz exec my-app --timeout 1800 -- make render`), or run
  it as a session in the background and come back to it: `doz run my-app -d --session render -- make render`, then
  `doz sessions screen my-app render`.
- A paused or sleeping sandbox is woken first; a sandbox that is off is started by `run` and `exec`
  (`--no-wake` and `--no-start` refuse instead).
- A program the sandbox does not have is said plainly — "`sudo` is not installed in this sandbox's
  image (not on its PATH)" — and `doz` exits `125`. There is no `sudo` in the lab; it isn't needed
  there: `exec` already runs as root unless `--user` names another user.

### Choosing a session: `doz attach` with no name

`doz attach` (or `doz a`) with no name fills the terminal with every session you have — on this Mac (`@mac`) and in
each sandbox — in the same order as the Ctrl-] menu: the ones waiting on you first (the longest wait at the top), then
the ones whose turn it is, then the rest. Each row says where the session runs, what it is doing, how long it has
waited, and its folder.

The rows are numbered, as in the Ctrl-] menu, and each key acts at once:

- **↑ / ↓** (or Ctrl-P / Ctrl-N, Home / End) choose a row.
- **Enter** or **c** attaches to it in control, as `doz attach PLACE SESSION` would — the Ctrl-] menu then works as
  always. **w** attaches to it watching (read only, as `--watch`).
- **1–9** attach to that row in control; **Shift-1–9** watch it. A terminal sends Shift-1–9 as `!@#$%^&*(` on a US
  keyboard; with another layout, use **w**. Shift-Enter watches too, where the terminal tells it apart from Enter.
- `doz config set ui.picker_default watch` (or `doz attach --watch`) swaps them: Enter and 1–9 watch, Shift-1–9 take
  control. **c** and **w** always mean control and watch.
- **/** opens a filter line at the bottom: what you type (any character, digits and c and w too) keeps only the
  sessions whose name has it; Backspace edits it, Ctrl-U clears it. **Enter** goes back to the keys above on the
  narrowed list, numbered from 1; **/** edits the filter again.
- **Tab** opens a box over the list with the highlighted session's details: its state and for how long, its program,
  where it runs, its fence, its folder, how many terminals are attached, when it started and last reported what it was
  doing (each only when known). ↑ / ↓ move the highlight and the box follows; Enter, c, w, 1–9 and Shift-1–9 act as
  above (never typing into the filter); Tab closes it. On a short terminal the box takes the whole screen.
- **Esc** steps back: it closes the box, then clears the filter; with neither, **Esc** leaves. **Ctrl-C** always leaves,
  and your terminal is as it was.
- A session in a sleeping sandbox is listed as asleep; choosing it wakes the sandbox. Ended sessions are not listed.
- On a terminal of at least 48 columns and 18 rows the list has the Dozable wordmark at the top, as the Ctrl-] menu
  does. `doz attach --no-wordmark` leaves it off.
- With no session at all it offers to start one in this folder: `h` for a shell (`doz hold`), `c` for Claude Code
  (`doz hold claude`), any other key to leave.

`doz attach --waiting` (`doz a -w`) skips the list and attaches to the session that has waited on you longest. When
nothing is waiting it says so and exits 2.

Not on a terminal (a pipe, a script), `doz attach` with no name prints the same list as a table and exits 64 — name the
session to attach. `doz attach --json` prints it as a document (`{"sessions": [{"place", "session", "state", "words",
"since", "folder"}]}`), in the same order.

### Copying files in and out: `doz get`, `doz put`, `doz cp`

```sh
doz get my-app report.md                  # out of the sandbox, into the current folder (a path relative to /workspace)
doz get my-app /workspace/site ./backup/  # a folder, whole, into ./backup/site
doz get my-app out.csv results.csv        # a new name
doz put my-app ./data                     # into the sandbox: /workspace/data
doz put my-app notes.md /tmp/n.md         # somewhere else, under a new name
doz cp my-app:/workspace/report.md .      # the Docker spelling: NAME:PATH on one side (NAME: alone is /workspace)
```

- They work in every sandbox, **an isolated one included** — the way files come out of a try made with
  `--isolated`. A sleeping sandbox is woken and one that is off is started, as for `exec` (`--no-wake`,
  `--no-start` refuse instead).
- Into an existing folder the item keeps its name; otherwise the last part of the destination is its new
  name. **What is already there is not replaced** unless `--force` (a file replaces a file; a folder is
  merged into a folder, files of the same name replaced — never a folder over a file).
- File modes are kept (an executable stays executable). On your Mac the files are yours; in the sandbox
  they belong to the image's user — or to root where that user cannot write (it says so).
- **Only what you named is written.** On the Mac the copy is unpacked in a temporary folder beside the
  destination, checked, then moved into place; nothing is ever written into Dozable's own store. A folder
  holding a link that points outside it is not copied, either way (the copy says which link).
- A large copy shows its progress; `--json` gives the result as data.

### Looking at the files: `doz files`

```sh
doz files my-app                 # /workspace: kind, size, modified, name (a link with its target)
doz files my-app src             # a folder in it (relative to /workspace, or /workspace/src)
doz files my-app src --watch     # then a line each time that folder's listing changes (Ctrl-C stops)
```

- **A shared folder is read on your Mac**, whatever the sandbox is doing: nothing is started or woken,
  and no Dozable daemon is started to answer. It shows what the sandbox sees: with
  [folder rules](20-workspace-rules.md) a hidden name is not there, a locked one is listed as
  `locked`, a read-only one is marked `read-only`. A link is shown with its target and never followed; a
  folder through a link (or `..`) that leads outside the shared folder is not listed.
- **`--watch`** watches the folder on your Mac: a quarter of a second of changes is one line, whether the
  change was made on the Mac or inside the sandbox. Nothing is watched inside the sandbox, so a sleeping
  sandbox stays asleep. `--json` gives the list, or one JSON line per change.
- **An isolated sandbox** keeps its files on its own disk: they are listed from inside it while it runs (as
  the image's user) and never watched — list again to see what changed. While it is asleep or off it is not
  woken to answer; start it first.

### Changing the files: `doz files mkdir|new|mv|rename|rm|open`

```sh
doz files mkdir my-app notes            # a new, empty folder (its parent must be there)
doz files new my-app notes/todo.md      # a new, empty file
doz files rename my-app notes/todo.md plan.md
doz files mv my-app notes/plan.md docs/plan.md
doz files rm my-app old.txt             # asks first (--yes does not); a folder with anything in it needs -r
doz files open my-app docs/index.html   # on your Mac, in its default app; --reveal shows it in the Finder
doz files open my-app                   # the folder in the Finder
doz files open my-app --app cursor      # the folder in your editor (a folder or a file in it too)
doz files editors                       # the editors --app can use on this Mac
```

- **Nothing is ever replaced**: a new file, a new folder or a move to a name that is there is refused.
  `/workspace` itself is never renamed, moved or deleted, and a folder never goes into itself.
- **A shared folder is changed on your Mac**, in any state of the sandbox — nothing is started or woken,
  and no Dozable daemon is started for it. Only the shared folder is touched: a link is never followed (deleting
  a link deletes the link, never what it points to) and a path that leads outside the shared folder is
  refused. The [folder rules](20-workspace-rules.md) apply as in the sandbox: a hidden item is not there,
  a locked or read-only one is not changed, a new name the rules would hide, lock or make read-only is
  refused, and a folder holding something the rules protect is not moved or deleted.
- **An isolated sandbox** is changed from inside, as the image's user, while it runs; asleep or off it is
  refused (and stays as it is).
- **`open`** follows the rules of the agent’s own opening ([Opening your folder's files on your Mac](#opening-your-folders-files-on-your-mac)):
  `sandbox.open_files` on, documents only, never a program; a folder opens in the Finder. An isolated
  sandbox's files are inside it — `doz get` copies one out.
- **`open --app EDITOR`** opens the shared folder — or a folder or a file in it — in an editor: one Dozable knows
  that is installed on this Mac (`vscode`, `cursor`, `zed`, `windsurf`, `xcode`, `sublime`, `nova`, `bbedit`,
  `intellij`, `pycharm`, `webstorm`, `goland`, `textmate` — its id or its name, `"Visual Studio Code"`), or an
  app you listed in `bridges.open_apps`. An editor opens text, so any file that is not a program opens; never an
  executable, a script (`#!`), an app or an installer. The folder rules, `sandbox.open_files` and isolation
  apply as above. `doz files editors` lists what `--app` takes here.

### The Files tab

The sandbox page's details have a **Files** tab: the tree of `/workspace`. A folder opens on a click (or
→, Enter); while the tab is shown, open folders are watched, so a change made on the Mac or inside the
sandbox appears by itself (an isolated sandbox: Refresh). Which folders are open is kept per sandbox, so a
reload, another browser or a restarted `doz ui` shows the same ones open. The head's buttons make a file or a
folder in the selected folder; each row's ⋯ opens it on the Mac (a folder or a file also in each editor
installed — **Open in Cursor**, …), shows it in the Finder, copies its path,
renames, moves or deletes it (a box to tick first) — the same rules as the commands above, and nothing done
here starts a daemon or wakes the sandbox. A row dragged onto a folder is moved there. Locked and read-only
items are marked and cannot be changed here. An isolated sandbox that is not running says so, and nothing in
it is asked.

**Open folder** (the folder icon beside Open in Terminal, on the right of the terminal strip) opens the
whole shared folder on this Mac: **Show in the Finder**, or **Open in &lt;editor&gt;** for each editor installed.
The editor you used last comes first next time (this browser remembers it). An isolated sandbox has nothing
on this Mac, so the button is disabled and says why; a browser on another device (`doz ui --lan`) does not
show it.

### Restarting or ending a session

`doz sessions restart NAME SESSION` ends the session's program and starts **the same program again**, in
the same session, folder and user — the screen you are attached to comes back with it. For the sandbox's
own agent session it **continues the conversation**: Claude Code with `--continue`, Codex with
`resume --last`, pi with `--continue` — only the turn in progress is lost. `--fresh` starts a new
conversation instead. Use it when a program is stuck, or after a wake left it in a broken state.

`doz sessions end NAME SESSION` only ends it. Both hang the program up the way closing its terminal does,
then terminate it, then kill it if they must; anything attached sees it end. Both ask first on a terminal
(`--yes` does not), need the sandbox **running** (they never wake it). `restart` then attaches when you run it
in a terminal; from a script (stdin or stdout not a terminal), with `--json` or with `-d` it restarts the
session and returns (`--json` answers with the result) — `--attach` attaches even without a terminal.

What a restart runs is what the session was opened with, as Dozable recorded it then; variables given with
`-e` are not kept (it says so), and a session opened by an older doz cannot be restarted — end it and
`doz run` it again.

### Typing into a session and reading its screen, from a script

`doz sessions send NAME SESSION` types into a session without attaching — for a script, or another agent
driving one ([Letting another agent drive](14-letting-another-agent-drive.md)):

```sh
doz sessions send my-app worker --text 'make test' --enter
doz sessions send my-app claude --text "$(cat prompt.md)" --paste --enter   # a bracketed paste
doz sessions send my-app claude --keys esc                                   # a key alone
echo 'yes' | doz sessions send my-app worker --text - --enter                # the text from stdin
doz sessions send my-app worker --text 'ls' --enter --then-screen            # and the screen a moment later
```

- In this order: the text, then each key of `--keys` as given (`enter`, `tab`, `esc`, `backspace`, the
  arrows, `home`, `end`, `pgup`, `pgdn`, `ctrl-<letter>`, `f1` to `f12`), then `--enter`. At most 64 KiB.
- It returns once the session's holder has every byte for the program's input — that proves the bytes
  arrived, not that the program acted on them. `--then-screen` (or `--then-screen=MS`) waits and prints
  the screen as it is then, so a script can check; with `--json` it is under `"screen"`.
- A sleeping or hibernated sandbox is woken first (`--no-wake` refuses, exit `3`); one that is shut down
  has no sessions (exit `3`); a session that is not there or has ended is exit `2`.

`doz sessions screen NAME SESSION` prints the session's screen as it is now: its rows as text, nothing
else (`--json` adds the cursor, the size, whether it is the primary or alternate screen, and the session's
status). A sandbox that is asleep or hibernated is not woken: you get its last saved screen, and stderr
says it is not live — `--wake` wakes it first and reads it live. A sandbox named `send` or `screen` is
listed with `doz sessions ls send`.

`doz sessions wait NAME SESSION --until done` waits until the session's program reports one of the states you
name (`idle`, `working`, `done`, `blocked`, `error` — what the AGENT column shows), as a comma list or `--until`
again: `--until idle,done,blocked,error` asks "has it stopped working?" in one call. The state now counts, so it
returns at once when it is already there. From a script (no terminal), `doz sessions end` and
`doz sessions restart` need `--yes` (they ask otherwise, and with no terminal to ask, refuse with exit `5`). `--timeout S` gives up after S seconds
with exit `124`. The sandbox must be running (a wait never wakes it); only agents that report their status ever
arrive.

All of these work the same for a session on your Mac itself — `@mac` as the place — fenced by default, or with no
isolation at all with `--unfenced`: see [Sessions on this Mac](34-sessions-on-this-mac.md).

### Leaving: the Ctrl-] menu

Press **Ctrl-]** in an attached session. A panel grows up from the bottom of your terminal: the session, where it
runs, what its program is doing and whether you are in control or watching, then the sessions of the same place —
the one you are on is marked "← here" — and the keys:

```
╭─ studio ──────────────────────────────── this Mac · fenced · Dozable™ v0.60.40 ─╮
│ ● Claude Code · idle · kept running · you are in control                        │
│                                                                                 │
│ Sessions on this Mac                                                            │
│ ▸ 1  studio    idle     ~/doz-workspaces/studio  ← here                         │
│   2  engine    working  ~/projects/engine                                       │
│   3  svc-gweb  running  ~/doz-workspaces/studio                                 │
│                                                                                 │
│ ↑↓ choose • enter switch • w watch • r restart • e end • k stop keeping         │
│ y copy • t frame theme • d detach • esc back                                    │
╰───────────────────────────────────────────────────────── Ctrl-] again detaches ─╯
```

| key | what it does |
|---|---|
| **↑** / **↓**, **Enter** | choose a session in the list, and switch this terminal to it (in control, or watching, as now) |
| **1**–**9** | switch to that session at once |
| **n** / **p** | move this terminal to the next / previous session |
| **w** / **c** | watch this session (read-only) / take control of it again — see below |
| **r** | restart its program — after a question; Claude Code keeps the same conversation |
| **e** | end its program — after a question; it stays ended until you start it |
| **q** / **Q** | quit: end it and go back to your shell (a held session is released and forgotten) — **q** after a question, **Q** (Shift-Q) with none |
| **k** | keep it running (restarted whenever it exits), or stop keeping it — a session on this Mac |
| **z** | continue its program after Ctrl-Z — what a shell's `fg` would do (see "Ctrl-Z in a session", below); not while watching |
| **y** | copy a reference to this session — for another agent, its commands, its name, its folder (see "Copying a session's reference", below) |
| **t** | the frame's theme: each one previewed with this session's words; ↑/↓ choose, **Enter** saves it, **Esc** goes back (see "The frame", below) |
| **a** | all sessions: the session picker of `doz attach` (see "Choosing a session", above) — every session on this Mac and in each sandbox; choosing one attaches to it, and **Esc** comes back to this session, in the same mode. Only in `doz attach` |
| **Ctrl-]** again (or **d**) | detach — the session keeps running |
| **Esc** | back to the session |

**r** and **e** are never one keystroke: the panel asks first ("End studio?"), says what happens — and, when the
agent is working, that what it is doing is interrupted — and **y** does it, **n** or **Esc** goes back. They do
exactly what `doz sessions restart` and `doz sessions end` do; a refusal is shown in the panel. Watching does not take
them away: a watcher may restart, end or keep a session too, after the same question. Any other key is ignored, so a
stray key never closes the panel.

On a large terminal the panel has Dozable's wordmark at its top and explains each key on its own line; as the
terminal gets smaller the wordmark goes, the keys go on one or two lines and the list shows fewer sessions (it scrolls,
and says how many more there are). The program always keeps at least four rows of its screen above the panel; when
even the smallest panel does not fit, the menu is the one line it has always been, over the bottom row:

```
 doz: d detach · n next · p prev · s sessions · a all · w watch · Esc back
```

(there **s** lists the sessions on that line, and a number switches; **a** opens the picker). The panel slides up as it opens unless colour is
off or `ui.motion` is `reduced`.

While the menu shows, the screen is held; when it goes, the screen is redrawn cleanly from the
session's own, so nothing of the menu is left behind. **Ctrl-] twice, quickly, is always a plain
detach**, and the key works however the program has set up your keyboard (Claude Code uses the kitty
keyboard protocol, for example). The menu closes by itself after 30 seconds without a key. If your input is a pipe
rather than a terminal, Ctrl-] detaches at once.

`--detach-key ctrl-x` picks another key; `--detach-key none` has none (close the terminal to leave).

On the way out your terminal is put back exactly as it was — mouse, paste and keyboard modes — and
the last line names the shortest command that comes back: `doz up` in the project folder,
`doz attach NAME` for the sandbox's own session, or `doz attach NAME SESSION`.

### Ctrl-Z in a session

A program Dozable holds has no shell above it, so nothing can give it the `fg` a program asks for after you press
**Ctrl-Z**. Claude Code, for example, says "Claude Code has been suspended. Run `fg` to bring Claude Code back." and
waits. Dozable does it for you: about a second after your Ctrl-Z, when the program says it is suspended and asks for
`fg`, it is continued — it redraws by itself, and the frame says "claude was suspended (Ctrl-Z) — continued; nothing
here can fg it". Nothing is typed into it.

- A program that uses Ctrl-Z for something else (agy's undo; vim or less run directly) behaves as before.
- In a held login shell (`doz hold` with nothing after it) Ctrl-Z, the shell's message and its `fg` work as in any
  terminal: Dozable does nothing and says nothing.
- A program stopped on purpose — a fenced session stopped for a git config change, a debugger's stop — is never
  continued by itself. **Ctrl-] z** or `doz sessions fg PLACE SESSION` continues a suspended or stopped program at
  any time; a fenced session stopped for git continues only with `doz sessions resume @mac SESSION` (see
  [Sessions on this Mac](34-sessions-on-this-mac.md)).

### Copying a session's reference

To hand a session to someone else — most often another AI agent — press **Ctrl-]** then **y**. The panel lists what
you can copy, each with its real text cut to one row:

```
│ Copy a reference to claude                                                      │
│ ▸ 1  for an agent        A doz session `claude` (Claude Code) runs on this Mac… │
│   2  its commands        doz sessions screen @mac claude · doz sessions send @… │
│   3  the watch command   doz attach @mac claude --watch                         │
│   4  its name            @mac/claude                                            │
│   5  its folder          /Users/you/code/app                                    │
```

**1**–**5** (or ↑/↓ and **Enter**, or a click on a row) copies it, and **Esc** goes back. The panel closes and the
frame says "copied — for an agent". **For an agent** is one paragraph another agent can act on as it is: where the
session runs, its folder, and the commands that read its screen (`doz sessions screen @mac claude`), type into it
(`doz sessions send @mac claude --text "…" --enter`), wait for its turn (`doz sessions wait @mac claude --until idle`)
and watch it (`doz attach @mac claude --watch`). Paste it into the other agent and it can take it from there. **Its
commands** is those four lines alone, **its name** is `@mac/claude` (or `SANDBOX/SESSION`), and **its folder** is the
full path. A watcher may copy too.

In this Mac's own terminal the copy goes to this Mac's clipboard. Over ssh, or in a terminal that is itself inside a
doz session, it is sent to your own terminal's clipboard instead (OSC 52 — most terminals allow it, some ask first or
need it turned on); over ssh that is the computer you are typing on, not the Mac you reached. A reference never holds
the session's command line, its environment, a secret or a dashboard link. From a script, `doz sessions ref` prints
the same texts (see [Letting another agent drive](14-letting-another-agent-drive.md)).

### Watching, and taking control

`doz attach NAME SESSION --watch` attaches **read-only**: you see everything the program draws, but nothing you
type reaches it, and your terminal never changes the session's size (whoever is in control keeps theirs). It is the
daemon that holds you to it, not only `doz` — a watcher's keys and sizes are dropped before they reach the session.
It is how a person looks over an agent's shoulder, or an agent over a person's, without either getting in the way.

In the Ctrl-] menu, **w** switches this terminal to watching and **c** takes control again — the same session,
reattached in the other mode. The mode is always said: on the frame's row (below) when it is on, otherwise when you
attach and in the menu (`you are watching (read only)` in its panel, `◌ watching — read-only · d detach · …` in its
one-line form). A key pressed while watching brings the
read-only reminder back (at most every 3 seconds): on the frame's row, or over the bottom row without it. A watched
session bigger than your terminal is not scaled: the frame or the reminder starts with its size ("session 100×30 is
bigger than this terminal (60×20)"), and what is past your terminal's edge is not shown.

### The frame: a row of your terminal for Dozable

With `ui.terminal_frame` on — the default — the bottom of your terminal is Dozable's while you are attached, and
the program is told the terminal is that much shorter (`doz attach --no-frame` leaves it off for one attach,
`doz config set ui.terminal_frame off` or `DOZ_TERMINAL_FRAME=off` for good). With the default theme, **neutral**, it
is two rows — a thin line, then a dark grey bar with Dozable's words at its right:

```
───────────────────────────────────────────────────────────────────────────────────────────────────
                     Dozable  claude · @mac · ~/code/app  ● control  Ctrl-] menu ◉
```

It names the session, where it runs and its folder, the mode, and the key that opens the menu. The folder is the
one the session runs in — for a session on this Mac, the folder its program is in now, so a shell that `cd`s is
followed within a few seconds; for a sandbox's, the sandbox's folder on your Mac. On a narrower terminal the folder is
shortened from the left (`…/app`) and is the first thing to go. The neutral frame is grey, and
colour appears only where it means something: amber when you press a key while watching (it was ignored — and the
line above the warning lights up too, for the same 3 seconds) and when the session you watch is bigger than your
terminal, red when the program crashed. The line needs a terminal of at least 20 rows; from 10 to 19 rows the frame
is the bar alone, and with fewer than ten rows there is no frame — the program gets every row back until the terminal
grows again. It is drawn only on a terminal (input and output). `--no-frame` leaves it off for one attach. It applies
to every terminal attached to a session (`doz attach`, `run`, `up`, `new`), from the next attach.

The frame has seven themes (`ui.terminal_frame_theme`, or **t** in the Ctrl-] menu, which shows each one with this
session's own words, three colour chips before each — in control, watching, a key ignored — and saves the one you
pick; **←** and **→** show every sample in another state — now, working, waiting on you, your turn, stopped with an
error, idle, and with "+2 waiting" — the line under the samples says which; that is a preview only: **Enter** saves the
theme alone):

- **neutral** (the default): dark greys on a bar the width of the terminal, the words at the right;
  with 16 colours there is no bar (the quiet parts in grey, the warning yellow, a crash red);
- **plain**: coloured words on your terminal's own background
  (` Dozable  claude · @mac  ● control  ╱╱╱╱╱╱╱╱╱╱╱╱╱╱╱  Ctrl-] menu`);
- **inverse**: a solid bar the width of the terminal, blue while you are in control and amber while you are watching;
- **gradient**: a bar that shades from deep to bright blue (amber, darker to lighter, while watching);
- **segments**: a block of colour for each part — Dozable, the session, the mode and the key — with the hatch between
  them on your terminal's background;
- **badges**: the plain row, with "Dozable" and the mode as small coloured badges;
- **rule**: a line like the Ctrl-] panel's border, with the words set into it
  (`── Dozable ─ claude · @mac ─ ● control ──────── Ctrl-] menu ──`).

Each says the same words and shortens the same way on a narrow terminal: the folder goes first, then "Dozable", then the key, then
the mouse mark, and after that the end is cut with "…". With colour off (`NO_COLOR`, or a terminal without colour)
every theme is plain, one row. `doz config set ui.terminal_frame_theme gradient` sets one by hand; a theme you set
stays yours (neutral is the new default, but a `plain` you set earlier is still plain).

**The line above.** Every theme draws the thin line above its row, in its own colours — grey for neutral, a dark
blue for plain, badges and rule, and the bar's own colour for inverse, gradient and segments (amber while you watch,
like the bar) — and the part above a warning lights up in every theme. It needs 20 rows, as above. `ui.terminal_frame_border`
turns it off (`doz config set ui.terminal_frame_border off`, or `DOZ_TERMINAL_FRAME_BORDER=off`): then every theme,
neutral too, is one row and the program gets that row back. In the theme chooser, **b** turns it on or off — the
samples show it at once — and Enter saves it with the theme.

**Clicking the frame.** When the program you are attached to uses the mouse itself (Claude Code, an editor, `tmux`
with its mouse on), a click on the frame's row opens the Ctrl-] menu — the program never sees that click. A click on
the session's name, or on its folder, opens the copy choices instead (above); with **Option** or **Shift** held it
copies at once — the paragraph for an agent from the name, the folder from the folder — and the frame says "copied".
Many terminals keep Option- and Shift-clicks for themselves (selecting text, moving the cursor), so there a plain
click and a number is the way. When the program does not use the mouse, the frame gets no click at all: **Ctrl-] y**
works everywhere. And while
the menu's panel is open you can click it too: a session to switch to it, a key (**w**, **r**, **t** …) to press it,
**y** or **n** in a question, a theme in the theme chooser; the wheel moves the choice, and a click above the panel
closes it. The frame's last cell says which: **◉** when a click on the row reaches Dozable, **○** when it does not
(the program has not turned the mouse on, so your terminal keeps its clicks for selecting text). Dozable never turns
mouse reporting on for the program — only for its own panel while it is open, and puts the program's own back when
it closes. `doz config set ui.terminal_frame_mouse off` turns all of this off, indicator included.

**↻ — an older doz.** After you upgrade doz, a session on this Mac keeps running the doz it started with until it
restarts, and a terminal left attached keeps its own until it attaches again. While either is older than the doz
running now, an amber **↻** shows just before the mouse mark (or alone at the right end, with the mouse mark off):

```
                     Dozable  claude · @mac · ~/code/app  ● control  Ctrl-] menu ↻ ◉
```

It shows within a few seconds of `doz daemon restart`, with no detach. **Ctrl-]** says which it is and what to do: the
session's line ("↻ runs doz 0.60.87 — r restarts it on 0.60.92, the conversation continues": **r** then **y** restarts
it on the doz running now — an agent continues its conversation), or this terminal's ("↻ this terminal runs doz
0.60.87; doz 0.60.92 runs now — detach (d) and attach again, or reopen the app"). When the program uses the mouse, a
click on **↻** opens the restart question at once (**n** or **Esc** goes back; a click never restarts anything by
itself). On an amber watching bar it is black; with colour off it is the bare ↻; on a narrow terminal it goes together
with the mouse mark; a session whose program has ended never shows it. With the frame off, the bottom row says it once.
`doz attach` says it too, as a note before it takes the terminal (not with `-q`). Every session behind at once: `doz
sessions restart @mac --outdated` ([Sessions on this Mac](34-sessions-on-this-mac.md#after-an-upgrade-sessions-on-an-older-doz)).

The program is kept out of the row: when it clears all or part of the screen (a shell's prompt, `clear`), resets it,
or switches to and from the alternate screen (an editor opening or closing), the row is drawn again. Dozable's notices show on the frame for three
seconds: an orange block that slides in over the row's right end, the rest of the row still showing (on the two-line
frame the border above it turns orange too). The Ctrl-] menu's panel ends on the row. While the not-running panel shows, the frame stays below it and says
so — `■ ended — exit 0` in grey, or `■ crashed — exit 137` in red — so the bottom of your terminal always tells you
what the session is doing. When you leave,
your terminal gets its whole screen back and the row is cleared. If a program draws oddly with it on, `--no-frame`
(or `doz config set ui.terminal_frame off`) gives it every row again.

**When the agent needs you.** The frame also says what the agent in the session needs from you, in words (colour
never carries it alone):

```
                Dozable  claude · @mac  ◆ waiting on you  +2 waiting  ● control  Ctrl-] menu ◉
```

- **◆ waiting on you** (amber, bold): the agent asks for a permission, asks you a question, or needs a sign-in. The
  words "◆ waiting on you" flash for about ten seconds when it starts waiting, then stay lit; if you attach later you
  see them lit and steady. The session's name keeps its look. The flash pauses while the menu, the panel or a notice
  shows, and never holds back the program's own output. `doz config set ui.motion reduced` lights them at once, with
  no flash.
- **◇ your turn** (a muted green): the agent finished and you have not looked yet. It goes as soon as you attach,
  type, or open the session in the dashboard — and then everywhere says idle at the same moment.
- **◇ stopped with an error** (red, no blink): the agent stopped because of an error.
- **⠋ working** (a calm blue): the agent is at work; the dots turn, four steps a second, only that one character drawn
  again (never the program's own output held, never a byte to the program). `ui.motion reduced` shows a still
  **⠿ working**, and with colour off the word alone. It is the first of these words to go on a narrow terminal.
- **+2 waiting**: two other sessions are waiting on you. While there is room it names the one that has waited longest:
  `misty-vault waiting` for one, `+2 waiting: misty-vault` for several. It is the first of these words to go on a narrow
  terminal (after "Dozable" and the name); the attention word itself goes only when the end of the row is cut. Only the
  attached session's own state shows with `doz config set ui.attention_others off`.

While the agent sits idle, the frame adds nothing. A sign-in check that an agent makes by itself as it starts
(agy does, for a moment) never shows as waiting; a sign-in left unanswered for a few seconds does. In the Ctrl-] menu's
list of sessions, each row says the same words, and the list puts what needs you first: the sessions waiting on you
(longest first), then the one you are attached to, then those that are your turn, then the rest.

**Your terminal app hears it too.** When the session you are attached to starts waiting on you, Dozable can tell your
terminal app itself — once, with words only, never the agent's message:

- the title starts with `● waiting · ` while it waits (on by default; only while `ui.terminal_title` is set):
  `doz config set ui.attention_title off` turns it off;
- one bell: `doz config set ui.attention_bell on` (off by default);
- one notification from your terminal ("claude on @mac is waiting on you"), and on iTerm2 a request for attention:
  `doz config set ui.attention_notify on` (off by default).

The bell and the notification are off by default because they reach you even when the terminal is not in front.

### Your terminal's title

While you're attached, `doz attach` sets your terminal window's (or tab's) title, by default to
`sandbox · session · time`, for example `my-app · claude · 14:05`, refreshed each minute. When you
leave, the title you had comes back (iTerm2, Ghostty, kitty and xterm keep a title stack;
Terminal.app keeps Dozable's until something else sets one). Change it with the setting
`ui.terminal_title`, using `{sandbox}` `{session}` `{image}` `{time}` `{phase}`:

```sh
doz config set ui.terminal_title "{image}:{session} ({phase})"
doz config set ui.terminal_title ""          # leave the title to the program in the session
```

While Dozable sets the title, a program's own title (Claude Code sets one) isn't shown.

### When the sandbox sleeps

If the sandbox hibernates while you're attached, the terminal waits and reattaches by itself when it
wakes. With `--no-wake`, `attach` waits for a sleeping sandbox instead of waking it.

## Hold a program here

`doz hold` runs a program in a session on this Mac, in the folder you are in, and the same command brings you back
to it. Close the terminal, open another, type `doz hold` again: you are back in the same program, its screen as it
is now.

```sh
doz hold                          # your login shell, in a session named after this folder (my-app)
doz hold claude                   # Claude Code, in the session my-app-claude
doz hold claude -- --model opus   # the same, with words added to its command
doz hold agy                      # Antigravity (agy), in my-app-agy: permissions bypassed, its own sandbox off (marked)
doz hold web -d --keep -- python3 -m http.server 8123   # a server in the background, restarted when it exits
doz hold --in ~/src/site          # another folder
doz hold --list                   # this folder's sessions: name, state, who made it, what it runs
doz unhold claude                 # end my-app-claude and forget it (it asks first; --yes does not)
```

- **What runs.** With nothing after it, `doz hold` runs your login shell (the start line says what decided that). A
  NAME it knows — `claude`, `codex`, `agy` (also `antigravity`) — runs that program, and words after `--` are added to it. Any other NAME needs
  its command after `--` (`doz hold test -- make test`); `doz hold -- CMD` runs a command in the folder's own session.
- **The session's name** is the folder's, made a name like the dashboard's (lower-case, other characters as `-`;
  a long one shortened with a short hash), plus `-NAME` when you give one: `my-app`, `my-app-claude`. `--session S`
  names it outright.
- **Coming back.** When that session is already running in this folder, `doz hold` attaches to it — no second
  program. A different command given now is not used: one line says what is running. When its program has ended,
  you see why and can press **r** to restart it (never a silent restart).
- **Another folder.** A session of that name in another folder is not joined: `doz hold` names this one
  `<parent>-<folder>` (`work-my-app`) when that is free, and refuses when it is taken too, naming both and
  suggesting `--session`. `doz hold` only ever joins a session it started itself: one opened by `doz run`, a
  workspace's agent or manager is refused with what owns it (`doz attach @mac NAME` reaches it).
- **Isolation.** A session `doz hold` starts runs with **no isolation**, as you — your files, Keychain and network —
  in its folder (never your home). `--fenced` holds it to its folder like `doz run @mac --fenced`; the setting
  `hold.fence` (`doz config set hold.fence on`, `DOZ_HOLD_FENCE`) makes that the default; `--unfenced` decides for
  one session. `doz run @mac` keeps following `mac.fence`. A session keeps its mode when it is restarted.
- **Options.** `-d` starts it (or says it runs) and returns; `--watch` attaches read-only; `--keep` keeps it running
  (restarted when it exits or dies, never when it is quiet — as `doz run @mac --keep`); `--frame` / `--no-frame`
  decide the [frame](#the-frame-a-row-of-your-terminal-for-dozable) for this attach; `--json` with `-d` or `--list`.
  Ctrl-] opens the menu, Ctrl-] twice detaches and the program keeps running. In the menu, **q** quits and releases
  the hold session (unhold): its program ends, the session is forgotten, and the terminal goes back to your shell —
  after one question (**Q**, Shift-Q, does it with no question). `doz unhold [NAME]` does the same from the shell, for a session `doz hold` made in this folder.

## In the browser

On a sandbox's page in the dashboard:

- **Home**, the first tab, lists every session — the agent's as a card, the others as rows, each with
  a small picture of its screen, live while the sandbox runs (a picture is drawn from the session's
  screen, not a terminal of its own, so it never attaches to the session or changes its size).
  **Open** there attaches to a session (the image's own one is started if needed).
- **Watch** (a session's **⋯**) is read-only: nothing you type reaches the session, and it never
  resizes it.
- On the terminals' tab strip, **New shell** starts a new shell session (`shell-2`, `shell-3`, …); its
  **▾** › **Terminal…** starts a new session — a shell, or one running a command — and **Run
  detached…** one that runs without opening here.
- Terminals are **tabs**; **Split** shows two side by side (⇄ moves a tab across). Two tabs on one
  session are marked "shared with tab N". Closing a tab only closes the view — the session keeps
  running; closing the agent's tab brings you to Home, which says so.
- **Sessions** (near the top of the sidebar) lists every session — every sandbox's and the Mac's — waiting on you
  first, each with a small live picture; a click opens its pane right there, watching (what you type does not reach
  it), with **Controlling** a click away while it runs and **Restart session**, **End session**, **Wake** and **Open its
  sandbox's page** under its **⋯**. A sleeping sandbox's session shows the screen it saved; nothing is woken to show it.
  See [Sessions](06-the-dashboard.md#sessions).
- **Restart session** and **End session** are on a tab's **⋯** and on a session's **⋯** on **Home**
  (**End…** is on the agent's card itself) (see [Restarting or ending a session](#restarting-or-ending-a-session)). Both ask first; for
  an agent session you can choose to start a new conversation. The tab shows "Restarting the session…" and
  reattaches when the program is back, keeping what was on screen above it.

Each tab's title follows `ui.terminal_title`, like `1 · my-app · claude · 14:05`.

**A sleeping sandbox's terminal** is covered with its state; **any key you type wakes it** (or
resumes it) and the screen comes back where it was, with a note of how long it took. What your
terminal sends by itself (focus changes, colour replies) never wakes it, and neither does a watcher.

**The mouse** works as in a native terminal. A program that tracks the mouse (Claude Code does, and
tmux) gets the wheel, clicks and drags. Hold **Shift** to select text instead, or to scroll the pane.
A program that doesn't track the mouse gets nothing: the wheel scrolls the pane's own scrollback.

**Paste** is filtered: control characters that could run commands become spaces. A multi-line paste
into a program that didn't ask for bracketed paste, or one over 64 KiB, asks first; over 1 MiB is
refused. **Cmd-C** copies a selection, **Cmd-V** pastes; other Cmd shortcuts belong to the browser
(Cmd-W closes the tab — the session runs on).

**On a phone or tablet**, a row of keys sits above the on-screen keyboard while a terminal you control has the focus:
**Esc**, **Tab**, **Ctrl**, **Alt**, the four arrows, **^C**, `|` `~` `/` `-`, **Home**, **End**, **PgUp** and **PgDn**
(swipe the row for the rest). **Ctrl** and **Alt** apply to the next key, typed or on the row — tap once for one key,
twice to keep it on, a third time to let go. The row is not shown with a mouse, nor while you only watch.

## From another computer: ssh

The sessions belong to the doz daemon on the Mac, not to the terminal that started them, so you can attach to them
from another computer over ssh, with the same picker, frame and Ctrl-] menu as on the Mac. Your other computer
needs only ssh; doz runs on the Mac you connect to.

```sh
ssh -t studio doz a                              # the session picker on the Mac named studio
ssh -t studio doz attach @mac my-app-claude      # one session by name (doz attach --watch … to only watch)
ssh -t studio doz hold claude --in ~/src/my-app  # doz hold for that folder: attach, or start it
ssh -t studio doz attach my-app                  # a sandbox's session: the same, and a sleeping sandbox wakes
```

The picker lists both kinds, sessions on the Mac (`@mac`) and sessions in sandboxes, and a sandbox's agent still
signs in through the Mac's daemon, so nothing about its keys changes when you attach over ssh.

- **`-t`** gives the command a terminal. Without it ssh runs `doz` with no terminal, and attaching needs one.
- **Leaving.** Ctrl-] Ctrl-] detaches and the ssh command ends; the session keeps running, as it does when you close
  the connection or the other computer sleeps. Ctrl-] reaches doz through ssh unchanged (ssh's own escape is `~`, at
  the start of a line).
- **On the Mac, once:** turn on Remote Login (System Settings › General › Sharing › Remote Login). ssh then lets in
  the accounts it lists, with your password or, better, your ssh key.

### `command not found: doz`

`ssh MAC doz a` runs `doz` in a zsh that is not a login shell, so zsh never reads `~/.zprofile`, where Homebrew's
installer put its folder on your `PATH`. Put Homebrew on the `PATH` of every zsh instead, in `~/.zshenv` **on the Mac you
connect to**:

```sh
# ~/.zshenv: read by every zsh, including the one ssh starts for a command
eval "$(/opt/homebrew/bin/brew shellenv)"
```

On an Intel Mac, Homebrew's folder is `/usr/local`: `eval "$(/usr/local/bin/brew shellenv)"`. Without `~/.zshenv`,
name the command in full (`ssh -t studio /opt/homebrew/bin/doz a`) or ask for a login shell
(`ssh -t studio zsh -lc 'doz\ a'`).

### The daemon and your Keychain

Attach to a daemon that the Mac's own login started: the menu bar app starts it at login, and so does a `doz` command
run in a terminal on the Mac. When no daemon is running, the first `doz` you run over ssh starts one there, outside
your logged-in session, where your Keychain is locked, so sessions that need it (an agent's sign-in) cannot reach
it. `doz doctor` says so, and `doz daemon restart` in a terminal on the Mac itself puts it right. See
[The Keychain, and a daemon started over ssh](34-sessions-on-this-mac.md#the-keychain-and-a-daemon-started-over-ssh).

### Away from home

ssh needs the Mac's address. On your home network that is its `.local` name (`ssh -t studio.local doz a`). From
anywhere else, a private network such as Tailscale gives the Mac a name that works wherever you are, without opening
a port to the internet. On a connection that drops (a phone, a train), `mosh` keeps the session through sleep and
network changes: `mosh studio -- doz a`.

The dashboard reaches the same sessions in a browser, with an invite for each device instead of ssh: see
[The dashboard on your other computers](25-doz-serve.md) and its setting `serve.mac_sessions`.

## What the agent is doing

Claude Code and pi say what they are doing — **working**, **blocked** (waiting for you), **done**, or
stopped with an **error** — and Dozable shows it, whether or not a terminal is attached:

- **The dashboard**: a chip on each session's tab, on its row on **Sessions** and on its row in the
  **Sessions** tab (with the agent's own one-line message under it); a dot beside the sandbox in the
  sidebar for its most urgent session (blocked, then error, working, done).
- **A notification** on every dashboard page when an agent starts waiting on you — it names the session and where
  it runs and says what it waits for: "it needs your permission", "it has a question" or "it needs a sign-in" — and, a
  quieter one that goes by itself, when its turn ends. **Open** goes to its pane on Sessions; the waiting one goes when
  you dismiss it, open the session, or once the agent no longer waits. Each is kept on the **Notifications** page.
- **The terminal**: `doz ls` has an AGENT column (each sandbox's most urgent session), and
  `doz sessions NAME` one for each session, with ATTENTION beside it — what the agent needs from you:

```sh
$ doz sessions my-app
SESSION  PID  SIZE    CLIENTS  STATE    AGENT                      ATTENTION                    COMMAND
claude   41   120×36  1        running  blocked: needs permission  waiting on you · permission  claude --dangerously-skip-permissions
shell    88   120×36  0        running  —                          —                            bash -l
```

### What it needs from you

AGENT is the agent's own word; ATTENTION is Dozable's, settled so that a moment's blip never alarms you, and the same
in the terminal frame, `doz sessions` and the dashboard:

| ATTENTION | when |
|---|---|
| waiting on you · permission / question / sign-in | the agent is blocked on you — half a second after it says so (a sign-in after four seconds, and never in the first five of a session: agy checks its sign-in as it starts) |
| your turn | it finished (done), or stopped with an error ("stopped with an error"), and nobody has looked since |
| working | it is at work |
| idle | nothing to do — also a finished turn once you have looked |
| — | the program says nothing (Codex, a shell) |

**Looking** ends your turn: attaching (also `--watch`), typing a key, your terminal coming to the front with the
session in it, or the session's tab shown in a dashboard window that has the focus. A dashboard tab in the background
does not count, and nor does `doz sessions send` (an agent typing is not you looking). Dozable remembers a look until the
daemon restarts, so after a restart a few "your turn" marks may come back.

`doz sessions wait NAME SESSION --until waiting` (or `your-turn`) waits for the settled value — a manager agent gets the
same signal you do. `doz sessions status @mac SESSION` says it with how long: `attention: waiting on you (question) for 2m`.

`doz events` prints each change as it happens; `--json` on `ls`, `sessions` and `inspect` carries the
full status.

### Following this Mac's sessions from an app: `doz sessions watch`

`doz sessions watch @mac --json` is for an app or a script that shows what your agents on this Mac are doing. Run it
once and keep it running: the daemon pushes each change to it, so nothing polls. It prints every session first, then one
line per change, and nothing while nothing changes:

```
{"v":1,"type":"snapshot","place":"@mac","rows":[{"name":"claude","pid":4242,"ended":false,"status":{"session":"claude","state":"working","app":"claude-code","updatedAt":"…","attention":{"state":"working","since":"…"}}}]}
{"v":1,"type":"changed","place":"@mac","row":{"name":"claude","pid":4242,"ended":false,"status":{…,"state":"blocked","kind":"permission",…}}}
{"v":1,"type":"removed","place":"@mac","name":"old-shell"}
{"v":1,"type":"daemon","state":"stopped"}
```

- A row uses the same names as `doz sessions ls @mac --json`: `name`, `pid`, `ended`, `gone`, and `status` with `state`,
  `kind`, `app` (the agent), `updatedAt` and `attention`. The agent's own words (its message and title) are not in it —
  `doz sessions status @mac SESSION` shows them.
- `snapshot` replaces everything you knew; `changed` carries the whole row; `removed` names a session no longer listed.
- It never starts the daemon. While none runs it prints `{"v":1,"type":"daemon","state":"stopped"}` once and tries again
  every few seconds; when one answers (started, restarted or upgraded) it prints a new snapshot. A daemon from before
  this command says `"state":"unsupported"` instead, until it is restarted (`doz daemon stop`, and the next command
  starts the new one).
- It stops when its standard input closes (when it is a pipe or a terminal), on SIGTERM, or when the program that started
  it ends. Each line is written whole, at once.
- `"v"` is the format's version: a later version may add fields and types — skip what you do not know. Without `--json`
  it prints a short line per change for people.

Which agents say it:

| agent | reports its status |
|---|---|
| Claude Code | 2.1.295 and later (images install the newest by default) |
| pi | 1.1.0 and later |
| Grok Build | 1.0.52 and later (the version Dozable installs) |
| Codex | no — its sessions show nothing, and everything else works as usual |
| OpenCode | no (checked with 1.19.0) |
| GitHub Copilot CLI | no (checked with 1.0.96) |
| Qwen Code | no (checked with 0.25.1) |
| Goose | no (checked with 1.54.0) |
| Kilo Code CLI | no (checked with 7.8.8) |
| Mistral Vibe | no (checked with 2.26.1) |
| Factory Droid | 0.240.1 (the version Dozable installs) |
| Dirac | no (checked with 0.5.20) |
| Kimi Code | no (checked with 2.1.1) |
| Cline CLI | no (checked with 3.0.71) |
| OpenHands CLI | no (checked with 1.16.0) |
| Letta Code | no (checked with 0.34.13) |
| Docker Agent | 1.150.0 (the version Dozable installs) |
| Nanocoder | no (checked with 1.31.0) |
| mini-swe-agent | no (checked with 2.4.6) |
| Open Interpreter | no (checked with 0.0.56) |
| Crush | partly (0.98.1 reports idle and working, never done; not used yet) |
| MiMo Code | no (checked with 0.1.15) |
| CodeWhale | no (checked with 0.10.1) |
| Maki | no (checked with 0.6.3) |
| oh-my-pi | partly (18.10.4 reports idle, never working or done; not used yet) |
| Tau | no (checked with 0.4.7) |

How it works: a program reports its state with a terminal escape sequence (the *program status*
protocol, OSC 7501) — but only after the terminal answers that it understands it. Dozable's session
keeper inside the sandbox answers and keeps the latest report of each session, so the status is
there while you are detached, and after a sleep or a hibernation the agent carries on reporting. The
sequence itself still reaches your terminal unchanged when you are attached. A session's status ends
with its program, except **done** and **error**, which stay until the session starts something new
or the sandbox shuts down.

Limits:

- the agent's message is its own text, shown as plain text and never written to Dozable's log. A finished agent's
  message is never shown or kept at all (agy's is its whole answer), and agy's working message and title — words its
  model wrote — neither; a blocked agent's question still shows where it did;
- tmux does not pass the status through, so a session running inside tmux shows none: tmux (3.8 too) drops
  the sequence, and the agents send it plain. tmux's `allow-passthrough` would not change that — it only
  passes on a sequence a program wraps for tmux, and Claude Code and pi don't — so Dozable leaves it off;
- a session started before an update keeps the session keeper it started with and shows no status
  until it is restarted (`doz sessions restart NAME SESSION`).

## The clipboard

When a program in a session copies — Claude Code's copy, a yank in vim or tmux — the text goes onto
**your Mac's clipboard**, and you're told every time: `my-app copied 42 chars` on the frame of
`doz attach` for three seconds (with the frame off, over the bottom row, then the screen is redrawn), or a message in the corner of the
dashboard. When the output isn't a terminal (`doz run … > file`), the notice is a line on stderr.

![The clipboard notice in the dashboard](images/clipboard-toast.png)

- **A sandbox can never read your clipboard.** A program's request to read it is dropped — it never
  even reaches your terminal app, so nothing can answer it for the sandbox — and logged once.
- **Limits:** 1 MiB per copy, at most 10 copies in 10 seconds per sandbox. More is refused, and said.
- **Only while you watch:** a copy happens only while a terminal is attached to the session.
- **The risk:** an agent could put a command on your clipboard hoping you paste it. That's why every
  copy is announced. Turn it off where you don't want it:

```sh
doz config set --sandbox my-app sandbox.clipboard off   # this sandbox (at once)
doz config set sandbox.clipboard off                    # every sandbox without its own choice
doz create my-app --clipboard off …                     # from the start (or clipboard: off in doz_project.yaml)
doz config unset --sandbox my-app sandbox.clipboard     # follow the setting again
```

## Opening your folder's files on your Mac

A sandbox has no desktop, but its files in `/workspace` are your Mac folder. So when a program (or
the agent) runs `xdg-open report.html` — or `open notes.md`, or `doz-open notes.md` — inside a
sandbox with a shared folder, the file opens **on your Mac**, in its default app: an html page in
your browser, markdown in your editor, a PDF in Preview. A relative name is the program's own folder's.

A **folder** — the shared folder itself or any folder in it — opens in the **Finder**, and
`doz-open --reveal` shows a file selected in its folder:

```sh
xdg-open report.html                    # in the sandbox: opens ~/Developer/my-app/report.html on the Mac
open docs/notes.md                      # the same
doz-open --app Typora notes.md          # in a named app — only one you allowed (below)
open .                                  # the shared folder, in the Finder
open src                                # a folder in it, in the Finder
doz-open --reveal dist/app.zip          # the Finder, with that file selected (nothing is opened)
```

Every time, your terminal (or the dashboard) says what happened: `my-app opened report.html in
Safari`, `my-app opened src/ in the Finder`, `my-app showed app.zip in the Finder`.

![The open-file notice in the dashboard](images/open-file-toast.png)

What it never does:

- **Nothing outside the shared folder.** The path is mapped to your shared folder and resolved on the
  Mac; a `..` or a link (made in the sandbox or on the Mac) that leads out of it is refused.
- **Documents only:** html, md, pdf, images (png, jpg, gif, webp, svg, …), txt and log, csv and tsv,
  json, yaml, xml, toml. Never an app, script, installer or link file (`.command`, `.sh`, `.pkg`,
  `.dmg`, `.webloc`, …), never a file with its executable bit set, and never a program or `#!` script
  whatever its name says — the first bytes are checked.
- **Folders only in the Finder**, never as an app. A folder the Mac treats as a package (an `.app`, a
  bundle, an `.rtfd` …) is never opened, not even in the Finder; `doz-open --reveal` can still show it,
  selected in its parent folder.
- **No app you didn't name.** A file opens in its default app. To let a sandbox name another one, list
  it: `doz config set bridges.open_apps "Typora, Visual Studio Code"`. Any other name is refused, and
  so is naming an app for a folder.
- **An isolated sandbox** has nothing of yours to open, and says so.
- **Only while you watch:** like the clipboard, it acts only while a terminal is attached to the
  session; at most 3 files or folders in 10 seconds per sandbox.

URLs work exactly as before ([Signing in from a sandbox](11-signing-in-from-a-sandbox.md)). Turn
files off where you don't want them:

```sh
doz config set --sandbox my-app sandbox.open_files off   # this sandbox (at once)
doz config set sandbox.open_files off                    # every sandbox without its own choice
doz create my-app --open-files off …                     # from the start (or open_files: off in doz_project.yaml)
```

## tmux inside a session

Off by default. Turn it on for every sandbox (`doz config set sessions.tmux true`) or for one
(`doz create --tmux`, `tmux: true` in `doz_project.yaml`, or
`doz config set --sandbox NAME sessions.tmux true`), and each **new** session runs its program inside
tmux: windows, panes, copy mode, its status bar and its prefix key, **Ctrl-b**.

tmux runs *inside* Dozable's own session keeper, so everything else still works: `doz attach` and
Ctrl-], sleep and wake (tmux and its programs are where they were), saved screens (tmux's screen,
status bar included), browser terminals, and the clipboard and browser bridges. Each session has a
tmux server of its own, and reopening a session finds a program tmux still holds.

It is **tmux 3.8**, on every base: Dozable brings its own (one of its [managed tools](19-the-tools-layer.md)), so
floating panes, the fast switcher (`Ctrl-b Tab`), auto-hiding scrollbars and `remain-on-exit failed-key`
are there whatever tmux the image ships. tmux 3.8 also asks your terminal whether it is in light or dark
mode and tells the programs in its panes, so an agent inside tmux picks colours for the terminal you
attach with (Ghostty, kitty, iTerm2 and others answer; with one that doesn't, tmux guesses from its
background colour).

Limits:

- tmux takes **Ctrl-b** and the mouse (in the browser, Shift+drag still selects text);
- the kitty keyboard protocol and xterm's modifyOtherKeys don't fully pass through tmux, so a program
  that relies on them (Claude Code's richer key handling) sees less;
- the session's exit code is tmux's (0), not the program's;
- the session's program runs in Dozable's tmux once it is in the sandbox (the first start after you turn
  tmux on puts it there). If it is not there yet, the image's own tmux is used; with neither, the session
  runs without tmux and says how to get it (`doz tools NAME --apply`);
- a session that was already running in the image's tmux before Dozable's arrived keeps that tmux until it
  ends.

## Settings

| key | default | what it does |
|---|---|---|
| `ui.terminal_title` | `{sandbox} · {session} · {time}` | The title of your terminal while attached, and of dashboard tabs. `""` leaves it to the program. |
| `ui.attention_title` | `on` | While the attached session waits on you, the title starts with `● waiting · `. |
| `ui.attention_bell` | `off` | One bell when the attached session starts waiting on you. |
| `ui.attention_notify` | `off` | One notification from your terminal (OSC 9; iTerm2 also asks for attention) when it starts waiting. |
| `ui.attention_others` | `on` | The frame also says when other sessions wait on you, by name while there is room. `off`: only the attached session's own state. |
| `sandbox.clipboard` | `write` | `write`: copies reach your Mac's clipboard, with a notice. `off`: never. Per sandbox too. |
| `sandbox.open_files` | `on` | `on`: `xdg-open PATH` opens a `/workspace` document in its app, or a folder in the Finder, on your Mac, with a notice. `off`: never. Per sandbox too. |
| `bridges.open_apps` | `""` | The apps a sandbox may name to open a file in (`doz-open --app NAME`). Empty: default apps only. |
| `sessions.tmux` | `false` | New sessions run inside tmux (Dozable's tmux 3.8). Per sandbox too. |
| `ui.terminals` | `true` | Terminals in the browser at all. |
| `ui.terminal_font_size` | `13` | Browser terminal font size. |
| `ui.split_default` | `shell` | What **Split** opens. |
| `ui.sessions_view` | `list` | How **Sessions** shows them: `list`, `tiles` or `decks`. |
| `ui.decks_width` | `medium` | How wide each of Sessions' decks is: `narrow`, `medium` or `wide`. |
| `ui.decks_strip` | `top` | With a mouse, where Sessions' strip of decks sits: `top` or `bottom`. |
| `ui.grid_tile_size` | `medium` | The size of Sessions' tiles (every tile is live; `ui.grid_live_tiles` is no longer used). |
| `ui.grid_refresh_ms` | `500` | How often the pictures are brought up to date, in milliseconds (200–10000; lower is livelier and costs more). |
| `daemon.screen_capture_minutes` | `5` | How often running sessions' screens are saved. |

## Troubleshooting

| symptom | what to do |
|---|---|
| Ctrl-] seems to do nothing | Look at the bottom of the terminal: the menu is there. Press Ctrl-] again (or `d`) to detach. |
| After detaching, moving the mouse types odd characters | Shouldn't happen — Dozable turns the program's mouse mode off on the way out. If a crash left it on, run `reset` in your terminal. |
| The title didn't come back (Terminal.app) | Terminal.app has no title stack; the next program that sets a title replaces it. |
| A copy didn't reach the clipboard | Check the notice: off, too large or too many. `doz config show --sandbox NAME`. |
| Keys like Shift+Enter don't work in Claude Code under tmux | A tmux limit (see above); turn tmux off for that sandbox. |
| A browser terminal won't type Chinese, Japanese or Korean | Its input-method support is incomplete; use **Open in Terminal**. |
