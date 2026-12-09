import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 823: the terminal frame's row (`ui.terminal_frame`, `doz attach --frame`) — what it says, pure (`TerminalFrameTests`).
/// The look is the not-running panel's (owner: "use the same style we did for the detached tui"): its palette, its
/// depth, its hatch. `TerminalFrameFilter` (DozableTUI) keeps the program out of the row; `AttachClient` draws it.
extension NotRunningPanel.RGB {
    static let white = NotRunningPanel.RGB(r: 0xFF, g: 0xFF, b: 0xFF)
    static let black = NotRunningPanel.RGB(r: 0, g: 0, b: 0)
    /// The warning's amber, darker: the inverse bar's hatch while watching.
    static let amberHatch = NotRunningPanel.RGB(r: 0xA8, g: 0x6A, b: 0x0E)
    /// The gradient while watching: the warning's amber, darker to lighter.
    static var amberDark: NotRunningPanel.RGB { mix(NotRunningPanel.warning, black, 0.3) }
    static var amberLight: NotRunningPanel.RGB { mix(NotRunningPanel.warning, white, 0.25) }
    /// `a` toward `b` by `t` (0…1).
    static func mix(_ a: NotRunningPanel.RGB, _ b: NotRunningPanel.RGB, _ t: Double) -> NotRunningPanel.RGB {
        NotRunningPanel.RGB(r: a.r + Int((Double(b.r - a.r) * t).rounded()), g: a.g + Int((Double(b.g - a.g) * t).rounded()),
                            b: a.b + Int((Double(b.b - a.b) * t).rounded()))
    }
}

enum TerminalFrame {
    /// Watching (read-only: no key reaches the program, the session's size is never this terminal's) or in control.
    enum Mode: Equatable { case control, watch }

    /// The fewest rows a terminal needs for the frame (fewer: the program gets them all).
    static let minimumRows = 10

    /// Whether this attach reserves the row: asked for (`--frame` / `--no-frame` over the setting), and only on a terminal
    /// (stdin and stdout) with at least `minimumRows` rows.
    static func wanted(flag: Bool?, setting: String?) -> Bool { flag ?? (setting == "on") }
    static func active(wanted: Bool, stdinTTY: Bool, stdoutTTY: Bool, rows: Int) -> Bool {
        wanted && stdinTTY && stdoutTTY && rows >= minimumRows
    }

    /// The size the session is told: one row fewer while the frame shows.
    static func sessionSize(_ terminal: TermSize, frame: Bool) -> TermSize {
        frame ? TermSize(cols: terminal.cols, rows: terminal.rows &- 1) : terminal
    }

    /// The words of the mode, as the frame, the menu and the attach line say them.
    static func modeWords(_ m: Mode) -> String { m == .control ? "● control" : "◌ watching — read-only" }

    /// "the session is 200×60, larger than this terminal" — a watcher's session it cannot show whole (never scaled).
    static func oversize(session: TermSize?, terminal: TermSize, frame: Bool) -> String? {
        guard let s = session, s.cols > 0, s.rows > 0 else { return nil }
        let room = sessionSize(terminal, frame: frame)
        guard s.cols > room.cols || s.rows > room.rows else { return nil }
        return "\(s.cols)×\(s.rows) session > \(terminal.cols)×\(terminal.rows) terminal"
    }

    /// The key hint at the right: the menu, and in watch mode how to take control. Nil with no detach key (no menu).
    static func hint(_ m: Mode, key: String?) -> String? {
        guard let key else { return nil }
        return m == .control ? "\(key) menu" : "\(key) c control"
    }

    /// `ui.terminal_frame_theme`: how the row is drawn. Every theme says the same words, steps down in the same order, is at
    /// most `cols − 1` columns and resets the colours after itself; with colour off every theme is `plain`.
    enum Theme: String, CaseIterable, Equatable, Sendable {
        /// Coloured words on the terminal's own background.
        case plain
        /// A solid bar: Dozable's blue in control, amber while watching; white words, the hatch darker.
        case inverse
        /// A bar whose background runs from deep to bright blue (watching: darker to lighter amber).
        case gradient
        /// Blocks: "Dozable", the session, the mode and the key each on its own background; the hatch on the terminal's.
        case segments
        /// The plain row with "Dozable" and the mode as badges.
        case badges
        /// The panel's border: a line with the words set into it.
        case rule

