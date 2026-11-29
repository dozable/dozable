# After a restart or a lost login

Your agents should be there after the Mac restarts, and after macOS ends your login without restarting it. This page
says what Dozable does in each case, what it needs from you once, and what a restart costs an agent.

## A lost login

macOS can end your login without restarting the Mac: when WindowServer quits (under heavy memory pressure, for
example) the screen goes back to the login window, but the programs you started keep running. They are still attached
to the login that ended, so they can no longer look up network names, find your user or open your Keychain:
`curl` fails at once, `id -un` prints a number, Homebrew says your user does not exist. Restarting those programs from
your new login is the only fix.

Dozable notices. While it runs in a login that has ended:

```
$ doz daemon status
…
login: dead (since 28 Nov 08:33)
  the login this daemon was started in has ended (macOS ended it without a restart — WindowServer quit): …
```

and `doz doctor`'s **live login** row warns, with what to do. Doctor also names Dozable's own programs and Claude
Code's background host when they still run from an older login, so you can quit them.

When you log in again, the login item (`doz daemon login-item on`, or the menu bar app's Start at Login) runs within a
few minutes and **replaces** that Dozable:

1. it asks the old one to hand over — its Sandboxes hibernate (nothing in them is lost), and each kept agent is ended
   so that it can be resumed;
2. it starts Dozable again in your new login;
3. the new one starts each **kept** agent again ([Keep an agent running](45-keep-an-agent-running.md)) in the same
   folder, with the same command, resuming the same conversation — Remote Control on your phone shows the same
   session — and wakes the Sandboxes;
4. agents that were **not kept** are left where they are, and listed as **left in the old login**: in `doz sessions
   @mac`, `doz daemon status`, the workspace's room, and a notice on This Mac and the workspace's Agents tab, each with
   **Restart**. Dozable never restarts them for you.

A `doz daemon stop` you gave in the old login does not stop this: a stop counts only in the login it was given in.

Only this Dozable's own agents are touched. A second Dozable on the same Mac (another store) looks after its own.

## A restart of the Mac

After a restart, the login item starts Dozable when you log in, and Dozable starts each kept agent again the same way:
same folder, same command, same conversation. Agents that were not kept stay ended: `doz sessions restart @mac NAME`
starts one.

## Start at login: your consent, once

A kept agent with **No fence** whose own command bypasses its permissions (`--permission-mode bypassPermissions`,
`--dangerously-skip-permissions`) acts as you, unwatched. Dozable starts one by itself only with your standing consent:

```bash
doz sessions consent @mac admin --start-at-login      # a kept agent on this Mac; you type its name to agree
doz bot consent team/manager --start-at-login         # a workspace's agent
doz sessions consent ls                               # every consent
doz sessions consent revoke @mac admin                # take it away
```

- You give it only **at a terminal on this Mac** (typing the agent's name), or with the agent's **Start at login**
  switch in this Mac's own browser. Never from an environment value, a space file or another computer.
- It covers every start Dozable makes by itself: the restart after a crash, at login, and after a lost login. Without
  it such an agent is not restarted ("stopped: restarting it needs your consent"). When you start the agent yourself,
  you are asked as always.
- It is for the agent's program, permission mode, model, folder and fence. A change to any of these voids it. Its
  conversation, a resume and its display name are not part of it, so a resumed Claude keeps its consent.

Without a consent the agent is not started; its page and `doz sessions @mac` say **start at login needs your consent**.
Giving it then starts the agent at once. A Fenced agent, or one that does not bypass its permissions, needs none.

## What a restart loses

A restart resumes the conversation, but the running program is new. Each automatic restart's notice (the workspace's
room, or for an agent in no workspace This Mac's page and `doz daemon status`) says what went with the old one:

- **the turn in progress**, when it was working: the answer it was writing is gone, so ask again;
- **its child programs**, with the ports they listened on (`node :4319, python3`): a dev server it started is no longer
  running;
- **anything it scheduled inside its session**, such as a `/loop` or a reminder.

## Network trouble is not a lost login

Every five minutes Dozable checks that its login is live, that network names resolve and that the model's API answers
(any answer counts). When the login is live but the network is not, it says **network trouble** (in `doz daemon status`,
`doz doctor` and the health feed) and restarts nothing. It never restarts an agent because the agent is quiet.
