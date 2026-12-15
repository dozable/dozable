import Foundation
import DozableHost
import DozableKit

/// 818: the not-running panel `doz attach` draws over the bottom rows of the last screen while a session on this Mac has
/// no program running — its rows, pure (`NotRunningTests`); `AttachClient` places them and redraws them (each second
/// for a countdown, and on a resize).
enum NotRunningPanel {
    // MARK: colour (owner, 2026-12-08: "full colour", "look at the tui for the crush agent ui")

    /// How much colour the terminal draws. The rest of the CLI keeps to the 16 basic colours (`Tone`); this panel is the
    /// one exception the owner asked for — Charm's Crush look, a gradient wordmark — so it draws 24-bit colour where the
    /// terminal says it can (`COLORTERM`), the nearest of 256 where `TERM` says so, and the 16 basic colours otherwise.
    enum Depth: Equatable { case none, basic, c256, truecolor }

    static func depth(colour: Bool, environment env: [String: String] = ProcessInfo.processInfo.environment) -> Depth {
        guard colour else { return .none }
        let ct = (env["COLORTERM"] ?? "").lowercased()
        if ct == "truecolor" || ct == "24bit" { return .truecolor }
        if (env["TERM"] ?? "").contains("256color") { return .c256 }
        return .basic
    }

    /// Dozable's own colours, in the family of the dashboard's accent (`--accent` #2453c9 light · #86a1ff dark, the
    /// terminal's #c5cbff), each a mid tone that reads on a light and a dark terminal alike (never dim, never yellow).
    struct RGB: Equatable { var r, g, b: Int }
    static let deep = RGB(r: 0x24, g: 0x53, b: 0xC9)      // the gradient's start (the dashboard's accent, light)
    static let bright = RGB(r: 0x7A, g: 0x96, b: 0xFA)    // the gradient's end (near the accent, dark; a little deeper for a light terminal)
    static let strong = RGB(r: 0x4A, g: 0x6C, b: 0xE6)    // the title, the label, the version, the keys: reads on light and dark
    static let frame = RGB(r: 0x55, g: 0x77, b: 0xE4)     // the frame, the title's rules
    static let success = RGB(r: 0x12, g: 0xA8, b: 0x7E)   // it is coming back
    static let warning = RGB(r: 0xD9, g: 0x8E, b: 0x1A)   // it waits for you, or ended cleanly
    static let error = RGB(r: 0xE0, g: 0x3E, b: 0x5E)     // a crash, a stop
    static let deciding = RGB(r: 0x8B, g: 0x75, b: 0xFF)  // the keeper is deciding
    static let muted = RGB(r: 0x7D, g: 0x84, b: 0xA6)     // help text, the hatch