        /// One line for the chooser and the manual.
        var words: String {
            switch self {
            case .plain: "coloured words on your terminal's background"
            case .inverse: "a solid bar: blue in control, amber watching"
            case .gradient: "a bar shading from deep to bright blue"
            case .segments: "blocks of colour for each part"
            case .badges: "the plain row with Dozable and the mode as badges"
            case .rule: "a line, like the panel's border"
            }
        }
    }

    /// `ui.terminal_frame_theme` (an unknown value: plain).
    static func theme(setting: String?) -> Theme { setting.flatMap(Theme.init(rawValue:)) ?? .plain }

    /// What each piece of the row is (its colour depends on the theme).
    enum Kind: Equatable { case gap, mark, who, mode, note, dot, hatch, hint, rule, cut, mouseOn, mouseOff }

    /// 825: the mouse indicator at the row's right end (`ui.terminal_frame_mouse`): `on` — a click on the row reaches
    /// Dozable (the program has mouse reporting on); `off` — it does not. nil: the setting is off (no indicator).
    enum MouseState: Equatable, Sendable { case on, off }
    /// One cell each, in the family of the row's own ● and ◌ (geometric shapes, never an emoji: a terminal draws them in
    /// one cell wherever it draws the mode's ●).
    static let mouseOnGlyph = "◉", mouseOffGlyph = "○"
    struct Tok: Equatable { var text: String; var kind: Kind }

    /// The row's pieces, in order — the layout every theme shares. `rule`: the rule theme's own joints (a line between
    /// the words instead of spaces and the hatch); the words and the order they go as the row narrows are the same.
    static func tokens(session: String, place: String, mode: Mode, cols: Int, key: String?, oversize: String? = nil,
                       flash: String? = nil, rule: Bool = false, mouse: MouseState? = nil) -> [Tok] {
        let width = max(1, cols - 1)
        let modeText = flash ?? modeWords(mode)
        let note = mode == .watch ? oversize : nil
        let hintText = hint(mode, key: key)
        let sep: [Tok] = rule ? [Tok(text: " ", kind: .gap), Tok(text: "─", kind: .rule), Tok(text: " ", kind: .gap)] : [Tok(text: "  ", kind: .gap)]
        let dot: [Tok] = [Tok(text: " · ", kind: .dot)]
        let markT = Tok(text: "Dozable", kind: .mark), whoT = Tok(text: "\(session) · \(place)", kind: .who)
        let modeT = Tok(text: modeText, kind: .mode)
        var lefts: [[Tok]]
        if let note {
            let n = Tok(text: note, kind: .note)
            lefts = [[n] + dot + [modeT] + dot + [whoT], [n] + dot + [modeT]]
        } else {
            lefts = [[markT] + sep + [whoT] + sep + [modeT], [whoT] + sep + [modeT]]
        }
        let lead: [Tok] = rule ? [Tok(text: "──", kind: .rule), Tok(text: " ", kind: .gap)] : [Tok(text: " ", kind: .gap)]
        func w(_ ts: [Tok]) -> Int { ts.reduce(0) { $0 + $1.text.count } }
        // The indicator: a space and its glyph at the right end — the last thing to go before the words are cut.
        let indicator: [Tok] = mouse.map {
            [Tok(text: " ", kind: .gap), $0 == .on ? Tok(text: mouseOnGlyph, kind: .mouseOn) : Tok(text: mouseOffGlyph, kind: .mouseOff)]
        } ?? []
        var ind: [Tok] = []
        func build(_ left: [Tok], hint h: Bool, hatch: Bool) -> [Tok]? {
            let l = lead + left
            var right: [Tok] = []
            if h, let t = hintText {
                right = rule ? [Tok(text: t, kind: .hint), Tok(text: " ", kind: .gap), Tok(text: "──", kind: .rule)]
                             : [Tok(text: " " + t + (ind.isEmpty ? " " : ""), kind: .hint)]
            }
            right += ind
            let gap = width - w(l) - w(right)
            guard gap >= 1 else { return nil }
            var fill: [Tok]
            if rule {
                fill = gap >= 3 ? [Tok(text: " ", kind: .gap), Tok(text: String(repeating: "─", count: gap - (right.isEmpty ? 1 : 2)), kind: .rule)]
                                    + (right.isEmpty ? [] : [Tok(text: " ", kind: .gap)])
                                : [Tok(text: String(repeating: " ", count: gap), kind: .gap)]
            } else if hatch && gap >= 3 {
                fill = [Tok(text: " ", kind: .gap), Tok(text: String(repeating: "╱", count: gap - 2), kind: .hatch), Tok(text: " ", kind: .gap)]
            } else {
                fill = [Tok(text: String(repeating: " ", count: gap), kind: .gap)]
            }
            return l + fill + right
        }
        for withIndicator in indicator.isEmpty ? [false] : [true, false] {
            ind = withIndicator ? indicator : []
            for left in lefts {
                for (h, hatch) in [(true, true), (true, false)] {
                    if let r = build(left, hint: h, hatch: hatch) { return r }
                }
            }
            if let last = lefts.last, let r = build(last, hint: false, hatch: false) { return r }
        }
        // Narrow: the shortest left, cut (its first words — the size, when watching a bigger session — kept).
        let plain = " " + (lefts.last?.map(\.text).joined() ?? "")
        return [Tok(text: plain.count > width ? String(plain.prefix(max(0, width - 1))) + "…" : plain, kind: .cut)]
    }

