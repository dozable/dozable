import DozableKit
import Foundation

/// 790c — what a Claude Code agent's screen says, read from its bottom rows only (`ClaudeScreenSignalsTests`, the fixtures
/// in `Tests/Fixtures/claude-screens/`, captured from Claude Code 2.1.332 and its own strings). Pure.
///
/// Only the bottom `rows` (15) are read — anything older has scrolled past and is history, never the state now. Rows are
/// joined (a phrase wrapped at the terminal's width still matches) and spaces collapsed.
///
/// What counts (790.03 #6, #7):
///   · account trouble is ONLY an error on screen — expired, spent, refused — never an account switch;
///   · idle is ONLY the screen: the prompt box (`❯` between its two rules) empty (or showing Claude's dimmed suggestion)
///     and no spinner line — never time since output: an agent mid-turn for an hour is not idle;
///   · Remote Control dropped (`Remote Control disconnected.`, the device switched account at the owner's `/login`) and
///     Remote Control unavailable after a restart (`can't use Remote Control`, `not started here`, `Previous session is
///     unavailable`) are the nudge's two cases; turned off by the organisation is said and never nudged.
public enum ClaudeScreenSignals {
    public static let rows = 15

    public struct Read: Equatable, Sendable {
        public var rcDropped = false
        public var rcUnavailable = false
        public var rcPolicyOff = false
        /// "Your login expires in N days".
        public var loginExpiresInDays: Int?
        /// The account error on screen, in words (nil: none).
        public var accountTrouble: String?
        /// Claude's "Do you trust this folder?" question — shown, never answered by Dozable.
        public var trustPrompt = false
        /// Claude's "running in Bypass Permissions mode … Yes, I accept" question at its start — shown, never answered
        /// (a fenced agent's home is fresh each start, so Claude asks every time).
        public var bypassQuestion = false
        /// 791m: Claude Code's first-run "Security notes … Press Enter to continue" screen — shown, never answered by Dozable.
        public var securityNotes = false
        /// The footer says "bypass permissions on" (whatever its argv said: its settings may set it — F6).
        public var bypassOn = false
        /// A prompt box was found; it is empty (or holds Claude's suggestion only).
        public var promptFound = false
        public var promptEmpty = false
        /// A spinner line (a turn under way).
        public var working = false
        /// 816 (791.B14): what the prompt box holds — typed and unsent, or Claude's suggestion (nil: no box found).
        /// Without the grid a box's text that is not a `Try "…"` counts as typed (it cannot be told apart).
        public var input: PromptInput?

        /// Idle, from the screen alone: an empty prompt box, no spinner, no question.
        public var idle: Bool { promptFound && promptEmpty && !working && !trustPrompt && !bypassQuestion && !securityNotes }

        /// The question Claude asks, in words (nil: none on screen) — the person answers it in the agent, never Dozable.
        public var question: String? {
            if bypassQuestion { return "Claude asks you to accept bypass permissions" }
            if securityNotes { return "Claude shows its first-run security notes and waits for Enter" }
            return nil
        }
        public init() {}
    }