    /// An SGR foreground for `c` at `depth` (`basic`: the nearest of the 16, by hue).
    static func fg(_ c: RGB, _ d: Depth, bold: Bool = false) -> String {
        let b = bold ? "1;" : ""
        switch d {
        case .none: return ""
        case .truecolor: return "\u{1B}[\(b)38;2;\(c.r);\(c.g);\(c.b)m"
        case .c256:
            return "\u{1B}[\(b)38;5;\(index256(c))m"
        case .basic:
            let code: Int
            switch c {
            case success: code = 32
            case warning: code = 33
            case error: code = 31
            case muted: code = 90
            case bright, strong: code = 94
            case _ where c.r == c.g && c.g == c.b: code = c.r >= 0xE0 ? 97 : 90   // 840: a grey (the neutral theme's)
            default: code = 34   // deep, frame, deciding
            }
            return "\u{1B}[\(b)\(code)m"
        }
    }
    /// An SGR background for `c` at `depth` (`basic`: the nearest of the 16 backgrounds).
    static func bg(_ c: RGB, _ d: Depth) -> String {
        switch d {
        case .none: return ""
        case .truecolor: return "\u{1B}[48;2;\(c.r);\(c.g);\(c.b)m"
        case .c256:
            return "\u{1B}[48;5;\(index256(c))m"
        case .basic:
            switch c {
            case success: return "\u{1B}[42m"
            case warning: return "\u{1B}[43m"
            case error: return "\u{1B}[41m"
            default: return "\u{1B}[44m"
            }
        }
    }
    /// The nearest of the 256 colours: the 6×6×6 cube, and for a grey (r = g = b) the grey ramp, 232 + round((v − 8) / 10)
    /// (840: on the cube `#262626` fell to black and `#444444` to `#5f5f5f`), unless the cube's own grey is nearer
    /// (black and white stay 16 and 231).
    static func index256(_ c: RGB) -> Int {
        func q(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
        let cube = 16 + 36 * q(c.r) + 6 * q(c.g) + q(c.b)
        guard c.r == c.g, c.g == c.b else { return cube }
        let v = c.r
        let ramp = min(255, max(232, 232 + Int((Double(v - 8) / 10).rounded())))
        let rampValue = 8 + 10 * (ramp - 232)
        let cubeValue = [0, 95, 135, 175, 215, 255][q(v)]
        return abs(cubeValue - v) < abs(rampValue - v) ? cube : ramp
    }

    static func paint(_ c: RGB, _ s: String, _ d: Depth, bold: Bool = false) -> String {
        d == .none || s.isEmpty ? s : fg(c, d, bold: bold) + s + "\u{1B}[0m"
    }

    /// `s` with a left-to-right gradient from `a` to `b` (each character its own colour; spaces unpainted).
    static func gradient(_ s: String, _ a: RGB, _ b: RGB, _ d: Depth) -> String {
        guard d != .none else { return s }
        guard d != .basic else { return paint(bright, s, d, bold: true) }
        let cs = Array(s), n = max(1, cs.count - 1)
        var out = ""
        for (i, ch) in cs.enumerated() {
            if ch == " " { out.append(" "); continue }
            let t = Double(i) / Double(n)
            let c = RGB(r: a.r + Int(Double(b.r - a.r) * t), g: a.g + Int(Double(b.g - a.g) * t), b: a.b + Int(Double(b.b - a.b) * t))
            out += fg(c, d) + String(ch)
        }
        return out + "\u{1B}[0m"
    }

    // MARK: the wordmark

    /// DOZABLE in block letterforms (three rows, a space between letters), in the spirit of Crush's wordmark, under a meta
    /// row: the name on the left, the version on the right.
    static let wordmark: [String] = {
        let letters: [[String]] = [
            ["█▀▀▄", "█  █", "▀▀▀ "],   // D
            ["▄▀▀▄", "█  █", " ▀▀ "],   // O
            ["▀▀▀█", " ▄▀ ", "▀▀▀▀"],   // Z
            ["▄▀▀▄", "█▀▀█", "▀  ▀"],   // A
            ["█▀▀▄", "█▀▀▄", "▀▀▀ "],   // B
            ["█   ", "█   ", "▀▀▀▀"],   // L
            ["█▀▀▀", "█▀▀ ", "▀▀▀▀"],   // E
        ]
        return (0..<3).map { row in letters.map { $0[row] }.joined(separator: " ") }
    }()
    // MARK: 819 — the wordmark grows from the ground and dissolves (the owner), only while someone watches (`Watching`)

    /// One cycle: its pixels rise (bottom row first, each column at its own moment), it stands, they sink (top row first),
    /// a rest with nothing; then again.
    static let grow = 1.6, hold = 5.0, dissolve = 1.2, rest = 0.8
    static var period: Double { grow + hold + dissolve + rest }

    /// Each column's own moment, 0…0.8 s — fixed, so a frame is a pure function of the time.
    static func columnDelay(_ c: Int) -> Double { Double((UInt32(truncatingIfNeeded: c &* 2_654_435_761) >> 7) % 1000) / 1000 * 0.8 }

    /// Whether the wordmark's pixel at row `r` (0 top … 2 bottom), column `c` stands at `t` seconds into the animation.
    static func stands(_ r: Int, _ c: Int, at t: Double) -> Bool {
        let p = t.truncatingRemainder(dividingBy: period)
        let d = columnDelay(c)
        if p < grow { return p > d + Double(2 - r) * 0.15 }               // rising: the bottom row first
        if p < grow + hold { return true }
        if p < grow + hold + dissolve { return p - grow - hold < d + Double(r) * 0.15 }   // sinking: the top row first
        return false
    }

    /// The wordmark at `t` seconds into the animation: the pixels that stand, spaces for the rest (the same width).
    static func wordmark(at t: Double) -> [String] {
        wordmark.enumerated().map { r, row in
            String(row.enumerated().map { c, ch in ch == " " || stands(r, c, at: t) ? ch : " " })
        }
    }

    /// The wordmark is drawn at this size (the full layout's first stage).
    static func showsWordmark(cols: Int, termRows: Int) -> Bool { cols >= headerMinCols && termRows >= headerMinRows }

    static let headerMinCols = 48
    static let headerMinRows = 18

    /// The header: a meta row ("Dozable™" · the version) over the wordmark in its gradient, between two hatch fields of
    /// diagonals — a short one on the left, one to the terminal's edge on the right (stepping down) — each row at most
    /// `width` wide.
    /// 818 (the owner: "can the middle row of the ///// turn into a progress bar when the countdown is running?"): how
    /// far a kept restart's countdown has run, 0…1 (nil: no countdown).
    /// `from`: when this countdown was first drawn (the bar starts full there — the owner: "start full width"); else its exit.
    static func progress(_ n: NotRunning, now: Date, from: Date? = nil) -> Double? {
        guard n.state == "restarting", let due = n.dueAt, let start = from ?? n.endedAt else { return nil }
        let total = due.timeIntervalSince(start)
        guard total > 0 else { return 1 }
        return min(1, max(0, now.timeIntervalSince(start) / total))
    }

    /// A run of `count` cells, the first `progress` of them filled ("━" in the bright colour), the rest `rest` in `colour` —
    /// given what is left of a countdown, it shrinks from its right end towards the wordmark.
    static func bar(_ count: Int, _ progress: Double, rest: Character, _ colour: RGB, _ d: Depth) -> String {
        let filled = min(count, Int((Double(count) * progress).rounded()))
        return paint(strong, String(repeating: "━", count: filled), d, bold: true) + paint(colour, String(repeating: rest, count: count - filled), d)
    }

    static func header(width: Int, version: String?, _ d: Depth, progress: Double? = nil, animation: Double? = nil,
                       style: String = "rotate", command: String = CommandName.current) -> [String] {
        let left = 4, mark = wordmark[0].count
        let right = max(0, width - left - mark - 2)
        // 894 (owner): a second install beside doz (doz-dev) says which one this is, after the name.
        let label = "Dozable™", which = command == "doz" ? "" : " " + command, ver = version.map { "v" + $0 } ?? ""
        let gap = max(1, mark - label.count - which.count - ver.count)
        let meta = String(repeating: " ", count: left + 1) + paint(strong, label, d, bold: true) + paint(muted, which, d, bold: true)
            + String(repeating: " ", count: gap) + paint(strong, ver, d)
        // 820: animating — the cycle's style's grid, painted cell by cell (the countdown's bar keeps its row's right hatch).
        if let t = animation {
            let grid = WordmarkAnimation.frame(at: t, width: width, setting: style)
            return [meta] + grid.enumerated().map { i, cells in
                let fieldX = WordmarkAnimation.fieldX
                if i == 1, let p = progress {
                    return paintCells(Array(cells.prefix(fieldX)), d) + bar(max(0, cells.count - fieldX), p, rest: "╱", muted, d)
                }
                return paintCells(cells, d)
            }
        }
        return [meta] + wordmark.enumerated().map { i, row in
            paint(muted, String(repeating: "╱", count: left), d) + " " + gradient(row, deep, bright, d) + " "
                // The middle row of the right field is the countdown's bar while one runs.
                + (i == 1 && progress != nil ? bar(max(0, right - i), progress!, rest: "╱", muted, d)
                                             : paint(muted, String(repeating: "╱", count: max(0, right - i)), d))
        }
    }

    /// 820: a banner row's cells painted — hatch muted, the word's pixels in the gradient by their column, a style's own
    /// cells bright.
    static func paintCells(_ cells: [BannerCell], _ d: Depth) -> String {
        let n = max(1, WordmarkAnimation.markWidth - 1)
        func at(_ t: Double) -> RGB {
            RGB(r: deep.r + Int(Double(bright.r - deep.r) * t), g: deep.g + Int(Double(bright.g - deep.g) * t), b: deep.b + Int(Double(bright.b - deep.b) * t))
        }
        var out = ""
        for cell in cells {
            switch cell {
            case .blank: out += " "
            case .hatch: out += paint(muted, "╱", d)
            case .mark(let ch, let c): out += d == .none ? String(ch) : fg(at(Double(c) / Double(n)), d == .basic ? .basic : d) + String(ch) + "\u{1B}[0m"
            case .accent(let ch): out += paint(strong, String(ch), d, bold: true)
            case .star(let ch, let depth): out += depth >= 2 ? paint(bright, String(ch), d, bold: true) : paint(depth == 1 ? deep : muted, String(ch), d)
            }
        }
        return out
    }

    /// The state's colour: coming back (success), deciding, waiting for you or ended cleanly (warning), a crash or a stop (error).
    static func stateColour(_ n: NotRunning) -> RGB {
        switch n.state {
        case "restarting": success
        case "deciding": deciding
        case "stopped", "removed": error
        case "ended": (n.exitCode ?? 0) == 0 ? warning : error
        default: warning
        }
    }

    // MARK: what each key does (owner, 2026-12-08: "where there is room, add an explainer for each option")

    /// Each offered key: its letter, its name and exactly what it does in this state. Detach never ends or restarts
    /// anything — it only leaves this view — so its words say what the session does next (during a kept countdown it
    /// still restarts, in the background).
    static func explained(_ n: NotRunning) -> [(key: String, name: String, what: String)] {
        let same = n.program == "Claude Code" ? " (the same conversation)" : ""
        let pending = ["restarting", "deciding", "waiting"].contains(n.state)
        return n.actions.compactMap { a in
            switch a {
            case "restart":
                return n.state == "restarting" ? ("r", "restart now", "start it now, without waiting\(same)")
                                               : ("r", "restart", "start it again now, in this terminal\(same)")
            case "keep":
                return ("k", "keep running", "restart it now, and again whenever it exits")
            case "end":
                return ("e", "end", pending ? "cancel the restart: it stays ended until you start it" : "it stays ended until you start it")
            case "detach":
                let then: String
                switch n.state {
                case "restarting", "deciding": then = "it still restarts, in the background"
                case "waiting": then = "it keeps waiting, then restarts"
                case "removed": then = "nothing is left to come back to"
                default: then = "the session stays ended"
                }
                return ("d", "detach", "back to your shell; \(then) (\(CommandName.current) attach @mac \(n.session) to come back)")
            default:
                return nil
            }
        }
    }
    /// 818 (the owner: "the status in the JSON is probably the important metadata for the agent … include the possible
    /// actions"): the panel as data for `doz sessions screen --json` — the state, what comes next and exactly the keys the
    /// panel offers, each with the panel's own words and the command an agent runs instead of pressing it.
    static func agentPanel(_ n: NotRunning, now: Date = Date()) -> JSONValue {
        let cmd = CommandName.current
        func command(_ key: String) -> JSONValue {
            switch key {
            case "r": .string("\(cmd) sessions restart @mac \(n.session)")
            case "k": .string("\(cmd) sessions keep @mac \(n.session) && \(cmd) sessions restart @mac \(n.session)")
            case "e": .string("\(cmd) sessions end @mac \(n.session) --yes")
            default: .null
            }
        }
        let ids = ["r": "restart", "k": "keep", "e": "end", "d": "detach"]
        let actions: [JSONValue] = explained(n).map { e in
            .object(["key": .string(e.key), "id": .string(ids[e.key] ?? e.key), "label": .string(e.name), "does": .string(e.what),
                     "command": command(e.key)])
        }
        let iso = ISO8601DateFormatter()
        let restartIn: JSONValue = n.dueAt.map { .number(Double(max(0, Int($0.timeIntervalSince(now).rounded(.up))))) } ?? .null
        let words = n.words(now: now)
        return .object([
            "state": .string(n.state),
            "reason": .string(n.state == "ended" && (n.exitCode ?? 0) != 0 ? "crashed" : n.state),
            "program": n.program.map { .string($0) } ?? .null,
            "exitCode": n.exitCode.map { .number(Double($0)) } ?? .null,
            "at": n.endedAt.map { .string(iso.string(from: $0)) } ?? .null,
            "kept": .bool(n.kept),
            "restartIn": restartIn,
            "pending": n.state == "restarting" && n.dueAt == nil ? .string("restarting") : .null,
            "why": n.why.map { .string($0) } ?? .null,
            "says": .array(words.lines.map { .string($0) }),
            "actions": .array(actions),
        ])
    }

    /// One line for a person or an agent reading `doz sessions screen` as text (stderr): the state and the actions.
    static func agentLine(_ n: NotRunning, now: Date = Date()) -> String {
        let w = n.words(now: now)
        let acts = explained(n).filter { $0.key != "d" }.map { "\($0.name): \(CommandName.current) sessions \($0.key == "k" ? "keep" : $0.key == "e" ? "end" : "restart") @mac \(n.session)" }
        return "\(n.session) is not running — " + w.lines.joined(separator: " ") + (acts.isEmpty ? "" : " (" + acts.joined(separator: "; ") + ")")
    }

    static let explainMinCols = 60
    static let explainMinRows = 20

    // MARK: the rows

    /// What draws `rows` over the bottom of a `termRows`-high screen (the cursor and attributes saved and restored around
    /// it), and the top row it starts at. A panel drawn before from a higher row (`previousTop`: it was taller — a state
    /// with more lines, or keys that went) has those rows cleared too: the owner saw the meta row twice after `e`. Row 1 is
    /// cleared and never drawn on (the owner: "always keep the top row blank").
    static func frame(_ rows: [String], termRows: Int, previousTop: Int?, clear: Bool = false) -> (String, Int) {
        let top = termRows <= 1 ? 1 : max(2, termRows - rows.count + 1)      // row 1 stays blank (the owner), but in a one-row terminal
        var out = syncBegin + "\u{1B}7\u{1B}[0m"
        if clear { out += "\u{1B}[H\u{1B}[2J" }
        if top > 1 { out += "\u{1B}[1;1H\u{1B}[2K" }
        if let old = previousTop, old < top {
            for r in old..<top { out += "\u{1B}[\(r);1H\u{1B}[2K" }
        }
        for (i, r) in rows.enumerated() where top + i <= termRows { out += row(top + i, r) }
        return (out + "\u{1B}[0m\u{1B}8" + syncEnd, top)
    }

    /// 840: one row drawn OVER the old one, then the rest of the line erased (ESC[K after a reset) — never erased first:
    /// an erase-then-write shows a blank row for a moment, and at 10 frames a second the wordmark flickered.
    static func row(_ n: Int, _ text: String) -> String { "\u{1B}[\(n);1H" + text + "\u{1B}[0m\u{1B}[K" }

    /// 840: synchronized output (DEC mode 2026) around each frame, so a terminal that supports it (Ghostty, iTerm2, kitty,
    /// WezTerm, VS Code's) shows the frame whole; one that does not ignores the mode.
    static let syncBegin = "\u{1B}[?2026h", syncEnd = "\u{1B}[?2026l"

    /// `s` in lines of at most `width` characters, broken at spaces (a word longer than the line is cut).
    static func wrapped(_ s: String, _ width: Int) -> [String] {
        guard width > 0, s.count > width else { return [s] }
        var lines: [String] = [], line = ""
        for word in s.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
            if line.isEmpty { line = word } else if line.count + 1 + word.count <= width { line += " " + word } else { lines.append(line); line = word }
            while line.count > width { lines.append(String(line.prefix(width))); line = String(line.dropFirst(width)) }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    /// The rows, each at most `cols - 1` columns wide (without their SGR): the header when `termRows` × `cols` leave room,
    /// a rounded frame titled with the session, the state's line in its colour, the next line, a blank, the keys as Crush
    /// writes its help ("r restart now • e end • d detach"), the note when there is one. `depth` `.none` (NO_COLOR, a dumb
    /// terminal, `--color never`): the same layout, no escape at all.
    static func rows(_ n: NotRunning, note: String?, cols: Int, termRows: Int = 0, depth: Depth = .none, version: String? = nil,
                     countdownFrom: Date? = nil, animation: Double? = nil, style: String = "rotate", offerFresh: Bool = false,
                     now: Date = Date()) -> [String] {
        // The owner (2026-12-08), as the terminal loses rows: "the ascii art disappears but the very first line for dozable
        // with the version number should stay, then move to the right aligned border title, then the border itself should
        // disappear for dealing with 5 lines, then 4, then 3, then 2, then 1". So: the fullest layout that fits `termRows`
        // (0: as many rows as it needs, no wordmark), in this order.
        // The owner: "always keep the top row blank" — the panel never uses row 1 (a margin that also hides what a
        // terminal's reflow leaves there).
        // (A one-row terminal is the exception: that row shows the one-line form.)
        let budget = termRows > 1 ? termRows - 1 : termRows > 0 ? 1 : Int.max
        let width = max(20, cols - 1)
        let inner = width - 4                  // "│ " … " │"
        let w = n.words(now: now)
        let explainRoom = cols >= explainMinCols && termRows >= explainMinRows
        func fit(_ s: String, _ m: Int) -> String { s.count > m ? String(s.prefix(max(0, m - 1))) + "…" : s }
        func boxed(_ plain: String, _ painted: String? = nil) -> String {
            let t = fit(plain, inner)
            let body = painted.map { t == plain ? $0 : t } ?? t
            return paint(frame, "│", depth) + " " + body + String(repeating: " ", count: max(0, inner - t.count)) + " " + paint(frame, "│", depth)
        }
        // The keys on one line, as Crush writes its help ("r restart now • e end"), the key bright, its words muted.
        // 819: after a restart refused because its conversation is open in another Claude, f starts it fresh.
        let parts = w.keys.components(separatedBy: "    ").filter { !$0.isEmpty } + (offerFresh ? ["f start fresh"] : [])
        let plainKeys = parts.joined(separator: " • ")
        func keysLine(_ m: Int) -> String {
            let t = fit(plainKeys, m)
            guard t == plainKeys, depth != .none else { return t }
            return parts.map { p in paint(strong, String(p.prefix(1)), depth, bold: true) + paint(muted, String(p.dropFirst()), depth) }
                .joined(separator: paint(muted, " • ", depth))
        }
        /// The keys over as many lines as `m` needs, broken between keys (never inside one): plain and painted.
        func keyLines(_ m: Int) -> [(plain: String, painted: String)] {
            var lines: [[String]] = [[]]
            for p in parts {
                let cur = lines[lines.count - 1]
                if cur.isEmpty || (cur + [p]).joined(separator: " • ").count <= m { lines[lines.count - 1].append(p) } else { lines.append([p]) }
            }
            return lines.map { ps in
                let plain = fit(ps.joined(separator: " • "), m)
                guard depth != .none, plain == ps.joined(separator: " • ") else { return (plain, plain) }
                return (plain, ps.map { p in paint(strong, String(p.prefix(1)), depth, bold: true) + paint(muted, String(p.dropFirst()), depth) }
                    .joined(separator: paint(muted, " • ", depth)))
            }
        }
        // The owner: "the progress bar should be a countdown (ie start full width and reduce to 0)" — the bar is what is LEFT.
        let countdown = progress(n, now: now, from: countdownFrom).map { 1 - $0 }
        var bottomBar = countdown                 // the bottom border carries the bar when the wordmark does not
        let label = "Dozable™", ver = version.map { "v" + $0 }

        // The framed body: the state's lines (wrapped, never cut), a blank, the keys (explained, or one line), the note.
        func body(explain: Bool) -> [String] {
            var out: [String] = []
            for (i, l) in w.lines.enumerated() {
                for piece in wrapped(l, inner) {
                    out.append(i == 0 ? boxed(piece, paint(stateColour(n), piece, depth, bold: true)) : boxed(piece))
                }
            }
            out.append(boxed(""))
            if explain {
                let ex = explained(n) + (offerFresh ? [(key: "f", name: "start fresh", what: "restart it with a new conversation (its own is open in another Claude)")] : [])
                let nameWidth = (ex.map(\.name.count).max() ?? 0) + 2
                for e in ex {
                    let lead = e.key + "  " + e.name + String(repeating: " ", count: max(0, nameWidth - e.name.count))
                    for (j, piece) in wrapped(e.what, max(10, inner - lead.count)).enumerated() {
                        let left = j == 0 ? lead : String(repeating: " ", count: lead.count)
                        let painted = (j == 0 ? paint(strong, e.key, depth, bold: true) + "  " + e.name
                                                + String(repeating: " ", count: max(0, nameWidth - e.name.count)) : left) + paint(muted, piece, depth)
                        out.append(boxed(left + piece, painted))
                    }
                }
            } else {
                for k in keyLines(inner) { out.append(boxed(k.plain, k.painted)) }
            }
            // An action's note — a refusal says what to do after its colon — wrapped, never cut (the owner's screenshot).
            if let note, !note.isEmpty { for piece in wrapped(note, inner) { out.append(boxed(piece, paint(muted, piece, depth))) } }
            out.append(paint(frame, "╰", depth) + (bottomBar.map { bar(max(0, width - 2), $0, rest: "─", frame, depth) }
                                                     ?? paint(frame, String(repeating: "─", count: max(0, width - 2)), depth)) + paint(frame, "╯", depth))
            return out
        }
        // The top border, titled with the session; `brand`: "Dozable™ v…" right-aligned in it (shortened to the version,
        // then left out, before it would meet the title).
        func top(brand: Bool) -> String {
            let title = fit(w.title, max(1, width - 6))
            let room = width - title.count - 5          // the rule between "╭─ title " and "╮"
            var tag: String?
            if brand {
                for t in [[label, ver].compactMap { $0 }.joined(separator: " "), ver ?? label] where t.count + 6 <= room { tag = t; break }
            }
            guard let tag else {
                return paint(frame, "╭─ ", depth) + paint(strong, title, depth, bold: true) + " "
                    + paint(frame, String(repeating: "─", count: max(0, room)) + "╮", depth)
            }
            let rule = room - tag.count - 3             // "─" … " tag ─╮"
            return paint(frame, "╭─ ", depth) + paint(strong, title, depth, bold: true) + " " + paint(frame, String(repeating: "─", count: rule), depth)
                + " " + paint(strong, tag, depth) + " " + paint(frame, "─╮", depth)
        }

        var candidates: [[String]] = []
        let explainChoices = explainRoom ? [true, false] : [false]
        // The wordmark (under its meta row) only with rows to spare; without it, "Dozable™ v…" goes straight into the border
        // (the owner: "skip the breakpoint where the dozable label and version is above the border").
        if cols >= headerMinCols, termRows >= headerMinRows {
            // While a restart counts down the word stands whole: the bar is the only thing that moves (the owner).
            let head = header(width: width, version: version, depth, progress: countdown, animation: n.dueAt == nil ? animation : nil,
                              style: style)
            bottomBar = nil
            for e in explainChoices { candidates.append(head + [top(brand: false)] + body(explain: e)) }
            bottomBar = countdown
        }
        for e in explainChoices { candidates.append([top(brand: true)] + body(explain: e)) }
        if let fitting = candidates.first(where: { $0.count <= budget }) { return fitting }

        // No frame: 5 lines, then 4, 3, 2, 1.
        let first = w.lines.first ?? "", second = w.lines.count > 1 ? w.lines[1] : ""
        let statePainted = { (s: String) in paint(stateColour(n), s, depth, bold: true) }
        let titleLine = paint(strong, fit(w.title, width), depth, bold: true)
        let noteOrKeys: String = {
            if let note, !note.isEmpty { return paint(muted, fit(note, width), depth) }
            return keysLine(width)
        }()
        let firstShort = first.replacingOccurrences(of: #" at \d\d:\d\d\.$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let merged = n.session + " · " + firstShort
        // Wrapped rather than cut, when the wrapped lines still fit the rows.
        let wrappedLines: [String] = [titleLine] + wrapped(first, width).map { statePainted($0) } + wrapped(second, width)
            + (note.flatMap { $0.isEmpty ? nil : [paint(muted, fit($0, width), depth)] } ?? [""])
            + keyLines(width).map(\.painted)
        if budget >= 5, wrappedLines.count <= budget, wrappedLines.count > 5 { return wrappedLines }
        switch budget {
        case 5...:
            var out = [titleLine, statePainted(fit(first, width)), fit(second, width), "", keysLine(width)]
            if let note, !note.isEmpty { out[3] = paint(muted, fit(note, width), depth) }
            return out
        case 4: return [titleLine, statePainted(fit(first, width)), fit(second, width), noteOrKeys]
        case 3: return [statePainted(fit(merged, width)), fit(second, width), noteOrKeys]
        case 2: return [statePainted(fit(merged, width)), noteOrKeys]
        default:
            let tail = (note.flatMap { $0.isEmpty ? nil : $0 }) ?? plainKeys
            let line = fit(merged + " · " + tail, width)
            return [depth == .none ? line : statePainted(line)]
        }
    }
}

/// 818: a panel key's step — exactly the HostOp of its command.
enum PanelStep: Equatable {
    case restart, end, keep, fresh
    /// 824: the Ctrl-] menu's `k` on a kept session — `doz sessions unkeep @mac S`.
    case unkeep

    var word: String {
        switch self {
        case .restart: "restart"
        case .end: "end"
        case .keep: "keep"
        case .fresh: "fresh restart"
        case .unkeep: "stop keeping"
        }
    }

    /// `doz sessions restart @mac S -d` · `doz sessions end @mac S --yes` · `doz sessions keep @mac S` · `doz sessions unkeep @mac S`.
    static func request(_ step: PanelStep, sandbox: String, session: String, size: TermSize) -> HostRequest {
        switch step {
        case .restart:
            var r = HostRequest(.sessionRestart, name: sandbox)
            r.session = session
            r.cols = size.cols
            r.rows = size.rows
            return r
        case .fresh:
            // `doz sessions restart @mac S --fresh`: a new conversation (the old one is open in another Claude).
            var r = request(.restart, sandbox: sandbox, session: session, size: size)
            r.fresh = true
            return r
        case .end:
            var r = HostRequest(.sessionEnd, name: sandbox)
            r.session = session
            return r
        case .keep:
            var r = HostRequest(.sessionKeep, name: sandbox)
            r.session = session
            r.keep = true
            r.v = HostProtocol.keepVersion
            return r
        case .unkeep:
            var r = request(.keep, sandbox: sandbox, session: session, size: size)
            r.keep = false
            return r
        }
    }
}