    /// The row, at most `cols − 1` columns (the last column is never written: no wrap). In control: " Dozable  SESSION ·
    /// PLACE  ● control ╱╱╱  Ctrl-] menu ". Watching a session bigger than this terminal, the size comes FIRST, so a
    /// narrow terminal still says it: " 100×30 session > 60×20 terminal · ◌ watching — read-only
    /// · SESSION · PLACE ╱╱  Ctrl-] c control ". The fullest form that fits: the hatch goes first, then "Dozable" and the session, then
    /// the key hint, then the end is cut with "…". `depth` `.none`: the same words, no escape (every theme is plain). `flash`:
    /// a short message in place of the mode (a watcher's key — "read-only"), in the warning colour. `theme`: how it is drawn.
    static func line(session: String, place: String, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                     oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil) -> String {
        typealias P = NotRunningPanel
        let t = depth == .none ? .plain : theme
        let toks = tokens(session: session, place: place, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash, rule: t == .rule,
                          mouse: mouse)
        let amber = mode == .watch || flash != nil
        let modeColour = flash != nil ? P.warning : mode == .control ? P.success : P.warning
        let cutColour = (mode == .watch && oversize != nil) || flash != nil ? P.warning : (mode == .control ? P.success : P.warning)
        let width = max(1, cols - 1)

        // The token painters: plain and rule paint words; the bar themes paint each cell.
        func plainPaint(_ x: Tok) -> String {
            switch x.kind {
            case .gap, .dot, .who: return x.text
            case .mark: return P.paint(P.strong, x.text, depth, bold: true)
            case .mode: return P.paint(modeColour, x.text, depth, bold: true)
            case .note: return P.paint(P.warning, x.text, depth)
            case .hatch, .hint: return P.paint(P.muted, x.text, depth)
            case .rule: return P.paint(P.frame, x.text, depth)
            case .cut: return depth == .none ? x.text : P.paint(cutColour, x.text, depth)
            case .mouseOn: return P.paint(P.bright, x.text, depth, bold: true)
            case .mouseOff: return P.paint(P.muted, x.text, depth)
            }
        }
        switch t {
        case .plain, .rule:
            return toks.map(plainPaint).joined()
        case .badges:
            if toks.first?.kind == .cut { return toks.map(plainPaint).joined() }
            let owners = owners(toks, keep: [.mark, .mode])
            var out = ""
            var cells: [(Character, Cell)] = []
            func flush() { if !cells.isEmpty { out += paintCells(cells, depth); cells = [] } }
            for (i, x) in toks.enumerated() {
                if owners[i].allSatisfy({ $0 == nil }) { flush(); out += plainPaint(x); continue }
                for (j, ch) in x.text.enumerated() {
                    switch owners[i][j] {
                    case .mark: cells.append((ch, Cell(bg: P.strong, fg: .white, bold: true)))
                    case .mode: cells.append((ch, Cell(bg: amber ? P.warning : P.success, fg: .white, bold: true)))
                    default:
                        flush()
                        out += x.kind == .gap || x.kind == .dot ? String(ch) : plainPaint(Tok(text: String(ch), kind: x.kind))
                    }
                }
            }
            flush()
            return out.hasSuffix("\u{1B}[0m") ? out : out + "\u{1B}[0m"
        case .inverse, .gradient, .segments:
            let text = toks.map(\.text).joined()
            let padded = text + String(repeating: " ", count: max(0, width - text.count))
            let kinds: [Kind] = toks.flatMap { x in Array(repeating: x.kind, count: x.text.count) }
                + Array(repeating: Kind.gap, count: max(0, width - text.count))
            let n = max(1, padded.count - 1)
            let (from, to) = amber ? (P.RGB.amberDark, P.RGB.amberLight) : (P.deep, P.bright)
            let segOwners: [Kind?]? = t == .segments && toks.first?.kind != .cut
                ? owners(toks, keep: [.mark, .who, .mode, .note, .hint]).flatMap { $0 } + Array(repeating: nil, count: max(0, width - text.count))
                : nil
            var cells: [(Character, Cell)] = []
            for (i, ch) in padded.enumerated() {
                let k = kinds[i]
                var c: Cell
                if let so = segOwners {
                    switch so[i] {
                    case .mark?, .hint?: c = Cell(bg: P.deep, fg: .white, bold: so[i] == .mark)
                    case .who?: c = Cell(bg: P.strong, fg: .white)
                    case .mode?: c = Cell(bg: amber ? P.warning : P.success, fg: .white, bold: true)
                    case .note?: c = Cell(bg: P.warning, fg: .white)
                    default:
                        c = Cell(bg: nil, fg: k == .hatch || k == .mouseOff ? P.muted : k == .mouseOn ? P.bright : nil, bold: k == .mouseOn)
                    }
                } else if t == .gradient && depth != .basic {
                    let bg = P.RGB.mix(from, to, Double(i) / Double(n))
                    c = Cell(bg: bg, fg: k == .hatch || k == .mouseOff ? P.RGB.mix(bg, .black, 0.3) : .white, bold: k == .mark || k == .mouseOn)
                } else {
                    // inverse (and gradient and segments in 16 colours, or a cut row)
                    let dim = k == .hatch || k == .mouseOff
                    c = Cell(bg: amber ? P.warning : P.strong, fg: dim ? (amber ? .amberHatch : P.deep) : .white, bold: k == .mark || k == .mouseOn,
                             basicHatch: dim)
                }
                cells.append((ch, c))
            }
            return paintCells(cells, depth)
        }
    }

