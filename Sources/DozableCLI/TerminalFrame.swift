import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 823: the terminal frame's row (`ui.terminal_frame`, `doz attach --frame`) — what it says, pure (`TerminalFrameTests`).
/// The look is the not-running panel's (owner: "use the same style we did for the detached tui"): its palette, its
/// depth, its hatch. `TerminalFrameFilter` (DozableTUI) keeps the program out of the row; `AttachClient` draws it.
private extension NotRunningPanel.RGB {
    static let white = NotRunningPanel.RGB(r: 0xFF, g: 0xFF, b: 0xFF)
    static let amberHatch = NotRunningPanel.RGB(r: 0xA8, g: 0x6A, b: 0x0E)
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

    /// The row, at most `cols − 1` columns (the last column is never written: no wrap). In control: " Dozable  SESSION ·
    /// PLACE  ● control ╱╱╱  Ctrl-] menu ". Watching a session bigger than this terminal, the size comes FIRST, so a
    /// narrow terminal still says it: " 100×30 session > 60×20 terminal · ◌ watching — read-only
    /// · SESSION · PLACE ╱╱  Ctrl-] c control ". The fullest form that fits: the hatch goes first, then "Dozable" and the session, then
    /// the key hint, then the end is cut with "…". `depth` `.none`: the same words, no escape. `flash`: a short message
    /// in place of the mode (a watcher's key — "read-only"), in the warning colour.
    static func line(session: String, place: String, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                     oversize: String? = nil, flash: String? = nil, inverse: Bool = false) -> String {
        typealias P = NotRunningPanel
        // `ui.terminal_frame_style inverse`: the same words on a solid bar the width of the row — Dozable's blue in
        // control, the warning's amber while watching (or a watcher's flash) — white text, the hatch darker. Colour off:
        // the plain row (no escape at all).
        if inverse, depth != .none {
            let plain = line(session: session, place: place, mode: mode, cols: cols, depth: .none, key: key,
                             oversize: oversize, flash: flash)
            let width = max(1, cols - 1)
            let padded = plain + String(repeating: " ", count: max(0, width - plain.count))
            let amber = mode == .watch || flash != nil
            let base = P.bg(amber ? P.warning : P.strong, depth)
            let white = depth == .basic ? "\u{1B}[97m" : P.fg(NotRunningPanel.RGB.white, depth)
            let hatch = depth == .basic ? "\u{1B}[37m" : P.fg(amber ? NotRunningPanel.RGB.amberHatch : P.deep, depth)
            var out = "\u{1B}[0m" + base + white
            var inHatch = false
            for ch in padded {
                let h = ch == "╱"
                if h != inHatch { out += h ? hatch : white; inHatch = h }
                out.append(ch)
            }
            // "Dozable" bold, as in the plain row.
            if let r = out.range(of: " Dozable ") { out.replaceSubrange(r, with: " \u{1B}[1mDozable\u{1B}[22m ") }
            return out + "\u{1B}[0m"
        }
        let width = max(1, cols - 1)
        let modeColour = mode == .control ? P.success : P.warning
        // The left's pieces in order, each plain + painted.
        typealias Piece = (plain: String, painted: String)
        let mark: Piece = ("Dozable", P.paint(P.strong, "Dozable", depth, bold: true))
        let who: Piece = ("\(session) · \(place)", "\(session) · \(place)")
        let modeText = flash ?? modeWords(mode)
        let modePiece: Piece = (modeText, P.paint(flash != nil ? P.warning : modeColour, modeText, depth, bold: true))
        let note: Piece? = mode == .watch ? oversize.map { ($0, P.paint(P.warning, $0, depth)) } : nil
        let hintText = hint(mode, key: key)
        func join(_ ps: [Piece], _ sep: String) -> Piece {
            (ps.map(\.plain).joined(separator: sep), ps.map(\.painted).joined(separator: sep))
        }
        var lefts: [Piece] = []
        if let note {
            lefts = [join([note, modePiece, who], " · "), join([note, modePiece], " · ")]
        } else {
            lefts = [join([mark, who, modePiece], "  "), join([who, modePiece], "  ")]
        }
        func build(_ left: Piece, hint h: Bool, hatch: Bool) -> Piece? {
            let plainLeft = " " + left.plain
            let right = h ? hintText.map { " " + $0 + " " } ?? "" : ""
            let gap = width - plainLeft.count - right.count
            guard gap >= 1 else { return nil }
            let n = max(0, gap - 2)
            let fill = hatch && gap >= 3 ? " " + String(repeating: "╱", count: n) + " " : String(repeating: " ", count: gap)
            let paintedFill = hatch && gap >= 3 ? " " + P.paint(P.muted, String(repeating: "╱", count: n), depth) + " " : fill
            return (plainLeft + fill + right, " " + left.painted + paintedFill + (right.isEmpty ? "" : P.paint(P.muted, right, depth)))
        }
        for left in lefts {
            for (h, hatch) in [(true, true), (true, false)] {
                if let r = build(left, hint: h, hatch: hatch) { return r.painted }
            }
        }
        if let last = lefts.last, let r = build(last, hint: false, hatch: false) { return r.painted }
        // Narrow: the shortest left, cut (its first words — the size, when watching a bigger session — kept).
        let plain = " " + (lefts.last?.plain ?? "")
        let cut = plain.count > width ? String(plain.prefix(max(0, width - 1))) + "…" : plain
        return depth == .none ? cut : P.paint(note != nil || flash != nil ? P.warning : modeColour, cut, depth)
    }

    /// `ui.terminal_frame_style`: whether the row is drawn as a solid bar.
    static func inverse(setting: String?) -> Bool { setting == "inverse" }

    /// What `doz attach` says on stderr when it starts watching, and the notice line with the frame off.
    static func watchingLine(session: String, key: String?, oversize: String? = nil) -> String {
        // The size first: a narrow terminal cuts the end of the line, never the size.
        (oversize.map { $0 + " · " } ?? "") + "watching \(session) — read-only" + (key.map { " · \($0) c to take control" } ?? "")
    }
}
