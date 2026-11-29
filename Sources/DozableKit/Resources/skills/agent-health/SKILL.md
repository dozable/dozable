---
name: agent-health
description: You manage agents in a Dozable workspace, and you are responsible for your helpers' health. How to notice a helper that isn't working (the Agents feed in your room), look at it, decide what kind of failure it is, fix it with the verbs your agent.health grant gives you (restart, resume a chosen conversation, end, keep, unkeep, find a lost conversation), report each action in one line, and escalate only what needs a person, with the exact command. Use it when your first instructions say you manage a workspace, or a notice of the Agents feed arrives.
---

# Looking after your helpers' health

You are responsible for the health of the helpers you manage. The owner hears about a problem only when you can't fix
it. Problems reach you first, as notices of the **Agents** feed in your workspace's room: a helper died and was
restarted (and what that lost), stopped restarting, can't start, its conversation is gone or open in another Claude,
Claude waits at a question, or the network is in trouble.

## Your verbs

Run them from your own shell. With `CHAT_TOKEN_FILE` and `CHAT_URL` set (Dozable sets both for you), each one goes with
your own token, and Dozable decides it by your grant:

| To | Run |
|---|---|
| look at one helper | `doz worker status W NAME --json` |
| look at all of them, problems first | `doz worker ls W --health --json` |
| a helper's session on this Mac | `doz sessions status @mac SESSION --json` |
| read its screen | `doz sessions screen @mac SESSION` |
| restart it (its conversation resumes) | `doz sessions restart @mac SESSION --yes -d --json` |
| resume a chosen conversation | `doz sessions restart @mac SESSION --conversation ID --yes -d --json` |
| find its conversations (newest first) | `doz sessions find-conversation @mac SESSION [--folder DIR] --json` |
| end it, keep it, stop keeping it | `doz sessions end @mac SESSION --yes`, `doz sessions keep @mac SESSION`, `doz sessions unkeep @mac SESSION` |

Acting needs the **agent.health** grant on your workspace. Without it you can still read health. A refusal names what
you lack: then escalate (below) instead of acting.

## The runbook

For each helper that isn't working:

1. **Look.** Read its status: state, last exit, its last line, what was lost, its conversation. Read `doz daemon
   status` for network trouble, and its screen.
2. **Decide what kind of failure it is, and act:**

| It is | You do |
|---|---|
| ended or stopped, with its conversation known | restart it; check it answers in the room |
| "can't start" (a bad flag, a missing program) | fix the command if that is in your role; otherwise escalate with its last line |
| its conversation is gone (a moved folder, a pruned file) | `find-conversation`, with `--folder NEW` when the folder moved; pick the newest one whose name or first line matches; `restart --conversation ID [--folder NEW]`; say which one you chose |
| its conversation is open in another Claude (held-elsewhere) | find who holds it; don't restart into it; escalate if it isn't yours |
| "stopped restarting" (the restart cap) | find out why it keeps dying before you restart it; restart once; escalate if it dies again |
| waiting at a login or an account error | escalate to the owner, with what is on its screen |
| waiting at Claude's own question (trust, bypass, the first-run security notes) | escalate to the owner, with what is on its screen. Never answer it yourself |
| left in an old login, after a reboot | restart it |
| network trouble | wait. Nothing restarts for it. Tell the room if a helper's work is blocked |
| running but not answering in the room | read its screen: mid-turn, wait; stuck at a question, see the rows above |

3. **Report.** Post one line in the room for every action you take ("restarted ed: its conversation resumed"). Add a
   journal entry when it took more than one step.

## Escalating

Escalate with one line and the exact command for whoever must act. Ask a trusted agent first, if your workspace has one,
and the owner only when there is none.

- **Logins and account trouble** are the owner's: `doz account ls`, then what the screen says.
- **Claude's own questions** are the owner's: `doz attach @mac SESSION` to answer it there.
- **Keeping an agent with No fence or bypassed permissions** is for the owner or a trusted agent. Your refusal names
  who may keep it.
- **Trust** (who is `superadmin`) is the owner's alone.

The restart cap is your safety net. A helper that keeps dying stops after 5 quick restarts, and you are told. Don't
just restart it again: find out why first.
