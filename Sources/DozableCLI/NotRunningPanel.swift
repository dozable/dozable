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
            func q(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
            return "\u{1B}[\(b)38;5;\(16 + 36 * q(c.r) + 6 * q(c.g) + q(c.b))m"
        case .basic:
            let code: Int
            switch c {
            case success: code = 32
            case warning: code = 33
            case error: code = 31
            case muted: code = 90
            case bright, strong: code = 94
            default: code = 34   // deep, frame, deciding
            }
            return "\u{1B}[\(b)\(code)m"
        }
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
    static let headerMinCols = 48
    static let headerMinRows = 18

    /// The header: a meta row ("Dozable™" · the version) over the wordmark in its gradient, between two hatch fields of
    /// diagonals — a short one on the left, one to the terminal's edge on the right (stepping down) — each row at most
    /// `width` wide.
    static func header(width: Int, version: String?, _ d: Depth) -> [String] {
        let left = 4, mark = wordmark[0].count
        let right = max(0, width - left - mark - 2)
        let label = "Dozable™", ver = version.map { "v" + $0 } ?? ""
        let gap = max(1, mark - label.count - ver.count)
        let meta = String(repeating: " ", count: left + 1) + paint(strong, label, d, bold: true) + String(repeating: " ", count: gap)
            + paint(strong, ver, d)
        return [meta] + wordmark.enumerated().map { i, row in
            paint(muted, String(repeating: "╱", count: left), d) + " " + gradient(row, deep, bright, d) + " "
                + paint(muted, String(repeating: "╱", count: max(0, right - i)), d)
        }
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
    static let explainMinCols = 60
    static let explainMinRows = 20

    // MARK: the rows

    /// What draws `rows` over the bottom of a `termRows`-high screen (the cursor and attributes saved and restored around
    /// it), and the top row it starts at. A panel drawn before from a higher row (`previousTop`: it was taller — a state
    /// with more lines, or keys that went) has those rows cleared too: the owner saw the meta row twice after `e`.
    static func frame(_ rows: [String], termRows: Int, previousTop: Int?, clear: Bool = false) -> (String, Int) {
        let top = max(1, termRows - rows.count + 1)
        var out = "\u{1B}7\u{1B}[0m"
        if clear { out += "\u{1B}[H\u{1B}[2J" }
        if let old = previousTop, old < top {
            for r in old..<top { out += "\u{1B}[\(r);1H\u{1B}[2K" }
        }
        for (i, r) in rows.enumerated() where top + i <= termRows {
            out += "\u{1B}[\(top + i);1H\u{1B}[2K" + r
        }
        return (out + "\u{1B}[0m\u{1B}8", top)
    }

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
                     now: Date = Date()) -> [String] {
        let width = max(20, cols - 1)
        let inner = width - 4                  // "│ " … " │"
        let w = n.words(now: now)
        func fit(_ s: String, _ m: Int) -> String { s.count > m ? String(s.prefix(max(0, m - 1))) + "…" : s }
        func boxed(_ plain: String, _ painted: String? = nil) -> String {
            let t = fit(plain, inner)
            let body = painted.map { t == plain ? $0 : t } ?? t
            return paint(frame, "│", depth) + " " + body + String(repeating: " ", count: max(0, inner - t.count)) + " " + paint(frame, "│", depth)
        }
        var out: [String] = []
        if cols >= headerMinCols, termRows >= headerMinRows { out += header(width: width, version: version, depth) }
        let title = fit(w.title, max(1, width - 6))
        out.append(paint(frame, "╭─ ", depth) + paint(strong, title, depth, bold: true) + " "
                   + paint(frame, String(repeating: "─", count: max(0, width - title.count - 5)) + "╮", depth))
        // The state's lines are wrapped at the frame, never cut (a narrow terminal kept "until you rest…").
        for (i, l) in w.lines.enumerated() {
            for piece in wrapped(l, inner) {
                out.append(i == 0 ? boxed(piece, paint(stateColour(n), piece, depth, bold: true)) : boxed(piece))
            }
        }
        out.append(boxed(""))
        // Room enough: each key on its own line with what it does; else the keys on one line as Crush writes its help.
        if cols >= explainMinCols, termRows >= explainMinRows {
            let ex = explained(n)
            let nameWidth = (ex.map(\.name.count).max() ?? 0) + 2
            for e in ex {
                let lead = e.key + "  " + e.name + String(repeating: " ", count: max(0, nameWidth - e.name.count))
                let pieces = wrapped(e.what, max(10, inner - lead.count))
                for (j, piece) in pieces.enumerated() {
                    let left = j == 0 ? lead : String(repeating: " ", count: lead.count)
                    let painted = (j == 0 ? paint(strong, e.key, depth, bold: true) + "  " + e.name + String(repeating: " ", count: max(0, nameWidth - e.name.count))
                                          : left) + paint(muted, piece, depth)
                    out.append(boxed(left + piece, painted))
                }
            }
            if let note, !note.isEmpty { out.append(boxed(note, paint(muted, note, depth))) }
            out.append(paint(frame, "╰" + String(repeating: "─", count: max(0, width - 2)) + "╯", depth))
            return out
        }
        // The keys: "r restart now    e end" → "r restart now • e end", the key bright, its words muted.
        let parts = w.keys.components(separatedBy: "    ").filter { !$0.isEmpty }
        let plainKeys = parts.joined(separator: " • ")
        let paintedKeys = parts.map { p -> String in
            let k = String(p.prefix(1)), rest = String(p.dropFirst())
            return paint(strong, k, depth, bold: true) + paint(muted, rest, depth)
        }.joined(separator: paint(muted, " • ", depth))
        out.append(boxed(plainKeys, paintedKeys))
        if let note, !note.isEmpty { out.append(boxed(note, paint(muted, note, depth))) }
        out.append(paint(frame, "╰" + String(repeating: "─", count: max(0, width - 2)) + "╯", depth))
        return out
    }
}

/// 818: a panel key's step — exactly the HostOp of its command.
enum PanelStep: Equatable {
    case restart, end, keep

    var word: String {
        switch self {
        case .restart: "restart"
        case .end: "end"
        case .keep: "keep"
        }
    }

    /// `doz sessions restart @mac S -d` · `doz sessions end @mac S --yes` · `doz sessions keep @mac S`.
    static func request(_ step: PanelStep, sandbox: String, session: String, size: TermSize) -> HostRequest {
        switch step {
        case .restart:
            var r = HostRequest(.sessionRestart, name: sandbox)
            r.session = session
            r.cols = size.cols
            r.rows = size.rows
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
        }
    }
}
