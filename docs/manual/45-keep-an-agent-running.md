# Keep an agent running

An agent you rely on — one you reach from your phone through Remote Control, a workspace's manager, a helper that
watches a queue — should come back when its program dies. **Kept running** means exactly that: Dozable restarts the
agent's program on this Mac when it exits or dies, in the same folder, with the same command, resuming the same
conversation. It never restarts an agent because it is quiet: an agent thinking for an hour, or waiting for you, is left
alone.

## Keeping one

```bash
doz run @mac --keep --session admin -- claude --session-id "$(uuidgen)" --remote-control admin
doz sessions keep @mac admin          # an agent already running
doz sessions unkeep @mac admin        # no longer kept: it runs on, and is not restarted when it ends
```

A workspace's agent on this Mac is kept with the workspace:

```bash
doz worker add W ana --task "Watch the queue" --keep
doz workspace edit W --keep-agent ana
doz workspace edit W --no-keep-agent ana
```

In a space file, `restart: on-failure` on an agent keeps it running (the held key `x-dozable.keep: {}` says the same;
`restart: no` beside it is refused). The file decides again at each `doz space up`.

In the dashboard, an agent's row (a workspace's Agents tab) and its pane on This Mac have a **Keep running** switch. It
works only in this Mac's own browser; another computer sees it, and is told to use this Mac.

## What restarts it, and what does not

- **Any exit restarts it**: a crash, `kill -9`, and quitting the program yourself — typing `/exit` in Claude Code
  restarts it too. To stop it, end it (below) or unkeep it.
- **You ending it never does.** `doz sessions end @mac admin`, `doz worker end`, a workspace's stop or sleep: the agent
  stays kept, but is not restarted until you start it again (`doz sessions restart @mac admin`, or the workspace's wake).
  `doz sessions end` says so.
- **Silence never does.** There is no watchdog on what the agent prints. A long resume of a long conversation is not a
  death either: only the program ending counts.
- **Claude Code resumes its own conversation.** The restart resumes the conversation the agent held, with the same
  flags — `--remote-control admin` comes back as `--resume ID --remote-control admin`, the same Remote Control session on
  your phone (see [Sessions on this Mac](34-sessions-on-this-mac.md), "Sleep, logout, restart").
- **The variables you gave with `-e` are never stored**, so a kept agent could not have them after a restart:
  `--keep` with `-e` is refused. Put them in the program's own configuration.

## An agent with No fence that bypasses its permissions

A kept agent with **No fence** whose command bypasses its permissions (`--permission-mode bypassPermissions`,
`--dangerously-skip-permissions`) acts as you with nobody watching. Dozable restarts one by itself only with your
standing consent ([After a restart or a lost login](46-after-a-restart-or-a-lost-login.md)). Without it, a crash leaves
it stopped until you consent:

```
admin    —      ended (exit 137) · kept · stopped: restarting it needs your consent (doz sessions consent @mac admin --start-at-login)
```

Giving the consent starts it again at once. A Fenced agent, or one that does not bypass its permissions, needs none.

## When it can't start

A command that can never start (a typing mistake, a program that is not installed) exits at once. When it exits twice in
a row with the same error, each time within 5 seconds of starting, Dozable stops at once and says so, with the last
line it printed:

```
kept · stopped: it can't start (exit 127 twice, each within 5 s of its start) — its last line: zsh: command not found: claud
```

## When it keeps dying

Each restart waits a little longer while the deaths come quickly: 2 s, then 10 s, 60 s, and 300 s after that. A run of
ten minutes starts the count again. After **5 restarts** with no such run, Dozable **stops restarting** it, so a broken
agent does not spend your account's usage over and over:

```
admin    —      ended (exit 1) · kept · stopped restarting after 5 restarts in 7 min
```

An agent on this Mac that is in no workspace has no room: Dozable tells you on This Mac's page, and in
`doz daemon status` (`needsYou` in `--json`, which the menu bar reads). Each restart is there too, with what it lost.

For a workspace's agent, Dozable says it in the workspace's room — a notice from the `health` feed, and an Ask to you:
**Restart again** or **Leave it stopped**. Restart again starts it at once, with the count cleared. For any kept agent,
`doz sessions restart @mac NAME` does the same.

## Seeing it

```
$ doz sessions @mac
SESSION  PID    STATE                                                                  …
admin    48211  running · no isolation · kept · restarted 2× (last 09:02, after exit 137)
```

`doz sessions @mac --json` gives each kept agent a `keep` object: its `state` (`kept`, `restarting`,
`stopped-restarting`, `waiting`, `ended-by-you`), `total` restarts, `lastExit`, `lastExitAt`, `lastRestartAt` and
`lastRestartBy`, `nextAt` while a restart is due, and `stoppedWhy`. `doz workspace state W` shows the same line beside
each agent's condition, and its `--json` carries the same `keep`. A workspace's log says each restart ("ana restarted")
and when one stopped restarting. The dashboard shows a chip — Kept running, Restarting in N s, Stopped restarting — and
the Kept running line.

## The daemon and the login

A kept agent keeps the daemon running: it does not stop at its idle timeout while an agent is kept (a stopped or ended
one does not count). With the login item on (`doz daemon login-item on`, [Sessions on this Mac](34-sessions-on-this-mac.md)),
a kept agent is reason enough to start the daemon at login, even with `daemon.always_on` off; when nothing is kept any
more, the login item goes again (unless always on keeps it).

Each Dozable keeps only its own agents: a second Dozable on the same Mac (another store) never restarts, counts or
touches this one's.

## Not in this version

- An agent in a Sandbox is not kept (its `restart:` in a space file is noted, not applied).
- Reconnecting Remote Control after a restart, and stopping on account trouble, come in a later version. Starting a kept
  agent at login and replacing one left in a login that has ended: [After a restart or a lost login](46-after-a-restart-or-a-lost-login.md).
