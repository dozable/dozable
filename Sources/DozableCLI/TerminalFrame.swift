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
    /// 840: the fewest rows for the neutral theme's two-line frame (its border line above the info row); from
    /// `minimumRows` to one fewer than this it is the info row alone.
    static let twoLineRows = 20
    /// 840: how long a watcher's ignored key shows its warning (the words, and the border segment above them).
    static let flashSeconds: TimeInterval = 3

    /// 840, 843: how many rows the frame keeps at the bottom of a `rows`-high terminal: none under `minimumRows`; two from
    /// `twoLineRows` when the border row is on (`ui.terminal_frame_border`, every theme — with colour: with colour off every
    /// theme is plain, one row); else one.
    static func reserved(theme: Theme, depth: NotRunningPanel.Depth, rows: Int, border: Bool = true) -> Int {
        guard rows >= minimumRows else { return 0 }
        return border && depth != .none && rows >= twoLineRows ? 2 : 1
    }

    /// Whether this attach reserves the row: asked for (`--frame` / `--no-frame` over the setting), and only on a terminal
    /// (stdin and stdout) with at least `minimumRows` rows.
    static func wanted(flag: Bool?, setting: String?) -> Bool { flag ?? (setting == "on") }
    static func active(wanted: Bool, stdinTTY: Bool, stdoutTTY: Bool, rows: Int) -> Bool {
        wanted && stdinTTY && stdoutTTY && rows >= minimumRows
    }

    /// The size the session is told: one row fewer while the frame shows.
    static func sessionSize(_ terminal: TermSize, frame: Bool) -> TermSize { sessionSize(terminal, reserved: frame ? 1 : 0) }
    /// 840: the size the session is told: the frame's `reserved` rows fewer.
    static func sessionSize(_ terminal: TermSize, reserved: Int) -> TermSize {
        TermSize(cols: terminal.cols, rows: terminal.rows &- UInt16(max(0, min(2, reserved))))
    }

    /// The words of the mode, as the frame, the menu and the attach line say them.
    static func modeWords(_ m: Mode) -> String { m == .control ? "● control" : "◌ watching — read-only" }

    /// "the session is 200×60, larger than this terminal" — a watcher's session it cannot show whole (never scaled).
    static func oversize(session: TermSize?, terminal: TermSize, frame: Bool) -> String? {
        oversize(session: session, terminal: terminal, reserved: frame ? 1 : 0)
    }
    static func oversize(session: TermSize?, terminal: TermSize, reserved: Int) -> String? {
        guard let s = session, s.cols > 0, s.rows > 0 else { return nil }
        let room = sessionSize(terminal, reserved: reserved)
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
        /// 840 (the default): dark greys, the info at the right, a border line above it when there is room; colour only
        /// for a key ignored while watching, a session bigger than this terminal, and a crash.
        case neutral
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
            case .neutral: "dark greys, the info at the right; colour only for a warning or a crash"
            case .plain: "coloured words on your terminal's background"
            case .inverse: "a solid bar: blue in control, amber watching"
            case .gradient: "a bar shading from deep to bright blue"
            case .segments: "blocks of colour for each part"
            case .badges: "the plain row with Dozable and the mode as badges"
            case .rule: "a line, like the panel's border"
            }
        }
    }

    /// `ui.terminal_frame_theme` (unset or an unknown value: neutral, the default).
    static func theme(setting: String?) -> Theme { setting.flatMap(Theme.init(rawValue:)) ?? .neutral }

    /// 840: the session's program is not running (the not-running panel shows) — the frame stays and says so, with the
    /// exit code: "■ ended — exit 0", or "■ crashed — exit 137" (any other code).
    enum Ended: Equatable, Sendable {
        case ended(Int?), crashed(Int)
        init(exitCode: Int?) { self = exitCode.map { $0 == 0 ? .ended(0) : .crashed($0) } ?? .ended(nil) }
        var crashed: Bool { if case .crashed = self { return true }; return false }
        var words: String {
            switch self {
            case .ended(let c): "■ ended" + (c.map { " — exit \($0)" } ?? "")
            case .crashed(let c): "■ crashed — exit \(c)"
            }
        }
    }

    /// What each piece of the row is (its colour depends on the theme).
    enum Kind: Equatable { case gap, mark, who, mode, note, dot, hatch, hint, rule, cut, mouseOn, mouseOff, folder, attention, others,
                           /// 942: `↻` — this session's holder, or this attach, is older than the running doz.
                           update }

    /// 825: the mouse indicator at the row's right end (`ui.terminal_frame_mouse`): `on` — a click on the row reaches
    /// Dozable (the program has mouse reporting on); `off` — it does not. nil: the setting is off (no indicator).
    enum MouseState: Equatable, Sendable { case on, off }
    /// One cell each, in the family of the row's own ● and ◌ (geometric shapes, never an emoji: a terminal draws them in
    /// one cell wherever it draws the mode's ●).
    static let mouseOnGlyph = "◉", mouseOffGlyph = "○"
    /// 942: the update mark (U+21BB, one cell), just before the mouse mark while the session's holder or this attach is older
    /// than the running doz — in the panels' amber (an invitation: a restart brings it up to date). Never on an ended session.
    static let updateGlyph = "↻"
    struct Tok: Equatable { var text: String; var kind: Kind }

    /// The row's pieces, in order — the layout every theme shares. `rule`: the rule theme's own joints (a line between
    /// the words instead of spaces and the hatch); the words and the order they go as the row narrows are the same.
    /// 855: `folder` — the session's folder (shown with `~`), after the place; shortened from the left as the row narrows
    /// and the FIRST piece to go (`folderForms`), so the drop order after it is the one before.
    static func tokens(session: String, place: String, mode: Mode, cols: Int, key: String?, oversize: String? = nil,
                       flash: String? = nil, rule: Bool = false, mouse: MouseState? = nil, ended: Ended? = nil,
                       folder: String? = nil) -> [Tok] {
        tokens(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, key: key, oversize: oversize, flash: flash, rule: rule,
               mouse: mouse, ended: ended)
    }
    /// 859: the row's words as one `FrameWords` — with the attention piece after the place ("◆ waiting on you", "◇ your
    /// turn") and "+N waiting" after it; the latter goes after "Dozable" and before the key hint as the row narrows, the
    /// former only with the cut. Ended: neither (no program to wait on).
    static func tokens(_ fw: FrameWords, mode: Mode, cols: Int, key: String?, oversize: String? = nil,
                       flash: String? = nil, rule: Bool = false, mouse: MouseState? = nil, ended: Ended? = nil) -> [Tok] {
        let session = fw.session, place = fw.place, folder = fw.folder
        let width = max(1, cols - 1)
        // 840: ended or crashed says so in place of the mode; no hint, no note, no mouse mark (no program to click).
        let modeText = ended?.words ?? flash ?? modeWords(mode)
        let note = ended == nil && mode == .watch ? oversize : nil
        let hintText = ended == nil ? hint(mode, key: key) : nil
        let mouse = ended == nil ? mouse : nil
        let sep: [Tok] = rule ? [Tok(text: " ", kind: .gap), Tok(text: "─", kind: .rule), Tok(text: " ", kind: .gap)] : [Tok(text: "  ", kind: .gap)]
        let dot: [Tok] = [Tok(text: " · ", kind: .dot)]
        let markT = Tok(text: "Dozable", kind: .mark), whoT = Tok(text: "\(session) · \(place)", kind: .who)
        let modeT = Tok(text: modeText, kind: .mode)
        var lefts: [[Tok]]
        let att: [Tok] = ended == nil ? (fw.attention.map { sep + [Tok(text: fw.words($0), kind: .attention)] } ?? []) : []
        let others: [Tok] = ended == nil && fw.others > 0 ? sep + [Tok(text: FrameWords.othersWords(fw.others), kind: .others)] : []
        if let note {
            let n = Tok(text: note, kind: .note)
            lefts = [[n] + dot + [modeT] + dot + [whoT] + att, [n] + dot + [modeT]]
        } else {
            lefts = [[markT] + sep + [whoT] + att + others + sep + [modeT], [whoT] + att + others + sep + [modeT]]
            if fw.attention == .working {
                // 859: working is the least urgent: it goes before "+N waiting".
                lefts.append([whoT] + others + sep + [modeT])
                if !others.isEmpty { lefts.append([whoT] + sep + [modeT]) }
            } else if !others.isEmpty { lefts.append([whoT] + att + sep + [modeT]) }
            // 855: the folder after the place, in its shorter forms, before every form without it (the first piece to go).
            lefts = folderForms(folder).map { f in [markT] + sep + [whoT] + dot + [Tok(text: f, kind: .folder)] + att + others + sep + [modeT] } + lefts
            // 872: the other session that waits, by name, while there is room.
            if !others.isEmpty {
                lefts = expandOthers(lefts, forms: fw.othersForms, isOthers: { $0.kind == .others }, with: { Tok(text: $1, kind: $0.kind) })
            }
        }
        let lead: [Tok] = rule ? [Tok(text: "──", kind: .rule), Tok(text: " ", kind: .gap)] : [Tok(text: " ", kind: .gap)]
        func w(_ ts: [Tok]) -> Int { ts.reduce(0) { $0 + $1.text.count } }
        // The indicator: a space and its glyph at the right end — the last thing to go before the words are cut. 942: the
        // update mark just before it (alone with the mouse setting off); the two go together, as one group.
        let indicator: [Tok] = (ended == nil && fw.behind ? [Tok(text: " ", kind: .gap), Tok(text: updateGlyph, kind: .update)] : [])
            + (mouse.map {
                [Tok(text: " ", kind: .gap), $0 == .on ? Tok(text: mouseOnGlyph, kind: .mouseOn) : Tok(text: mouseOffGlyph, kind: .mouseOff)]
            } ?? [])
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
    /// `fill`: a bar theme's last column filled with its colour (`ESC[K` under the bar's background — the bar meets the
    /// terminal's edge without writing that column); false where the row is drawn inside something (the chooser's
    /// samples). `ended`: the program is not running (840).
    static func line(session: String, place: String, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                     oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                     ended: Ended? = nil, fill: Bool = true, folder: String? = nil) -> String {
        line(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, depth: depth, key: key, oversize: oversize, flash: flash,
             theme: theme, mouse: mouse, ended: ended, fill: fill)
    }
    /// 859: the row for `FrameWords`. `fw.lit`: the waiting word lit (the attention blink's on step, and steady after it); its
    /// off step draws "◆ waiting on you" in the bar's own look —
    /// a change of STYLE only: the same characters, the same kinds (a click on the name still finds it).
    static func line(_ fw: FrameWords, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                     oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                     ended: Ended? = nil, fill: Bool = true) -> String {
        typealias P = NotRunningPanel
        let t = depth == .none ? .plain : theme
        let lit = fw.lit || ended != nil
        // The blink's off step: the waiting word in the bar's plain look (the same characters and kinds).
        let dim = fw.attention == .waiting && !lit
        let calm = fw.attention == .working             // 859: working: a calm colour, never amber, no block
        if t == .neutral {
            let cells = neutralCells(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash,
                                     mouse: mouse, ended: ended)
            return neutralInfo(cells, depth, fill: fill, lit: lit)
        }
        let toks = tokens(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash, rule: t == .rule,
                          mouse: mouse, ended: ended)
        let attentionColour: P.RGB = fw.attention == .waiting ? Graphite.warning : fw.attention == .error ? P.error
            : fw.attention == .working ? Graphite.working : Graphite.turn
        let crashed = ended?.crashed == true
        let amber = ended == nil && (mode == .watch || flash != nil)
        let modeColour = crashed ? P.error : ended != nil ? P.muted : flash != nil ? P.warning : mode == .control ? P.success : P.warning
        let cutColour = crashed ? P.error : ended != nil ? P.muted
            : (mode == .watch && oversize != nil) || flash != nil ? P.warning : (mode == .control ? P.success : P.warning)
        let modeBG = crashed ? P.error : ended != nil ? P.muted : amber ? P.warning : P.success
        let width = max(1, cols - 1)

        // 859: the attention piece as a block of its own on a bar or a badge row — "◆ waiting on you" amber (black words; on an
        // amber bar the other way round), "◇ your turn" the soft green, "◇ stopped with an error" red — so it stands out on
        // every theme's bar as amber does in neutral. The words carry the meaning; the block only draws the eye.
        func attentionCell(onAmber: Bool) -> Cell {
            switch fw.attention {
            case .waiting?: return onAmber ? Cell(bg: .black, fg: Graphite.warning, bold: true) : Cell(bg: Graphite.warning, fg: .black, bold: true)
            case .error?: return Cell(bg: P.error, fg: .white, bold: true)
            case .working?: return Cell(bg: P.deep, fg: .white)
            case .yourTurn?, nil: return Cell(bg: Graphite.turn, fg: .black)
            }
        }
        /// "+N waiting" on a bar: amber words (dark on an amber bar).
        func othersCell(bg: P.RGB?, onAmber: Bool) -> Cell { Cell(bg: bg, fg: onAmber ? .black : P.RGB.amberLight, bold: true) }

        // The token painters: plain and rule paint words; the bar themes paint each cell.
        func plainPaint(_ x: Tok) -> String {
            switch x.kind {
            case .gap, .dot: return x.text
            case .who: return x.text
            case .attention: return dim ? x.text : P.paint(attentionColour, x.text, depth, bold: fw.attention == .waiting)
            case .others: return P.paint(Graphite.warning, x.text, depth)
            case .folder: return P.paint(P.muted, x.text, depth)
            case .mark: return P.paint(P.strong, x.text, depth, bold: true)
            case .mode: return P.paint(modeColour, x.text, depth, bold: true)
            case .note: return P.paint(P.warning, x.text, depth)
            case .hatch, .hint: return P.paint(P.muted, x.text, depth)
            case .rule: return P.paint(P.frame, x.text, depth)
            case .cut: return depth == .none ? x.text : P.paint(cutColour, x.text, depth)
            case .mouseOn: return P.paint(P.bright, x.text, depth, bold: true)
            case .mouseOff: return P.paint(P.muted, x.text, depth)
            case .update: return P.paint(P.warning, x.text, depth, bold: true)
            }
        }
        switch t {
        case .neutral, .plain, .rule:
            return toks.map(plainPaint).joined()
        case .badges:
            if toks.first?.kind == .cut { return toks.map(plainPaint).joined() }
            let owners = owners(toks, keep: dim || calm ? [.mark, .mode] : [.mark, .mode, .attention])
            var out = ""
            var cells: [(Character, Cell)] = []
            func flush() { if !cells.isEmpty { out += paintCells(cells, depth); cells = [] } }
            for (i, x) in toks.enumerated() {
                if owners[i].allSatisfy({ $0 == nil }) { flush(); out += plainPaint(x); continue }
                for (j, ch) in x.text.enumerated() {
                    switch owners[i][j] {
                    case .mark: cells.append((ch, Cell(bg: P.strong, fg: .white, bold: true)))
                    case .mode: cells.append((ch, Cell(bg: modeBG, fg: .white, bold: true)))
                    case .attention: cells.append((ch, attentionCell(onAmber: false)))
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
                ? owners(toks, keep: [.mark, .who, .mode, .note, .hint, .attention]).flatMap { $0 } + Array(repeating: nil, count: max(0, width - text.count))
                : nil
            var cells: [(Character, Cell)] = []
            for (i, ch) in padded.enumerated() {
                let k = kinds[i]
                var c: Cell
                if let so = segOwners {
                    switch so[i] {
                    case .mark?, .hint?: c = Cell(bg: P.deep, fg: .white, bold: so[i] == .mark)
                    case .who?: c = Cell(bg: P.strong, fg: .white)
                    case .mode?: c = Cell(bg: modeBG, fg: .white, bold: true)
                    case .note?: c = Cell(bg: P.warning, fg: .white)
                    case .attention?: c = dim ? Cell(bg: P.strong, fg: .white) : attentionCell(onAmber: false)
                    default:
                        c = k == .others || k == .update ? Cell(bg: nil, fg: Graphite.warning, bold: true)
                            : Cell(bg: nil, fg: k == .hatch || k == .mouseOff ? P.muted : k == .mouseOn ? P.bright : nil, bold: k == .mouseOn)
                    }
                } else if t == .gradient && depth != .basic {
                    let bg = P.RGB.mix(from, to, Double(i) / Double(n))
                    c = k == .update ? Cell(bg: bg, fg: amber ? .black : Graphite.warning, bold: true)
                        : Cell(bg: bg, fg: k == .hatch || k == .mouseOff ? P.RGB.mix(bg, .black, 0.3) : .white,
                               bold: k == .mark || k == .mouseOn)
                } else {
                    // inverse (and gradient and segments in 16 colours, or a cut row)
                    let dim = k == .hatch || k == .mouseOff
                    c = k == .update
                        // 942: amber on the blue bar; black on an amber (watching) bar — 16 colours: yellow, black on yellow.
                        ? Cell(bg: amber ? P.warning : P.strong, fg: amber ? .black : Graphite.warning, bold: true, basicBlack: amber)
                        : Cell(bg: amber ? P.warning : P.strong, fg: dim ? (amber ? .amberHatch : P.deep) : .white,
                               bold: k == .mark || k == .mouseOn,
                               basicHatch: dim)
                }
                if segOwners == nil, k == .attention, !dim, !calm { c = attentionCell(onAmber: amber) }
                if segOwners == nil, k == .others { c = othersCell(bg: c.bg, onAmber: amber) }
                cells.append((ch, c))
            }
            // 840: a bar's last column, by ESC[K under its colour (segments is blocks on the terminal's own background).
            let edge = fill && t != .segments ? cells.last?.1.bg : nil
            return paintCells(cells, depth, fill: edge)
        }
    }

    /// One cell's look in a bar theme.
    struct Cell: Equatable {
        var bg: NotRunningPanel.RGB?
        var fg: NotRunningPanel.RGB?
        var bold = false
        /// The hatch on an inverse bar in 16 colours: grey.
        var basicHatch = false
        /// 942: black words in 16 colours (the update mark on an amber bar).
        var basicBlack = false
    }

    /// Cells painted, an SGR only where the look changes, reset at the end.
    static func paintCells(_ cells: [(Character, Cell)], _ d: NotRunningPanel.Depth, fill: NotRunningPanel.RGB? = nil) -> String {
        typealias P = NotRunningPanel
        var out = "\u{1B}[0m"
        var last: Cell?
        for (ch, c) in cells {
            if c != last {
                out += "\u{1B}[0m" + (c.bold ? "\u{1B}[1m" : "") + (c.bg.map { P.bg($0, d) } ?? "")
                if let f = c.fg {
                    if d == .basic { out += c.basicHatch ? "\u{1B}[37m" : c.basicBlack ? "\u{1B}[30m" : f == .white ? "\u{1B}[97m" : P.fg(f, d) }
                    else { out += P.fg(f, d) }
                }
                last = c
            }
            out.append(ch)
        }
        if let f = fill, d != .none { out += "\u{1B}[0m" + P.bg(f, d) + "\u{1B}[K" }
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

// MARK: 840 — the neutral theme (variation A, "Graphite"): dark greys, the info right-aligned, a border line above it

extension TerminalFrame {
    /// The neutral theme's colours (owner, 10 Dec: "a darker, neutral frame row (grays only with colour used purposefully)").
    /// Every grey is an exact step of the xterm grey ramp (232–255), so 256 colours shows exactly these.
    enum Graphite {
        typealias RGB = NotRunningPanel.RGB
        static let bar = RGB(r: 0x26, g: 0x26, b: 0x26)        // the info row's background (and its last column, by ESC[K)
        static let line = RGB(r: 0x44, g: 0x44, b: 0x44)       // the border line ─
        static let mark = RGB(r: 0x6C, g: 0x6C, b: 0x6C)       // "Dozable"
        static let who = RGB(r: 0xD0, g: 0xD0, b: 0xD0)        // the session's name
        static let place = RGB(r: 0x8A, g: 0x8A, b: 0x8A)      // where it runs (@mac, a sandbox)
        static let dot = RGB(r: 0x58, g: 0x58, b: 0x58)        // the · between them
        static let mode = RGB(r: 0xA8, g: 0xA8, b: 0xA8)       // ● control, ◌ watching — read-only, ■ ended — exit 0
        static let key = RGB(r: 0xBC, g: 0xBC, b: 0xBC)        // the key (Ctrl-]); the mouse's ◉
        static let hint = RGB(r: 0x80, g: 0x80, b: 0x80)       // the hint's words (menu, c control)
        static let mouseOff = RGB(r: 0x58, g: 0x58, b: 0x58)   // the mouse's ○
        /// The colours that mean something: a key ignored while watching and a bigger session (amber), the border segment
        /// above that warning (a dark amber), a crash (red).
        static let warning = NotRunningPanel.warning           // #D98E1A
        static let warningLine = RGB(r: 0x82, g: 0x55, b: 0x10)
        static let crash = NotRunningPanel.error               // #E03E5E
        /// 859: "◇ your turn" — a muted green, soft beside the amber of waiting.
        static let turn = RGB(r: 0x8D, g: 0xBA, b: 0x86)
        /// 859: "⠋ working" — a calm muted blue, never amber.
        static let working = RGB(r: 0x7E, g: 0xA7, b: 0xE8)
    }

    /// What each character of the neutral info row is.
    enum NeutralKind: Equatable, Sendable {
        case fill, gap, mark, who, dot, place, mode, ended, crash, flash, note, key, hint, mouseOn, mouseOff, cut, cutWarn
        /// 859: the attention piece (waiting on you, your turn, stopped with an error) and "+N waiting".
        case waiting, turn, stopped, others
        /// 859: "⠋ working" — the spinner and its word.
        case spinning
        /// 855: the session's folder after the place.
        case folder
        /// 942: the update mark `↻`, just before the mouse mark.
        case update
        /// The warning's own cells: the border segment above them lights up.
        var warns: Bool { self == .flash || self == .note || self == .cutWarn }
    }

    /// The neutral info row's characters, `cols − 1` wide, right-aligned: the same words as every theme, dropped in the same
    /// order as the row narrows ("Dozable" first, then the key hint, then the mouse mark; then the end is cut with "…").
    /// Watching a bigger session, the size comes first. Ended or crashed: that in place of the mode, no hint, no mark.
    static func neutralCells(session: String, place: String, mode: Mode, cols: Int, key: String?, oversize: String? = nil,
                             flash: String? = nil, mouse: MouseState? = nil, ended: Ended? = nil,
                             folder: String? = nil) -> [(Character, NeutralKind)] {
        neutralCells(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, key: key, oversize: oversize, flash: flash,
                     mouse: mouse, ended: ended)
    }
    /// 859: the cells for `FrameWords` — the attention piece after the place and "+N waiting" after it ("Dozable" goes first,
    /// then "+N waiting", then the key hint, then the mouse mark; the attention word only with the cut).
    static func neutralCells(_ fw: FrameWords, mode: Mode, cols: Int, key: String?, oversize: String? = nil,
                             flash: String? = nil, mouse: MouseState? = nil, ended: Ended? = nil) -> [(Character, NeutralKind)] {
        let session = fw.session, place = fw.place, folder = fw.folder
        typealias T = (text: String, kind: NeutralKind)
        let width = max(1, cols - 1)
        let modeT: T = ended.map { ($0.words, $0.crashed ? .crash : .ended) } ?? (flash.map { ($0, .flash) } ?? (modeWords(mode), .mode))
        let note = ended == nil && mode == .watch ? oversize : nil
        let hintText = ended == nil ? hint(mode, key: key) : nil
        let sep: [T] = [("  ", .gap)]
        let who: [T] = [(session, .who), (" · ", .dot), (place, .place)]
        let att: [T] = ended == nil ? (fw.attention.map { a in
            sep + [(fw.words(a), a == .waiting ? .waiting : a == .error ? .stopped : a == .working ? .spinning : .turn)] } ?? []) : []
        let others: [T] = ended == nil && fw.others > 0 ? sep + [(FrameWords.othersWords(fw.others), .others)] : []
        var plainLefts: [[T]] = [[("Dozable", .mark)] + sep + who + att + others + sep + [modeT], who + att + others + sep + [modeT]]
        if fw.attention == .working {
            // 859: working is the least urgent: it goes before "+N waiting".
            plainLefts.append(who + others + sep + [modeT])
            if !others.isEmpty { plainLefts.append(who + sep + [modeT]) }
        } else if !others.isEmpty { plainLefts.append(who + att + sep + [modeT]) }
        // 855: the folder after the place, in its shorter forms, first to go.
        plainLefts = folderForms(folder).map { f in [("Dozable", .mark)] + sep + who + [(" · ", .dot), (f, .folder)] + att + others + sep + [modeT] } + plainLefts
        // 872: the other session that waits, by name, while there is room.
        if !others.isEmpty {
            plainLefts = expandOthers(plainLefts, forms: fw.othersForms, isOthers: { $0.kind == .others }, with: { ($1, $0.kind) })
        }
        let lefts: [[T]] = note.map { n in [[(n, .note)] + sep + [modeT] + sep + who + att, [(n, .note)] + sep + [modeT]] } ?? plainLefts
        // 942: the update mark just before the mouse mark (alone with the mouse setting off) — one group, cut together.
        let indicator: [T] = ended == nil ? (fw.behind ? [(" ", .gap), (updateGlyph, .update)] : [])
            + (mouse.map { [(" ", .gap), $0 == .on ? (mouseOnGlyph, .mouseOn) : (mouseOffGlyph, .mouseOff)] } ?? []) : []
        let keyParts: [T] = hintText.flatMap { h in key.map { k in [(k, .key), (String(h.dropFirst(k.count)), .hint)] } } ?? []
        func w(_ ts: [T]) -> Int { ts.reduce(0) { $0 + $1.text.count } }
        func build(_ left: [T], hint h: Bool, indicator ind: Bool) -> [T]? {
            let right = left + (h && !keyParts.isEmpty ? sep + keyParts : []) + (ind ? indicator : []) + [(" ", .gap)]
            let gap = width - w(right)
            return gap < 1 ? nil : [(String(repeating: " ", count: gap), .fill)] + right
        }
        var toks: [T]?
        outer: for ind in indicator.isEmpty ? [false] : [true, false] {
            for left in lefts { if let r = build(left, hint: true, indicator: ind) { toks = r; break outer } }
            if let last = lefts.last, let r = build(last, hint: false, indicator: ind) { toks = r; break }
        }
        if toks == nil {
            let plain = " " + (lefts.last?.map(\.text).joined() ?? "")
            let cut = plain.count > width ? String(plain.prefix(max(0, width - 1))) + "…" : plain
            toks = [(cut, note != nil || (flash != nil && ended == nil) ? .cutWarn : ended?.crashed == true ? .crash : .cut)]
        }
        return (toks ?? []).flatMap { t in t.text.map { ($0, t.kind) } }
    }

    /// One neutral character's look: its colour, bold, and its SGR with 16 colours (no bar there: the quiet parts bright
    /// black, the warning yellow, the crash red, the rest the terminal's own colour).
    static func neutralStyle(_ k: NeutralKind, lit: Bool = true) -> (fg: NotRunningPanel.RGB?, bold: Bool, basic: String) {
        typealias G = Graphite
        switch k {
        case .fill, .gap: return (nil, false, "")
        case .mark: return (G.mark, false, "90")
        case .who: return (G.who, false, "")
        // 859: the waiting word — lit (the blink's on step, then steady): amber, bold; its off step the bar's plain words.
        case .waiting: return lit ? (G.warning, true, "1;33") : (G.mode, false, "")
        case .turn: return (G.turn, false, "32")
        case .stopped: return (G.crash, false, "31")
        case .others: return (G.warning, false, "33")
        case .spinning: return (G.working, false, "34")
        case .dot: return (G.dot, false, "90")
        case .place, .folder: return (G.place, false, "90")
        case .mode, .ended, .cut: return (G.mode, false, "")
        case .crash: return (G.crash, true, "1;31")
        case .flash, .cutWarn: return (G.warning, true, "1;33")
        case .note: return (G.warning, false, "33")
        case .key: return (G.key, false, "1")
        case .hint: return (G.hint, false, "90")
        case .mouseOn: return (G.key, true, "1")
        case .mouseOff: return (G.mouseOff, false, "90")
        case .update: return (G.warning, true, "1;33")
        }
    }

    /// The neutral info row painted: on the `#262626` bar (to the last column with `fill`, by ESC[K under the bar's colour);
    /// with 16 colours no bar. Reset at the end.
    static func neutralInfo(_ cells: [(Character, NeutralKind)], _ d: NotRunningPanel.Depth, fill: Bool = true, lit: Bool = true) -> String {
        typealias P = NotRunningPanel
        guard d != .none else { return String(cells.map(\.0)) }
        var out = "\u{1B}[0m"
        var last: NeutralKind?
        for (ch, k) in cells {
            let s = neutralStyle(k, lit: lit)
            let prev = last.map { neutralStyle($0, lit: lit) }
            if last == nil || prev!.fg != s.fg || prev!.bold != s.bold || prev!.basic != s.basic {
                if d == .basic {
                    out += "\u{1B}[0m" + (s.basic.isEmpty ? "" : "\u{1B}[\(s.basic)m")
                } else {
                    out += "\u{1B}[0m" + (s.bold ? "\u{1B}[1m" : "") + P.bg(Graphite.bar, d) + (s.fg.map { P.fg($0, d) } ?? "")
                }
                last = k
            }
            out.append(ch)
        }
        if fill, d != .basic { out += "\u{1B}[0m" + P.bg(Graphite.bar, d) + "\u{1B}[K" }
        return out + "\u{1B}[0m"
    }

    /// The border line above the info row: `cols − 1` of `─` in `#444444`, the segment above a warning in the dark amber
    /// (16 colours: bright black, the segment yellow).
    static func neutralBorder(_ cells: [(Character, NeutralKind)], cols: Int, _ d: NotRunningPanel.Depth) -> String {
        typealias P = NotRunningPanel
        let width = max(1, cols - 1)
        guard d != .none else { return String(repeating: "─", count: width) }
        var out = "\u{1B}[0m"
        var lastWarn: Bool?
        for i in 0..<width {
            let warn = i < cells.count && cells[i].1.warns
            if warn != lastWarn {
                out += d == .basic ? (warn ? "\u{1B}[33m" : "\u{1B}[90m") : P.fg(warn ? Graphite.warningLine : Graphite.line, d)
                lastWarn = warn
            }
            out += "─"
        }
        return out + "\u{1B}[0m"
    }

    /// 840, 843: the frame's rows for a `rows`-high terminal, top to bottom — as many as `reserved` says: the theme's border
    /// row and its info row from `twoLineRows` (with `border` on), else the info row alone; none under `minimumRows`.
    static func lines(session: String, place: String, mode: Mode, cols: Int, rows: Int, depth: NotRunningPanel.Depth, key: String?,
                      oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                      ended: Ended? = nil, border: Bool = true, folder: String? = nil) -> [String] {
        lines(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, rows: rows, depth: depth, key: key, oversize: oversize,
              flash: flash, theme: theme, mouse: mouse, ended: ended, border: border)
    }
    static func lines(_ fw: FrameWords, mode: Mode, cols: Int, rows: Int, depth: NotRunningPanel.Depth, key: String?,
                      oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                      ended: Ended? = nil, border: Bool = true) -> [String] {
        let n = reserved(theme: theme, depth: depth, rows: rows, border: border)
        guard n > 0 else { return [] }
        let info = line(fw, mode: mode, cols: cols, depth: depth, key: key, oversize: oversize, flash: flash,
                        theme: theme, mouse: mouse, ended: ended)
        guard n == 2 else { return [info] }
        return [borderLine(fw, mode: mode, cols: cols, depth: depth, key: key, oversize: oversize,
                           flash: flash, theme: theme, mouse: mouse, ended: ended)]
            + [info]
    }

    /// 843: the border row above a theme's info row, in the theme's own colours and kept quiet: `─` the width of the row
    /// (`cols − 1`). neutral: `#444444` (840). plain, badges, rule: the panel's frame blue, darkened. inverse, gradient,
    /// segments: the bar's own colour (gradient: its shading, column by column; segments: its deep blue), amber while
    /// watching like the bar. The segment above a warning — a watcher's ignored key, a bigger session — lights up as in
    /// neutral. 16 colours: blue (bright black for neutral, yellow for an amber bar), the warning's segment yellow.
    static func borderLine(session: String, place: String, mode: Mode, cols: Int, depth d: NotRunningPanel.Depth, key: String?,
                           oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                           ended: Ended? = nil, folder: String? = nil) -> String {
        borderLine(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, depth: d, key: key, oversize: oversize,
                   flash: flash, theme: theme, mouse: mouse, ended: ended)
    }
    static func borderLine(_ fw: FrameWords, mode: Mode, cols: Int, depth d: NotRunningPanel.Depth, key: String?,
                           oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                           ended: Ended? = nil) -> String {
        typealias P = NotRunningPanel
        let width = max(1, cols - 1)
        guard d != .none else { return String(repeating: "─", count: width) }
        if theme == .neutral {
            let cells = neutralCells(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash,
                                     mouse: mouse, ended: ended)
            return neutralBorder(cells, cols: cols, d)
        }
        // Which columns are the warning: the same layout every theme paints (`tokens`).
        let toks = tokens(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash,
                          rule: theme == .rule, mouse: mouse, ended: ended)
        let warning = ended == nil && (flash != nil || (mode == .watch && oversize != nil))
        var warn: [Bool] = []
        for t in toks {
            let w = ended == nil && (t.kind == .note || (t.kind == .mode && flash != nil) || (t.kind == .cut && warning))
            warn += Array(repeating: w, count: t.text.count)
        }
        let amber = ended == nil && (mode == .watch || flash != nil)
        let bar = theme == .inverse || theme == .gradient || theme == .segments
        let quietBlue = P.RGB.mix(P.frame, .black, 0.4)
        let n = max(1, width - 1)
        func colour(_ i: Int) -> P.RGB {
            switch theme {
            case .inverse: return amber ? P.RGB.amberDark : P.strong
            case .gradient: return amber ? P.RGB.mix(P.RGB.amberDark, P.RGB.amberLight, Double(i) / Double(n))
                                         : P.RGB.mix(P.deep, P.bright, Double(i) / Double(n))
            case .segments: return amber ? P.RGB.amberDark : P.deep
            default: return quietBlue
            }
        }
        var out = "\u{1B}[0m"
        var last: String?
        for i in 0..<width {
            let w = i < warn.count && warn[i]
            let sgr: String
            if d == .basic {
                sgr = w ? (bar && amber ? "\u{1B}[1;33m" : "\u{1B}[33m") : (bar && amber ? "\u{1B}[33m" : "\u{1B}[34m")
            } else {
                sgr = P.fg(w ? (bar ? P.warning : Graphite.warningLine) : colour(i), d)
            }
            if sgr != last { out += (last == nil ? "" : "\u{1B}[0m") + sgr; last = sgr }
            out += "─"
        }
        return out + "\u{1B}[0m"
    }

    /// 840: the chooser's three colour chips for a theme — in control, watching, a key ignored — each two cells: its bar or
    /// block (for a theme without one, the colour of its mode words) and its accent.
    static func chips(_ t: Theme) -> [(NotRunningPanel.RGB, NotRunningPanel.RGB)] {
        typealias P = NotRunningPanel
        typealias G = Graphite
        let amberDark = P.RGB.amberDark, amberLight = P.RGB.amberLight
        switch t {
        case .neutral: return [(G.line, G.bar), (G.line, G.bar), (G.bar, G.warning)]
        case .plain, .badges: return [(P.strong, P.success), (P.strong, P.warning), (P.strong, P.warning)]
        case .inverse: return [(P.strong, P.strong), (P.warning, P.warning), (P.warning, P.warning)]
        case .gradient: return [(P.deep, P.bright), (amberDark, amberLight), (amberDark, amberLight)]
        case .segments: return [(P.deep, P.success), (P.deep, P.warning), (P.strong, P.warning)]
        case .rule: return [(P.frame, P.success), (P.frame, P.warning), (P.frame, P.warning)]
        }
    }
    /// The words under the chips.
    static let chipsLegend = "chips: in control · watching · a key ignored"
}

// MARK: 855 — the session's folder in the row, and what a click on the row hits

extension TerminalFrame {
    /// The folder's forms, longest first: as given (with `~`), then from the left "…/parent/last", then "…/last" — each only
    /// when it is shorter than the one before. None without a folder.
    static func folderForms(_ folder: String?) -> [String] {
        guard let folder, !folder.isEmpty else { return [] }
        var out = [folder]
        let parts = folder.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for k in [2, 1] where parts.count > k {
            let f = "…/" + parts.suffix(k).joined(separator: "/")
            if f.count < (out.last?.count ?? Int.max) { out.append(f) }
        }
        return out
    }

    /// What a click on the info row can hit: the session's name, its folder or (942) the update mark (else nil — the rest of
    /// the row).
    enum Target: Equatable, Sendable { case name, folder, update }

    /// What the 1-based column `col` of the INFO row (the terminal's last) holds, drawn with these words — the same layout
    /// `line` draws: the neutral theme's cells, every other theme's tokens (the session's name is the start of its who piece).
    /// Colour off draws every theme plain.
    static func hit(session: String, place: String, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                    oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                    ended: Ended? = nil, folder: String? = nil, col: Int) -> Target? {
        hit(FrameWords(session: session, place: place, folder: folder), mode: mode, cols: cols, depth: depth, key: key, oversize: oversize,
            flash: flash, theme: theme, mouse: mouse, ended: ended, col: col)
    }
    /// 859: the hit test on the words as drawn (the attention piece and "+N waiting" move the folder's columns).
    static func hit(_ fw: FrameWords, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                    oversize: String? = nil, flash: String? = nil, theme: Theme = .plain, mouse: MouseState? = nil,
                    ended: Ended? = nil, col: Int) -> Target? {
        let session = fw.session
        let i = col - 1
        guard i >= 0 else { return nil }
        let t = depth == .none ? .plain : theme
        if t == .neutral {
            let cells = neutralCells(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash, mouse: mouse, ended: ended)
            guard i < cells.count else { return nil }
            switch cells[i].1 {
            case .who: return .name
            case .folder: return .folder
            case .update: return .update
            default: return nil
            }
        }
        let toks = tokens(fw, mode: mode, cols: cols, key: key, oversize: oversize, flash: flash, rule: t == .rule, mouse: mouse, ended: ended)
        var at = 0
        for x in toks {
            let n = x.text.count
            if i < at + n {
                switch x.kind {
                case .who: return i - at < session.count ? .name : nil
                case .folder: return .folder
                case .update: return .update
                default: return nil
                }
            }
            at += n
        }
        return nil
    }
}

// MARK: 850 — a notice as a toast on the frame (a copy to the Mac clipboard, a file opened on the Mac, …)

extension TerminalFrame {
    /// How long a toast stays once it is in, and its slide in from the right edge (frames × interval).
    static let toastSeconds: TimeInterval = 3
    static let toastFrames = 6
    static let toastFrameInterval: TimeInterval = 0.03
    /// The toast's colour (owner: "orange would be a better contrasting colour for the blues / purples we have"): an
    /// orange apart from the warning's amber, every theme alike; its words white and bold.
    static let toastOrange = NotRunningPanel.RGB(r: 0xF0, g: 0x76, b: 0x1C)

    /// The toast's columns in a `cols`-wide row: the block " TEXT " at the right end — while it slides in (`shown` of its
    /// characters, from its left), only that much of it, still against the right end. Cut with "…" when the row is narrow.
    static func toastSpan(_ text: String, cols: Int, shown: Int? = nil) -> (start: Int, text: String) {
        let width = max(1, cols - 1)
        var block = " " + text + " "
        if block.count > width { block = String(block.prefix(max(1, width - 2))) + "… " }
        let k = min(block.count, max(0, shown ?? block.count))
        return (width - k, String(block.prefix(k)))
    }

    /// The toast drawn ON TOP of a frame row already drawn (no "doz:" — the frame says whose it is): the cursor to its
    /// column (CHA), the block in orange to the terminal's edge, the colours reset. Whatever the row says to its left stays.
    static func toastOverlay(_ text: String, cols: Int, depth d: NotRunningPanel.Depth, shown: Int? = nil) -> String {
        typealias P = NotRunningPanel
        let span = toastSpan(text, cols: cols, shown: shown)
        guard !span.text.isEmpty else { return "" }
        let at = "\u{1B}[\(span.start + 1)G"
        switch d {
        case .none: return at + span.text
        // To the terminal's edge in its colour (`ESC[K` under it): the frame then erases nothing after it.
        case .basic: return "\u{1B}[0m" + at + "\u{1B}[1;30;43m" + span.text + "\u{1B}[K\u{1B}[0m"
        default: return "\u{1B}[0m" + at + "\u{1B}[1m" + P.bg(toastOrange, d) + P.fg(.white, d) + span.text + "\u{1B}[K\u{1B}[0m"
        }
    }

    /// The border row's segment above the toast, on top of the border already drawn: `─` in orange.
    static func toastBorderOverlay(_ text: String, cols: Int, depth d: NotRunningPanel.Depth, shown: Int? = nil) -> String {
        let span = toastSpan(text, cols: cols, shown: shown)
        guard d != .none, !span.text.isEmpty else { return "" }
        let colour = d == .basic ? "\u{1B}[33m" : NotRunningPanel.fg(toastOrange, d)
        return "\u{1B}[0m\u{1B}[\(span.start + 1)G" + colour + String(repeating: "─", count: span.text.count) + "\u{1B}[0m"
    }

    /// The frame's rows (`lines`, top to bottom) with the toast on top: on the info row, and its segment of the border row
    /// when there is one.
    static func withToast(_ lines: [String], _ text: String, cols: Int, depth: NotRunningPanel.Depth, shown: Int? = nil) -> [String] {
        guard let info = lines.last else { return lines }
        var out = lines
        out[out.count - 1] = info + toastOverlay(text, cols: cols, depth: depth, shown: shown)
        if out.count == 2 { out[0] += toastBorderOverlay(text, cols: cols, depth: depth, shown: shown) }
        return out
    }
}

/// 843: a SIGWINCH is acted on only when the terminal's size changed since the last one acted on (a terminal may signal on a
/// focus or layout change with the same size; each redraw then flickered). Pure (`TerminalFrameTests`).
struct WinchSizes: Sendable {
    private var last: TermSize?
    init(_ start: TermSize? = nil) { last = start }
    /// True (and remembered) when `size` differs from the last one acted on.
    mutating func changed(_ size: TermSize) -> Bool {
        defer { last = size }
        return size != last
    }
}

// MARK: 859 — what the agent needs from you, in the row

/// 859: the words of the frame's row, as one value (so a feature adds a field, not a parameter to every function): the
/// session, where it runs, its attention, how many OTHER sessions wait on you, and whether the waiting word is lit (the blink —
/// style only). The plan's seam with the folder (855): it is a field here when that lands.
struct FrameWords: Equatable, Sendable {
    var session: String
    var place: String
    /// 855: the session's folder (shown with `~`), after the place; the first piece to go.
    var folder: String? = nil
    var attention: FrameAttention? = nil
    var others: Int = 0
    /// The waiting word lit (true: steady, and every static sample); false: the blink's off step.
    var lit: Bool = true
    /// 942: this session's holder, or this attach, is older than the running doz — the frame's `↻` (never when ended).
    var behind: Bool = false
    /// 859: the working spinner's glyph now ("⠋" still, as a sample shows it; "⠿" with reduced motion); nil: the word alone
    /// (colour off).
    var spinner: Character? = "⠋"

    /// The attention piece's words: the working spinner's glyph as set (or none).
    func words(_ a: FrameAttention) -> String {
        guard a == .working else { return a.words }
        return spinner.map { String($0) + " working" } ?? "working"
    }

    /// 872: "PLACE/SESSION" of the other session that has waited longest (the daemon's `firstOther`); nil: not known.
    var firstOther: String? = nil

    /// "+2 waiting".
    static func othersWords(_ n: Int) -> String { "+\(n) waiting" }

    /// 872: the others piece's forms, longest first — the first that fits is drawn. With a name: "NAME waiting" (one) or
    /// "+N waiting: NAME" (several, NAME the longest waiting), then "+N waiting". NAME drops its place when it is this
    /// session's place. Empty: no others.
    var othersForms: [String] {
        guard others > 0 else { return [] }
        let short = Self.othersWords(others)
        guard let first = firstOther, !first.isEmpty else { return [short] }
        let prefix = place + "/"
        let name = first.hasPrefix(prefix) ? String(first.dropFirst(prefix.count)) : first
        guard !name.isEmpty else { return [short] }
        return [others == 1 ? "\(name) waiting" : "\(short): \(name)", short]
    }
}

extension TerminalFrame {
    /// 872: the left forms with the others piece in each of its forms: every form that carries the others piece, first with
    /// its longer words (in order), then `lefts` as built with the short words — so the name goes before anything else does.
    /// `isOthers` finds the piece in a form; `with` makes it with given words.
    static func expandOthers<T>(_ lefts: [[T]], forms: [String], isOthers: (T) -> Bool, with: (T, String) -> T) -> [[T]] {
        guard forms.count > 1 else { return lefts }
        let longer = forms.dropLast().flatMap { words in
            lefts.filter { $0.contains(where: isOthers) }.map { form in form.map { isOthers($0) ? with($0, words) : $0 } }
        }
        return longer + lefts
    }
}

/// 859: what the frame says about the agent — words first (colour never carries it alone): waiting on you (amber, bold; the
/// waiting word flashes, then stays lit), your turn (a muted green), stopped with an error (red, no blink). Working and idle say nothing.
enum FrameAttention: Equatable, Sendable {
    case waiting, yourTurn, error
    /// 859 (owner: "can we also display the 'working' state? use the unicode that looks like a grid of dots animating in a
    /// circle"): "⠋ working", the braille spinner in a calm colour; the least urgent piece.
    case working

    /// The words with a still spinner (a sample, the panel); `FrameWords.words` gives the live frame.
    var words: String {
        switch self {
        case .waiting: return "◆ waiting on you"
        case .yourTurn: return "◇ your turn"
        case .error: return "◇ stopped with an error"
        case .working: return String(Spinner.frames[0]) + " working"
        }
    }

    /// From the daemon's value (nil: idle, or nothing reported — the row says nothing).
    init?(_ a: SessionAttention?) {
        switch a?.state {
        case .waiting?: self = .waiting
        case .yourTurn?: self = a?.error == true ? .error : .yourTurn
        case .working?: self = .working
        default: return nil
        }
    }
}

/// 859: the working spinner — the braille frames, one step every `step` (4 a second), a still glyph with `ui.motion reduced`.
enum Spinner {
    static let frames: [Character] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    static let still: Character = "⠿"
    static let step: TimeInterval = 0.25
    /// The glyph of frame `i` (wrapping).
    static func frame(_ i: Int) -> Character { frames[((i % frames.count) + frames.count) % frames.count] }
}

/// 859: the flash of the waiting word ("◆ waiting on you") while it waits — pure (`TerminalFrameTests`): lit and unlit every `step` for
/// `seconds` from when it began waiting, then lit and steady. A late attach (past the window) sees it lit at once, and so
/// does `ui.motion reduced`.
enum AttentionBlink {
    static let step: TimeInterval = 0.5
    static let seconds: TimeInterval = 10

    /// Whether the waiting word is lit at `now` for a wait that began at `since`.
    static func lit(since: Date, now: Date, reduced: Bool, seconds: TimeInterval = seconds) -> Bool {
        let t = now.timeIntervalSince(since)
        if reduced || t >= seconds || t < 0 { return true }
        return Int((t / step).rounded(.down)) % 2 == 0
    }

    /// When the look next changes (nil: it is steady now).
    static func nextStep(since: Date, now: Date, reduced: Bool, seconds: TimeInterval = seconds) -> Date? {
        let t = now.timeIntervalSince(since)
        if reduced || t >= seconds || t < 0 { return nil }
        let next = (Double(Int((t / step).rounded(.down))) + 1) * step
        return since.addingTimeInterval(min(next, seconds))
    }
}

/// 859: what reaches the terminal app itself when the attached session starts waiting on you — once per entry, words
/// only (never the agent's message): the title's prefix (on by default, only while doz sets the title), one bell (off by
/// default), one OSC 9 notification and on iTerm2 a request for attention (off by default). Pure (`AttentionSignalsTests`).
struct AttentionSignals: Equatable, Sendable {
    var title = true
    var bell = false
    var notify = false
    /// 872: the frame shows other sessions that wait on you (`ui.attention_others`).
    var others = true

    static let titlePrefix = "● waiting · "

    init(title: Bool = true, bell: Bool = false, notify: Bool = false, others: Bool = true) {
        self.title = title
        self.bell = bell
        self.notify = notify
        self.others = others
    }

    /// From the settings (`ui.attention_title`, `ui.attention_bell`, `ui.attention_notify`, `ui.attention_others`).
    init(settings: DozableSettings) {
        title = settings.string(SettingKey.attentionTitle) != "off"
        bell = settings.string(SettingKey.attentionBell) == "on"
        notify = settings.string(SettingKey.attentionNotify) == "on"
        others = settings.string(SettingKey.attentionOthers) != "off"
    }

    /// "claude on @mac is waiting on you".
    static func sentence(session: String, place: String) -> String { "\(session) on \(place) is waiting on you" }

    /// The bytes for entering waiting (`was` → `now`): nothing unless the session just started waiting. `termProgram`:
    /// `TERM_PROGRAM` (iTerm2 also gets OSC 1337 RequestAttention).
    func entering(was: FrameAttention?, now: FrameAttention?, session: String, place: String, termProgram: String?) -> String {
        guard now == .waiting, was != .waiting else { return "" }
        var out = ""
        if bell { out += "\u{07}" }
        if notify {
            let text = Self.clean(Self.sentence(session: session, place: place))
            out += "\u{1B}]9;\(text)\u{07}"
            if termProgram == "iTerm.app" { out += "\u{1B}]1337;RequestAttention=yes\u{07}" }
        }
        return out
    }

    /// The title with the prefix while waiting (and the setting on).
    func title(_ base: String, attention: FrameAttention?) -> String {
        title && attention == .waiting ? Self.titlePrefix + base : base
    }

    /// No control character and no `;` reaches an OSC (a session's name is already a plain word; this is the belt).
    static func clean(_ s: String) -> String {
        String(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value) }.map(Character.init))
    }
}

extension Spinner {
    /// 859: where the spinner's glyph is in a painted info row, and that one cell as it is painted (the row's SGR in force
    /// there — every escape since the last reset — and the glyph): what `TerminalFrameFilter.patch` redraws. nil: the row
    /// has no spinner (dropped, or not working).
    static func cell(in line: String) -> (col: Int, cell: [UInt8])? {
        let glyphs = Set(frames + [still])
        var col = 0
        var style = ""
        var esc = ""
        var inEsc = false
        for ch in line {
            if inEsc {
                esc.append(ch)
                if let a = ch.asciiValue, (0x40...0x7E).contains(a), esc.count > 2 {
                    inEsc = false
                    if esc == "\u{1B}[0m" { style = esc } else if esc.hasSuffix("m") { style += esc }
                    esc = ""
                }
                continue
            }
            if ch == "\u{1B}" { inEsc = true; esc = "\u{1B}"; continue }
            col += 1
            if glyphs.contains(ch) { return (col, Array((style + String(ch)).utf8)) }
        }
        return nil
    }
}

/// 942: an attach older than the daemon it talks to — `doz attach` keeps the build it started with until it attaches again
/// (a Deckosaurus tab, a terminal left open across an upgrade). Pure (`AttachBehindTests`).
enum AttachBehind {
    /// The daemon's version when it is strictly newer than this attach's (`this`); nil otherwise — an OLDER daemon is
    /// `noteHostBuild`'s to say, and two equal or unparseable versions say nothing.
    static func decide(this: String, daemon: String?) -> String? {
        guard let daemon, SemVer.compare(daemon, this) == .orderedDescending else { return nil }
        return daemon
    }

    /// The frame-off notice (once per change): what is behind and what to do. nil: nothing is.
    static func notice(session: String, holder: MacHolderRow?, attachBehind: String?, this: String) -> String? {
        if let h = holder, h.behind {
            return "↻ \(session) runs \(MacHolderAge.runsWords(h)) — Ctrl-] r restarts it on \(h.current)"
        }
        if let d = attachBehind {
            return "↻ this terminal runs doz \(this); doz \(d) runs now — detach and attach again"
        }
        return nil
    }
}
