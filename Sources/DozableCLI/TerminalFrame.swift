import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 823: the terminal frame's row (`ui.terminal_frame`, `doz attach --frame`) — what it says, pure (`TerminalFrameTests`).
/// The look is the not-running panel's (owner: "use the same style we did for the detached tui"): its palette, its
/// depth, its hatch. `TerminalFrameFilter` (DozableTUI) keeps the program out of the row; `AttachClient` draws it.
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
        return "the session is \(s.cols)×\(s.rows), larger than this terminal"
    }

    /// The key hint at the right: the menu, and in watch mode how to take control. Nil with no detach key (no menu).
    static func hint(_ m: Mode, key: String?) -> String? {
        guard let key else { return nil }
        return m == .control ? "\(key) menu" : "\(key) c control"
    }

    /// The row, at most `cols − 1` columns (the last column is never written: no wrap): "Dozable" and the session and
    /// where it runs on the left, the mode, a hatch to the right edge, the key hint. As the width shrinks the hatch goes
    /// first, then the oversize note, then the hint, then the left is cut. `depth` `.none`: the same words, no escape.
    static func line(session: String, place: String, mode: Mode, cols: Int, depth: NotRunningPanel.Depth, key: String?,
                     oversize: String? = nil) -> String {
        typealias P = NotRunningPanel
        let width = max(1, cols - 1)
        let mark = "Dozable", who = "\(session) · \(place)", modeText = modeWords(mode)
        let note = oversize.map { "· " + $0 }
        let hintText = hint(mode, key: key)
        let modeColour = mode == .control ? P.success : P.warning
        func painted(note n: Bool, hint h: Bool, hatch: Bool) -> (plain: String, out: String)? {
            var plainLeft = " " + mark + "  " + who + "  " + modeText
            var left = " " + P.paint(P.strong, mark, depth, bold: true) + "  " + who + "  " + P.paint(modeColour, modeText, depth, bold: true)
            if n, let note {
                plainLeft += " " + note
                left += " " + P.paint(P.muted, note, depth)
            }
            let right = h ? hintText.map { " " + $0 + " " } ?? "" : ""
            let gap = width - plainLeft.count - right.count
            guard gap >= 1 else { return nil }
            let fill = hatch ? " " + String(repeating: "╱", count: max(0, gap - 2)) + (gap >= 2 ? " " : "") : String(repeating: " ", count: gap)
            let paintedFill = hatch ? " " + P.paint(P.muted, String(repeating: "╱", count: max(0, gap - 2)), depth) + (gap >= 2 ? " " : "") : fill
            let paintedRight = right.isEmpty ? "" : P.paint(P.muted, right, depth)
            return (plainLeft + fill + right, left + paintedFill + paintedRight)
        }
        for (n, h, hatch) in [(true, true, true), (true, true, false), (false, true, true), (false, true, false), (false, false, false)] {
            if n && note == nil { continue }
            if let r = painted(note: n, hint: h, hatch: hatch), r.plain.count <= width { return r.out }
        }
        // Narrow: the left alone, cut.
        let plain = " " + mark + "  " + who + "  " + modeText
        let cut = plain.count > width ? String(plain.prefix(max(0, width - 1))) + "…" : plain
        return depth == .none ? cut : P.paint(modeColour, cut, depth)
    }

    /// What `doz attach` says on stderr when it starts watching, and the notice line with the frame off.
    static func watchingLine(session: String, key: String?, oversize: String? = nil) -> String {
        "watching \(session) — read-only" + (key.map { "; \($0) c to take control" } ?? "") + (oversize.map { " (\($0))" } ?? "")
    }
}
