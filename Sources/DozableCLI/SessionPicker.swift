import Darwin
import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 879: the session picker — `doz attach` (or `doz a`) with no name. Every session of every place, in the Ctrl-] menu's
/// order (`MenuPanel.ordered`, 872: waiting on you, longest first; then your turn; then the rest), full screen: ↑/↓ (or
/// Ctrl-P/Ctrl-N) choose, Enter attaches through the ordinary attach (so Ctrl-] works as ever), typing filters by name,
/// Backspace edits the filter, Esc or Ctrl-C leaves. `--waiting` attaches to the first waiting row with no picker.
/// Everything here but `run` (the terminal) and `load` (the daemon) is pure (`SessionPickerTests`).
enum SessionPicker {
    typealias Seg = MenuPanel.Seg
    typealias Depth = NotRunningPanel.Depth

    /// One session the picker offers: where it runs and what the Ctrl-] menu says of it.
    struct Row: Equatable {
        /// `@mac` or a sandbox's name — what `doz attach` takes first.
        var place: String
        var entry: MenuPanel.Entry
        /// Its sandbox is paused, asleep or hibernated (the row is its saved screen): attaching wakes it.
        var saved = false

        var name: String { entry.name }
        var id: String { place + "\u{0}" + entry.name }
    }

    /// The rows from each place's sessions: none ended or gone (nothing to attach to), in the 872 order. The places in the
    /// order given — this Mac first (`load`) — so within each group this Mac's sessions come first.
    static func rows(_ places: [(place: String, sessions: [SessionRow])]) -> [Row] {
        let all = places.flatMap { p in
            p.sessions.filter { !$0.ended && $0.gone != true }.map { Row(place: p.place, entry: MenuPanel.Entry($0), saved: $0.saved == true) }
        }
        // No "here": nothing is attached yet.
        return MenuPanel.ordered(all, here: "", entry: \.entry)
    }

