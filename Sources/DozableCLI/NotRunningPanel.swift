import Foundation
import DozableHost
import DozableKit

/// 818: the not-running panel `doz attach` draws over the bottom rows of the last screen while a session on this Mac has
/// no program running — its rows, pure (`NotRunningTests`); `AttachClient` places them and redraws them (each second
/// for a countdown, and on a resize).
enum NotRunningPanel {
    /// The rows, each at most `cols - 1` characters wide (with their SGR): a rule with the title, the state's lines, a
    /// blank, the keys, the note (an action under way or refused) when there is one, and a closing rule.
    static func rows(_ n: NotRunning, note: String?, cols: Int, now: Date = Date()) -> [String] {
        let width = max(20, cols - 1)
        let w = n.words(now: now)
        func fit(_ s: String) -> String { s.count > width ? String(s.prefix(width - 1)) + "…" : s }
        let head = " ─ \(w.title) "
        var out = ["\u{1B}[1m" + fit(head + String(repeating: "─", count: max(0, width - head.count))) + "\u{1B}[0m"]
        for l in w.lines { out.append(fit("   " + l)) }
        out.append("")
        out.append(fit("   " + w.keys))
        if let note, !note.isEmpty { out.append("\u{1B}[2m" + fit("   " + note) + "\u{1B}[0m") }
        out.append("\u{1B}[1m" + fit(" " + String(repeating: "─", count: max(0, width - 1))) + "\u{1B}[0m")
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
