import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 818: the not-running panel `doz attach` draws over the bottom rows of the last screen while a session on this Mac has
/// no program running — its rows, pure (`NotRunningTests`); `AttachClient` places them and redraws them (each second
/// for a countdown, and on a resize).
enum NotRunningPanel {
    /// The Dozable name in ASCII art (figlet's standard letters, unsmushed): drawn over the panel when the terminal has
    /// room for it (`headerMinCols` × `headerMinRows`), else the one-line title alone.
    static let art: [String] = {
        let letters: [[String]] = [
            ["     _ ", "  __| |", " / _` |", "| (_| |", " \\__,_|"],   // d
            ["       ", "  ___  ", " / _ \\ ", "| (_) |", " \\___/ "],  // o
            ["      ", " ____ ", "|_  / ", " / /  ", "/___| "],          // z
            ["       ", "  __ _ ", " / _` |", "| (_| |", " \\__,_|"],   // a
            [" _     ", "| |__  ", "| '_ \\ ", "| |_) |", "|_.__/ "],   // b
            [" _  ", "| | ", "| | ", "| | ", "|_| "],                      // l
            ["       ", "  ___  ", " / _ \\ ", "|  __/ ", " \\___| "],  // e
        ]
        return (0..<5).map { row in letters.map { $0[row] }.joined() }
    }()
    static let headerMinCols = 50
    static let headerMinRows = 20

    /// The state's tone: green while it comes back, yellow when it waits for you or ended cleanly, red for a crash or a stop.
    static func tone(_ n: NotRunning) -> Tone {
        switch n.state {
        case "restarting": .ok
        case "deciding": .accent
        case "stopped", "removed": .bad
        case "ended": (n.exitCode ?? 0) == 0 ? .warn : .bad
        default: .warn
        }
    }

    /// The rows, each at most `cols - 1` characters wide (without their SGR): the art header when `termRows` leaves room
    /// for it, a rule with the title, the state's lines, a blank, the keys, the note (an action under way or refused)
    /// when there is one, and a closing rule. `colour`: the 16 basic colours only (any palette, light or dark) — off for
    /// NO_COLOR, a dumb terminal or `--color never` (`Terminal.current.colour`).
    static func rows(_ n: NotRunning, note: String?, cols: Int, termRows: Int = 0, colour: Bool = false, now: Date = Date()) -> [String] {
        let width = max(20, cols - 1)
        let w = n.words(now: now)
        func fit(_ s: String) -> String { s.count > width ? String(s.prefix(width - 1)) + "…" : s }
        func paint(_ t: Tone, _ s: String) -> String { Style.paint(t, s, colour: colour) }
        var out: [String] = []
        if cols >= headerMinCols, termRows >= headerMinRows {
            for line in art { out.append(paint(.step, fit("  " + line))) }
        }
        let head = " ─ \(w.title) "
        let rule = String(repeating: "─", count: max(0, width - head.count))
        if !colour || head.count >= width {
            out.append(colour ? paint(.heading, fit(head + rule)) : fit(head + rule))
        } else {
            out.append(paint(.accent, " ─ ") + paint(.heading, w.title) + " " + paint(.accent, rule))
        }
        for (i, l) in w.lines.enumerated() {
            let line = fit("   " + l)
            out.append(i == 0 ? paint(tone(n), line) : line)
        }
        out.append("")
        // The keys: each one's letter stands out ("r restart now    e end").
        let keys = fit("   " + w.keys)
        out.append(colour ? keys.components(separatedBy: "    ").map { part -> String in
            guard let i = part.firstIndex(where: { $0 != " " }) else { return part }
            return String(part[..<i]) + paint(.step, String(part[i])) + String(part[part.index(after: i)...])
        }.joined(separator: "    ") : keys)
        if let note, !note.isEmpty { out.append(paint(.dim, fit("   " + note))) }
        out.append(paint(.accent, fit(" " + String(repeating: "─", count: max(0, width - 1)))))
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