    /// One cell's look in a bar theme.
    struct Cell: Equatable {
        var bg: NotRunningPanel.RGB?
        var fg: NotRunningPanel.RGB?
        var bold = false
        /// The hatch on an inverse bar in 16 colours: grey.
        var basicHatch = false
    }

    /// Cells painted, an SGR only where the look changes, reset at the end.
    static func paintCells(_ cells: [(Character, Cell)], _ d: NotRunningPanel.Depth) -> String {
        typealias P = NotRunningPanel
        var out = "\u{1B}[0m"
        var last: Cell?
        for (ch, c) in cells {
            if c != last {
                out += "\u{1B}[0m" + (c.bold ? "\u{1B}[1m" : "") + (c.bg.map { P.bg($0, d) } ?? "")
                if let f = c.fg {
                    if d == .basic { out += c.basicHatch ? "\u{1B}[37m" : f == .white ? "\u{1B}[97m" : P.fg(f, d) }
                    else { out += P.fg(f, d) }
                }
                last = c
            }
            out.append(ch)
        }
        return out + "\u{1B}[0m"
    }

    /// Each character's owner: a word's own kind, and for the spaces and dots between words, the word they pad — the
    /// first after a word is its, the last before a word is that word's (a run of one: the word before, or after when
    /// none is). Only kinds in `keep` own anything; the rest nil.
    static func owners(_ toks: [Tok], keep: Set<Kind>) -> [[Kind?]] {
        var out: [[Kind?]] = toks.map { x in Array(repeating: keep.contains(x.kind) ? x.kind : nil, count: x.text.count) }
        var i = 0
        while i < toks.count {
            guard toks[i].kind == .gap || toks[i].kind == .dot else { i += 1; continue }
            var j = i
            while j < toks.count, toks[j].kind == .gap || toks[j].kind == .dot { j += 1 }
            // the run is toks[i..<j]
            let cells = (i..<j).flatMap { t in (0..<toks[t].text.count).map { (t, $0) } }
            let before = i > 0 && keep.contains(toks[i - 1].kind) ? toks[i - 1].kind : nil
            let after = j < toks.count && keep.contains(toks[j].kind) ? toks[j].kind : nil
            if let f = cells.first {
                if cells.count == 1 { out[f.0][f.1] = before ?? after }
                else {
                    out[f.0][f.1] = before
                    let l = cells[cells.count - 1]
                    out[l.0][l.1] = after
                }
            }
            i = j
        }
        return out
    }

    /// What `doz attach` says on stderr when it starts watching, and the notice line with the frame off.
    static func watchingLine(session: String, key: String?, oversize: String? = nil) -> String {
        // The size first: a narrow terminal cuts the end of the line, never the size.
        (oversize.map { $0 + " · " } ?? "") + "watching \(session) — read-only" + (key.map { " · \($0) c to take control" } ?? "")
    }
}