    /// The rows whose name contains `filter` (any case); all of them for an empty filter. The order is kept.
    static func filtered(_ rows: [Row], _ filter: String) -> [Row] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return rows }
        return rows.filter { $0.name.range(of: f, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// `--waiting`: the session that has waited on you longest (the ordered list puts it first); nil: none waits.
    static func firstWaiting(_ rows: [Row]) -> Row? {
        rows.first { $0.entry.attention?.state == .waiting }
    }

    /// How long, in a few characters: "12 s", "4 min", "2 h", "3 d".
    static func waited(_ since: Date, now: Date) -> String {
        let s = Int(max(0, now.timeIntervalSince(since)))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86_400 { return "\(s / 3600) h" }
        return "\(s / 86_400) d"
    }

    /// The row's state words: the Ctrl-] menu's word, how long it has waited (waiting on you or your turn), and asleep.
    static func stateWords(_ r: Row, now: Date) -> String {
        var w = r.entry.word
        if let a = r.entry.attention, a.state == .waiting || a.state == .yourTurn { w += " · " + waited(a.since, now: now) }
        if r.saved { w += " · asleep" }
        return w
    }

    /// Where it runs, as the rows say it: `@mac` or the sandbox's name.
    static func placeWords(_ place: String) -> String { MacPlace.isPlace(place) ? MacPlace.name : place }

    // MARK: the state and the keys

    struct State: Equatable {
        var all: [Row]
        var filter = ""
        /// The chosen row: an index into `visible`.
        var chosen = 0

        var visible: [Row] { SessionPicker.filtered(all, filter) }
        var current: Row? { let v = visible; return v.indices.contains(chosen) ? v[chosen] : nil }

        /// A fresh list (a refresh): the same session stays chosen when it is still there.
        mutating func replace(_ rows: [Row]) {
            let id = current?.id
            all = rows
            let v = visible
            chosen = id.flatMap { i in v.firstIndex { $0.id == i } } ?? Swift.min(chosen, Swift.max(0, v.count - 1))
        }
    }

    /// A key at the picker (`decode`): Ctrl-P and Ctrl-N are ↑ and ↓; letters type into the filter — j and k too, since a
    /// name may have them.
    enum Input: Equatable { case up, down, home, end, enter, leave, backspace, clear, char(Character), other }

    enum Outcome: Equatable { case stay, attach(Row), leave }

    static func input(_ k: Key) -> Input {
        switch k {
        case .up: return .up
        case .down: return .down
        case .home: return .home
        case .end: return .end
        case .enter: return .enter
        case .escape, .interrupt, .endOfInput: return .leave
        case .backspace: return .backspace
        case .clearLine: return .clear
        case .char(let c): return .char(c)
        case .space, .tab, .left, .right, .other: return .other
        }
    }

    /// What `input` does to `s`.
    static func handle(_ input: Input, _ s: inout State) -> Outcome {
        let n = s.visible.count
        switch input {
        case .up: s.chosen = Swift.max(0, s.chosen - 1)
        case .down: s.chosen = Swift.min(Swift.max(0, n - 1), s.chosen + 1)
        case .home: s.chosen = 0
        case .end: s.chosen = Swift.max(0, n - 1)
        case .enter: return s.current.map { .attach($0) } ?? .stay
        case .leave: return .leave
        case .backspace:
            guard !s.filter.isEmpty else { return .stay }
            s.filter.removeLast()
            s.chosen = 0
        case .clear:
            s.filter = ""
            s.chosen = 0
        case .char(let c):
            // Printable characters only, and a name's length at most.
            guard !c.isNewline, c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }), s.filter.count < 64 else { return .stay }
            s.filter.append(c)
            s.chosen = 0
        case .other: break
        }
        return .stay
    }

    // MARK: drawing

    /// The screen's lines, top to bottom (`rows` of them at most, each at most `cols - 1` wide without its SGR; `.none`:
    /// no escape at all).
    /// `wordmark`: the Ctrl-] menu's header (meta row, wordmark, hatch) on top when the terminal has its room (48 × 18).
    static func screen(_ s: State, cols: Int, rows: Int, now: Date, depth d: Depth = .none, wordmark: Bool = false,
                       version: String? = nil) -> [String] {
        let width = Swift.max(10, cols - 1)
        let strong = NotRunningPanel.strong, muted = NotRunningPanel.muted
        func line(_ segs: [Seg]) -> String { MenuPanel.render(segs, width, d).painted }
        let v = s.visible
        let waiting = s.all.filter { $0.entry.attention?.state == .waiting }.count
        var out: [String] = []
        let header = wordmark && NotRunningPanel.showsWordmark(cols: cols, termRows: rows)
        if header {
            out += NotRunningPanel.header(width: width, version: version, d)
            out.append("")
        }
        var head = header ? [Seg(" Sessions", strong, bold: true)] : [Seg(" Dozable", strong, bold: true), Seg(" · sessions", muted)]
        if waiting > 0 { head.append(Seg("  ·  \(waiting) waiting on you", NotRunningPanel.warning, bold: true)) }
        out.append(line(head))
        out.append("")
        if s.filter.isEmpty {
            out.append(line([Seg(" filter: ", muted), Seg("type a name", muted)]))
        } else {
            out.append(line([Seg(" filter: ", muted), Seg(s.filter, strong, bold: true), Seg("▏", strong),
                             Seg("  \(v.count) of \(s.all.count)", muted)]))
        }
        out.append("")
        let footer = line([Seg(" ↑↓", strong, bold: true), Seg(" choose · ", muted), Seg("enter", strong, bold: true), Seg(" attach · ", muted),
                           Seg("type", strong, bold: true), Seg(" to filter · ", muted), Seg("backspace", strong, bold: true),
                           Seg(" edit · ", muted), Seg("esc", strong, bold: true), Seg(" leave", muted)])
        // A blank line and the footer below the list — and a "more" line when it does not all fit.
        let fits = rows - out.count - 2
        let room = Swift.max(1, v.count > fits ? fits - 1 : fits)
        if v.isEmpty {
            out.append(line([Seg(s.all.isEmpty ? "   no sessions — doz hold starts one here" : "   no session's name has \"\(s.filter)\"", muted)]))
        } else {
            let chosen = Swift.min(Swift.max(0, s.chosen), v.count - 1)
            let shown = Swift.min(v.count, room)
            let start = v.count > shown ? Swift.min(Swift.max(0, chosen - shown + 1), v.count - shown) : 0
            let nameW = (v.map(\.name.count).max() ?? 0) + 2
            let placeW = (v.map { placeWords($0.place).count }.max() ?? 0) + 2
            let words = v.map { stateWords($0, now: now) }
            let stateW = Swift.max(9, (words.map(\.count).max() ?? 0) + 2)
            for i in start..<(start + shown) {
                let r = v[i], picked = i == chosen
                var segs = [Seg(picked ? " ▸ " : "   ", strong, bold: true),
                            Seg(r.name.padding(toLength: nameW, withPad: " ", startingAt: 0), picked ? strong : nil, bold: picked),
                            Seg(placeWords(r.place).padding(toLength: placeW, withPad: " ", startingAt: 0), muted),
                            Seg(words[i].padding(toLength: stateW, withPad: " ", startingAt: 0), MenuPanel.entryColour(r.entry),
                                bold: r.entry.attention?.state == .waiting)]
                if let f = r.entry.folder { segs.append(Seg(f, muted)) }
                out.append(line(segs))
            }
            if shown < v.count { out.append(line([Seg("   (\(v.count - shown) more: ↑↓)", muted)])) }
        }
        out = Array(out.prefix(Swift.max(1, rows - 2)))
        out.append("")
        out.append(footer)
        return Array(out.prefix(Swift.max(1, rows)))
    }

    /// Not a terminal: the ordered list as a table (and what to type).
    static func plain(_ rows: [Row], now: Date) -> String {
        guard !rows.isEmpty else { return "" }
        var t = [["PLACE", "SESSION", "STATE", "FOLDER"]]
        for r in rows { t.append([placeWords(r.place), r.name, stateWords(r, now: now), r.entry.folder ?? ""]) }
        return Out.table(t)
    }

    /// What starting one says when there is none.
    static let startHints = "doz hold (a shell here), doz hold claude (Claude Code here), or doz run NAME -- CMD (in a sandbox)"

    /// `doz attach --json` with no name: the picker's rows, in its order.
    struct Listing: Codable, Equatable {
        struct Item: Codable, Equatable {
            var place: String
            var session: String
            /// The daemon's attention value (`waiting`, `your-turn`, `working`, `idle`); nil: none reported.
            var state: String?
            /// The row's words, as the picker shows them without the time.
            var words: String
            /// When the attention value began.
            var since: Date?
            var folder: String?
            var saved: Bool?
        }
        var sessions: [Item]
    }

    static func listing(_ rows: [Row]) -> Listing {
        Listing(sessions: rows.map { r in
            Listing.Item(place: r.place, session: r.name, state: r.entry.attention?.state.rawValue,
                         words: r.entry.attention?.words ?? r.entry.agent ?? "running", since: r.entry.attention?.since,
                         folder: r.entry.folder, saved: r.saved ? true : nil)
        })
    }

    // MARK: the daemon

    /// Every place's sessions — this Mac's, then each sandbox's — nothing woken, nothing started (as `doz sessions`).
    static func load(_ g: GlobalOptions) async -> [Row] {
        var ls = HostRequest(.ls)
        ls.withSessions = false
        var boxes: [String] = []
        if let m = try? await queryMessage(ls, g), m.ok == true, let infos = try? (m.result ?? .null).decode([SandboxInfo].self) {
            boxes = infos.map(\.name).sorted()
        }
        var places: [(place: String, sessions: [SessionRow])] = []
        for p in [MacPlace.name] + boxes {
            guard let m = try? await queryMessage(HostRequest(.sessions, name: p), g), m.ok == true,
                  let rows = try? (m.result ?? .null).decode([SessionRow].self) else { continue }
            places.append((p, rows))
        }
        return rows(places)
    }

    // MARK: the terminal

    /// The colour depth this terminal draws with (none: NO_COLOR, `--color never`, a dumb terminal).
    static func depthNow() -> Depth { NotRunningPanel.depth(colour: Terminal.current.colour) }

    /// A channel that gives back one byte read ahead (the picker's own Ctrl-P/Ctrl-N, before `Key.read`).
    private final class Pushback: PromptChannel {
        let base: PromptChannel
        var pending: UInt8?
        init(_ base: PromptChannel) { self.base = base }
        func write(_ s: String) { base.write(s) }
        func read(timeout: Int?) -> UInt8? {
            if let p = pending { pending = nil; return p }
            return base.read(timeout: timeout)
        }
        func beginKeys() -> Bool { base.beginKeys() }
        func endKeys() { base.endKeys() }
    }

    /// The picker, full screen on the alternate screen, until a row is chosen or it is left. The terminal is put back
    /// (main screen, cursor, mode) before it returns. `refresh`: a fresh list, asked every 2 s (nil: keep the last).
    static func run(_ initial: [Row], depth: Depth, wordmark: Bool = false, refresh: () async -> [Row]?) async -> Outcome {
        guard let tty = TTYChannel(), tty.beginKeys() else { return .leave }
        let keys = Pushback(tty)
        tty.write("\u{1B}[?1049h\u{1B}[?25l")
        defer {
            tty.write("\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l")
            tty.endKeys()
        }
        var s = State(all: initial)
        var lastFetch = Date()
        var drawn: [String] = []
        var size = (0, 0)
        while true {
            let now = Date()
            let cols = Terminal.measureWidth(), rows = Terminal.measureHeight()
            let lines = screen(s, cols: cols, rows: rows, now: now, depth: depth, wordmark: wordmark, version: DozableCommand.version)
            if lines != drawn || size != (cols, rows) {
                var out = "\u{1B}[H"
                for (i, l) in lines.enumerated() { out += "\u{1B}[\(i + 1);1H\u{1B}[2K" + l + "\u{1B}[0m" }
                out += "\u{1B}[J"
                tty.write(out)
                drawn = lines
                size = (cols, rows)
            }
            guard let b = tty.read(timeout: 250) else {
                if Date().timeIntervalSince(lastFetch) >= 2 {
                    lastFetch = Date()
                    if let fresh = await refresh() { s.replace(fresh) }
                }
                continue
            }
            let i: Input
            switch b {
            case 0x10: i = .up                       // Ctrl-P
            case 0x0E: i = .down                     // Ctrl-N
            default:
                keys.pending = b
                guard let k = Key.read(keys) else { return .leave }
                i = input(k)
            }
            let o = handle(i, &s)
            if o != .stay { return o }
        }
    }

    /// No session at all, on a terminal: offer to start one (`doz hold` in this folder, a shell or Claude Code). Returns
    /// the words after `doz` to run, or nil (leave).
    static func offerToStart() -> [String]? {
        guard let tty = TTYChannel() else { return nil }
        tty.write("No sessions yet. Start one in this folder:\n  h  a shell (doz hold)\n  c  Claude Code (doz hold claude)\n"
                  + "  any other key: leave\n")
        guard tty.beginKeys() else { return nil }
        defer { tty.endKeys() }
        guard let k = Key.read(tty) else { return nil }
        return startChoice(k)
    }

    /// The offer's answer: h a shell, c Claude Code; anything else leaves.
    static func startChoice(_ k: Key) -> [String]? {
        switch k {
        case .char("h"), .char("H"): return ["hold"]
        case .char("c"), .char("C"): return ["hold", "claude"]
        default: return nil
        }
    }
}