    /// The bottom `rows` rows of `text`, trailing blank rows dropped first.
    static func bottom(_ text: String, _ n: Int) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        return Array(lines.suffix(n))
    }

    static let spinners: Set<Character> = ["✻", "✽", "✶", "✳", "✢", "·", "*", "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    /// Read `text` (a screen's text, rows separated by newlines). `grid` (791 S-F1): the same screen as cells — when the
    /// text's prompt box holds something, what of it is drawn dim or in grey is Claude's suggestion (after a reply it
    /// offers the next command, dimmed, in the empty box), not unsent input (`promptInput`). nil: the text alone.
    public static func read(_ text: String, grid: ScreenGrid? = nil, rows n: Int = rows) -> Read {
        let rs = bottom(text, n)
        let joined = rs.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
        let l = joined.lowercased()
        var r = Read()
        // Remote Control.
        if l.contains("remote control disconnected") || l.contains("remote control on this device switched to another account") { r.rcDropped = true }
        if l.contains("can't use remote control") || l.contains("remote control not started here") || l.contains("previous session is unavailable") {
            r.rcUnavailable = true
        }
        if l.contains("remote control was turned off") || l.contains("remote control is disabled by your organization") { r.rcPolicyOff = true }
        // The login's days left.
        if let m = joined.range(of: #"login expires in (\d+) day"#, options: [.regularExpression, .caseInsensitive]) {
            let digits = joined[m].filter(\.isNumber)
            r.loginExpiresInDays = Int(digits)
        }
        // Account trouble: an error on screen, never a switch.
        // 795 (D-F9): first, what Dozable's own 401 says when it could not read the Mac's login — a locked login keychain is
        // said as such (Claude Code also prints "please run /login" beside it, which would read as an expired login).
        let troubles: [(String, String)] = [
            ("the login keychain is locked", ClaudeLogin.keychainLockedWords),
            ("could not read this mac's claude login", "this Mac's Claude login could not be read — doz doctor says why"),
            ("please run /login", "its login has expired — sign in again on the Mac (claude, then /login)"),
            ("session has expired", "its login has expired — sign in again on the Mac (claude, then /login)"),
            ("session expired.", "its login has expired — sign in again on the Mac (claude, then /login)"),
            ("failed to refresh oauth token", "its login could not be renewed — sign in again on the Mac (claude, then /login)"),
            ("saved sign-in token has expired", "its login has expired — sign in again on the Mac (claude, then /login)"),
            ("you've hit your", "its account is spent for now — it resets later, or switch account"),
            ("usage limit reached", "its account is spent for now — it resets later, or switch account"),
            ("credit balance is too low", "its account has no credit left"),
            ("you're out of extra usage", "its account is out of extra usage"),
            ("invalid api key", "its API key is refused"),
        ]
        r.accountTrouble = troubles.first { l.contains($0.0) }?.1
        r.trustPrompt = l.contains("yes, i trust this folder") || l.contains("do you trust the files in this folder")
        r.bypassOn = l.contains("bypass permissions on")
        r.securityNotes = l.contains("security notes:") && l.contains("press enter to continue")
        r.bypassQuestion = l.contains("warning: claude code running in bypass permissions mode")
            || l.contains("you accept all responsibility for actions taken while running in bypass permissions mode")
        // The prompt box: the last `❯` row with a rule above it.
        // (A rule wider than the terminal wraps: the row above may be a lone "─".)
        if let i = rs.lastIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("❯") }), i > 0,
           rs[i - 1].contains("─") {
            r.promptFound = true
            let after = rs[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
            // Empty, or Claude's own suggestion (`Try "…"`), shown dimmed in an empty box.
            let tryLine = after.hasPrefix("Try \"") && after.hasSuffix("\"")
            r.promptEmpty = after.isEmpty || tryLine
            r.input = after.isEmpty ? PromptInput(text: "", suggested: false) : PromptInput(text: String(after), suggested: tryLine)
            // 791 (S-F1): a prompt suggestion (dim or grey in the grid) is an empty box too; only text in normal
            // intensity is unsent input. The grid's prompt row must be the text's (another moment's screen is not read).
            if !r.promptEmpty, let grid, let row = promptRow(grid), collapse(row.all) == collapse(after) {
                r.promptEmpty = row.typed.isEmpty
                r.input = row.typed.isEmpty ? PromptInput(text: row.all, suggested: true) : PromptInput(text: row.typed, suggested: false)
            }
            // A spinner: a row above the box starting with a spinner glyph whose line runs on ("…") or can be interrupted.
            for row in rs[..<(i - 1)] {
                let t = row.trimmingCharacters(in: .whitespaces)
                guard let c = t.first, spinners.contains(c) else { continue }
                let lt = t.lowercased()
                if lt.contains("esc to interrupt") || (t.contains("…") && !lt.contains("· done") && !lt.contains(" done ")) { r.working = true }
            }
        }
        return r
    }
}

