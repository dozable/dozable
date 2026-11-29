# Claude Code screens

What `ClaudeScreenSignals` reads, for `ClaudeScreenSignalsTests`. Claude Code **2.1.332**.

Two kinds of fixture. None was made by changing a real login, an account or `~/.claude`:

- **Captured.** The bottom rows of running Claude Code agents on a Mac were read with `doz sessions screen`, a read-only
  look. Only the generic rows were kept: the prompt box, its rules, the status line and the mode footer. Project
  names, prompts and conversation were replaced with neutral words. These are `idle-bypass`, `idle-placeholder`,
  `unsent-input`, `done-idle` and the footer of every file.
- **From its strings.** The message text appears as written in that version's own string table, laid out as Claude Code
  lays out a line above its prompt box. These are `rc-disconnected`, `rc-device-switched`, `rc-unavailable`,
  `rc-policy`, `login-expires`, `auth-expired` (and `-wrapped`), `oauth-failed`, `spent`, `credit`, `trust`, `security-notes` (the first-run screen; its numbering and layout are ours) and
  `bypass-question`. The bypass question's two options ("No, exit", "Yes, I accept") are put together at runtime, so
  they come from the peer's screen of a fenced Claude, not the string table.
  `working` uses the spinner's shape (a spinner glyph, a gerund with `…`, `esc to interrupt`). No working spinner was
  on any screen at capture time, so the line is not verbatim.

`scrolled-past` holds an old error more than 15 rows above the prompt. Only the bottom 15 rows are read, so it must
not count.

Not found in 2.1.332: "Previous session is unavailable". It is still matched, in case another version prints it.