extension ClaudeScreenSignals {
    /// 791 (S-F1): the prompt row of `grid` (the last row starting with `❯`): everything after the `❯` (`all`), and what
    /// of it is drawn in normal intensity (`typed`) — a run that is faint, or in a neutral grey (Claude's placeholder and
    /// suggestion colours), is left out, and so is the one-cell inverse cursor drawn on a suggestion's first letter.
    static func promptRow(_ grid: ScreenGrid) -> (all: String, typed: String)? {
        for runs in grid.lines.reversed() {
            guard runs.map(\.text).joined().trimmingCharacters(in: .whitespaces).hasPrefix("❯") else { continue }
            var pieces: [(text: String, suggestion: Bool, cursor: Bool)] = []
            var seen = false
            for run in runs {
                var t = Substring(run.text)
                if !seen {
                    guard let i = t.firstIndex(of: "❯") else { continue }
                    seen = true
                    t = t[t.index(after: i)...]
                }
                let cursor = run.flags & 16 != 0 && run.cells == 1
                pieces.append((String(t), isSuggestion(run), cursor))
            }
            var typed = ""
            for (i, p) in pieces.enumerated() where !p.suggestion {
                // The cursor on a suggestion's first letter: inverse, one cell, the suggestion right after it.
                if p.cursor, let next = pieces[(i + 1)...].first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
                   next.suggestion { continue }
                typed += p.text
            }
            return (pieces.map(\.text).joined().trimmingCharacters(in: .whitespaces), typed.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// Faint (flag 8), or a neutral grey foreground (r, g and b within 16 of each other, between #404040 and #c0c0c0).
    static func isSuggestion(_ run: ScreenGrid.Run) -> Bool {
        if run.flags & 8 != 0 { return true }
        guard let fg = run.fg, fg.count == 7, fg.hasPrefix("#"), let v = Int(fg.dropFirst(), radix: 16) else { return false }
        let c = [(v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]
        guard let lo = c.min(), let hi = c.max() else { return false }
        return hi - lo <= 16 && lo >= 0x40 && hi <= 0xc0
    }

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }
}

/// 790c — whether to type `/remote-control` now (pure; the send-decision table in `ClaudeScreenSignalsTests`).
public enum RemoteControlNudge {
    public static let droppedEvery: TimeInterval = 600
    public static let droppedPerHour = 3

    public struct History: Codable, Equatable, Sendable {
        /// The nudges sent, oldest first (the last hour's are kept).
        public var sent: [Date] = []
        /// A nudge for "unavailable" was sent since the program last started.
        public var sentThisRun = false
        public init() {}
    }

    public enum Decision: Equatable, Sendable {
        case send(String)
        case wait(String)
        case none
    }

    /// `mode`: `mac.remote_control`; `asked`: its command asked for Remote Control (`--remote-control`); `settled`: the
    /// minutes a resumed agent gets before it is judged have passed (790.03 #5).
    public static func decide(_ r: ClaudeScreenSignals.Read, mode: String, asked: Bool, settled: Bool, history h: History, now: Date) -> Decision {
        guard mode != "off", asked, !r.rcPolicyOff, r.accountTrouble == nil else { return .none }
        guard r.rcDropped || r.rcUnavailable else { return .none }
        guard settled else { return .wait("it was started a moment ago: a resumed conversation takes minutes") }
        guard r.idle else { return .wait(r.working ? "it is working" : r.promptFound ? "its prompt holds text" : "its prompt is not on screen") }
        if r.rcUnavailable && !r.rcDropped {
            return h.sentThisRun ? .none : .send("Remote Control did not come back after its restart")
        }
        let hour = h.sent.filter { now.timeIntervalSince($0) < 3600 }
        if let last = hour.last, now.timeIntervalSince(last) < droppedEvery { return .wait("one nudge in 10 minutes") }
        if hour.count >= droppedPerHour { return .wait("3 nudges this hour") }
        return .send("Remote Control disconnected")
    }

    /// The history after a send at `now`.
    public static func sent(_ h: History, now: Date) -> History {
        var h = h
        h.sent = h.sent.filter { now.timeIntervalSince($0) < 3600 } + [now]
        h.sentThisRun = true
        return h
    }
}
