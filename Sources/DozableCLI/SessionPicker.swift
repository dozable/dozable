import Darwin
import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 879: the session picker — `doz attach` (or `doz a`) with no name. Every session of every place, in the Ctrl-] menu's
/// order (`MenuPanel.ordered`, 872: waiting on you, longest first; then your turn; then the rest), full screen.
/// 894 (owner: "menu keys, / to filter"): the rows are numbered like the Ctrl-] menu's and the keys act at once — ↑/↓ (or
/// Ctrl-P/Ctrl-N), Home/End move; Enter and 1–9 attach in the DEFAULT mode (control, or watch with `ui.picker_default`
/// `watch`), Shift-1–9 (and Shift-Enter where the terminal reports it) in the other; `c` always controls, `w` always
/// watches. `/` opens a filter line at the bottom that takes every character typed; Enter closes it on the narrowed list
/// (renumbered from 1), Esc clears it; Esc with no filter, or Ctrl-C, leaves. `--waiting` attaches to the first waiting
/// row with no picker. Everything here but `run` (the terminal) and `load` (the daemon) is pure (`SessionPickerTests`).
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
        /// 894: the filter line is open and takes what is typed (`/`); false: the keys are menu keys.
        var typing = false
        /// 894: `ui.picker_default` is `watch` — Enter and 1–9 watch, Shift-1–9 and Shift-Enter control.
        var watchDefault = false

        init(all: [Row], watchDefault: Bool = false) {
            self.all = all
            self.watchDefault = watchDefault
        }

        var visible: [Row] { SessionPicker.filtered(all, filter) }
        var current: Row? { let v = visible; return v.indices.contains(chosen) ? v[chosen] : nil }

        /// A fresh list (a refresh): the same session stays chosen when it is still there.
        mutating func replace(_ rows: [Row]) {
            let id = current?.id
            all = rows
            keep(id)
        }

        /// The session `id` chosen again when it is still visible; else the index kept within the list.
        mutating func keep(_ id: String?) {
            let v = visible
            chosen = id.flatMap { i in v.firstIndex { $0.id == i } } ?? Swift.min(chosen, Swift.max(0, v.count - 1))
        }
    }

    /// A key at the picker (`input`, and `csi` for what `Key` does not decode): Ctrl-P and Ctrl-N are ↑ and ↓ (`run`).
    enum Input: Equatable { case up, down, home, end, enter, shiftEnter, escape, quit, backspace, clear, tab, char(Character), other }

    /// 894: what the picker ends with — a row and the mode to attach it in (`watch`: read only), or leaving.
    enum Outcome: Equatable { case stay, attach(Row, watch: Bool), leave }

    static func input(_ k: Key) -> Input {
        switch k {
        case .up: return .up
        case .down: return .down
        case .home: return .home
        case .end: return .end
        case .enter: return .enter
        case .escape: return .escape
        case .interrupt, .endOfInput: return .quit
        case .backspace: return .backspace
        case .clearLine: return .clear
        case .tab: return .tab
        case .char(let c): return .char(c)
        case .space, .left, .right, .other: return .other
        }
    }

    /// 894: an escape sequence `Key` reads as `.other` that the picker knows: Enter in the CSI-u form (`CSI 13 u`, kitty's
    /// keyboard protocol) and in xterm's modifyOtherKeys form (`CSI 27 ; MOD ; 13 ~`), with Shift (MOD 2, or any odd MOD-1)
    /// as `.shiftEnter`. `params` is what lies between `CSI` and the final byte. nil: not one of these. The picker never
    /// asks the terminal for these forms — a terminal that sends them anyway gets Shift-Enter; most send a plain CR for
    /// both, and `w` and Shift-1–9 are the dependable keys.
    static func csi(_ params: String, final: Character) -> Input? {
        let fields = params.split(separator: ";", omittingEmptySubsequences: false).map { $0.split(separator: ":").first.map(String.init) ?? "" }
        func shifted(_ m: String?) -> Bool { m.flatMap(Int.init).map { ($0 - 1) & 1 == 1 } ?? false }
        switch final {
        case "u" where fields.first == "13":
            return shifted(fields.count > 1 ? fields[1] : nil) ? .shiftEnter : .enter
        case "~" where fields.count == 3 && fields[0] == "27" && fields[2] == "13":
            return shifted(fields[1]) ? .shiftEnter : .enter
        default:
            return nil
        }
    }

    /// 894: the row a digit key names — 1–9 itself (the default mode), or Shift with it (the other mode): the shifted
    /// digits as a US keyboard types them, `!@#$%^&*(`. Another layout puts other characters on Shift-digits (a UK one
    /// types `"` for Shift-2 and `£` for Shift-3; AZERTY types the digits themselves with Shift) — there `w` and `c` are
    /// the way to the other mode. nil: not a digit key. The index is 0-based.
    static func digit(_ c: Character) -> (index: Int, shifted: Bool)? {
        if let n = c.wholeNumberValue, ("1"..."9").contains(c) { return (n - 1, false) }
        if let i = shiftedDigits.firstIndex(of: c) { return (shiftedDigits.distance(from: shiftedDigits.startIndex, to: i), true) }
        return nil
    }

    static let shiftedDigits = "!@#$%^&*("

    /// What `input` does to `s`. Menu keys (the filter line closed): they act at once. The filter line open (`/`): every
    /// printable character goes into the filter; ↑/↓ still move; Enter closes the line; Esc clears the filter and closes it.
    static func handle(_ input: Input, _ s: inout State) -> Outcome {
        let n = s.visible.count
        func attach(_ watch: Bool) -> Outcome { s.current.map { .attach($0, watch: watch) } ?? .stay }
        switch input {
        case .up: s.chosen = Swift.max(0, s.chosen - 1)
        case .down: s.chosen = Swift.min(Swift.max(0, n - 1), s.chosen + 1)
        case .home: s.chosen = 0
        case .end: s.chosen = Swift.max(0, n - 1)
        case .quit: return .leave
        case .escape:
            if s.typing || !s.filter.isEmpty {
                let id = s.current?.id
                s.filter = ""
                s.typing = false
                s.keep(id)
            } else {
                return .leave
            }
        case .enter where s.typing, .shiftEnter where s.typing:
            s.typing = false
        case .enter: return attach(s.watchDefault)
        case .shiftEnter: return attach(!s.watchDefault)
        case .backspace where s.typing:
            guard !s.filter.isEmpty else { return .stay }
            s.filter.removeLast()
            s.chosen = 0
        case .clear where s.typing:
            s.filter = ""
            s.chosen = 0
        case .char(let c) where s.typing:
            // Printable characters only, and a name's length at most.
            guard !c.isNewline, c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }), s.filter.count < 64 else { return .stay }
            s.filter.append(c)
            s.chosen = 0
        case .char("/"): s.typing = true
        case .char("c"), .char("C"): return attach(false)
        case .char("w"), .char("W"): return attach(true)
        case .char(let c):
            guard let d = digit(c), s.visible.indices.contains(d.index) else { return .stay }
            s.chosen = d.index
            return attach(d.shifted != s.watchDefault)
        case .backspace, .clear, .tab, .other: break
        }
        return .stay
    }

    // MARK: drawing

    /// 894: the keys line's parts, each a key and what it does, in the order shown — the menu keys (the default mode's
    /// first: `1-9 or c attach · ⇧1-9 or w watch`, swapped when watching is the default), the filter line's own while it
    /// is open. The first parts in `droppable` order go first when the terminal is too narrow (`keysLine`).
    static func keyParts(_ s: State) -> [(key: String, what: String)] {
        if s.typing {
            return [("type", "to filter"), ("⏎", "done"), ("↑↓", "move"), ("esc", "clear")]
        }
        let control = (s.watchDefault ? "⇧1-9 or c" : "1-9 or c", "attach"), watch = (s.watchDefault ? "1-9 or w" : "⇧1-9 or w", "watch")
        return [("↑↓", "move"), s.watchDefault ? watch : control, s.watchDefault ? control : watch,
                ("/", s.filter.isEmpty ? "filter" : "edit filter"), ("esc", s.filter.isEmpty ? "quit" : "clear")]
    }

    /// Which parts go first when the line does not fit, by what they say.
    static let droppable = ["move", "edit filter", "filter", "done"]

    /// The keys line at most `width` wide: the parts joined by " · ", the least needed left out first (`droppable`), then cut.
    static func keysLine(_ s: State, width: Int, _ d: Depth) -> String {
        let strong = NotRunningPanel.strong, muted = NotRunningPanel.muted
        var parts = keyParts(s)
        func segs() -> [Seg] {
            var out: [Seg] = []
            for (i, p) in parts.enumerated() {
                out.append(Seg((i == 0 ? " " : " · ") , muted))
                out.append(Seg(p.key, strong, bold: true))
                out.append(Seg(" " + p.what, muted))
            }
            return out
        }
        for w in droppable where segs().reduce(0, { $0 + $1.text.count }) > width {
            parts.removeAll { $0.what == w }
        }
        return MenuPanel.render(segs(), width, d).painted
    }

    /// The screen's lines, top to bottom (`rows` of them at most, each at most `cols - 1` wide without its SGR; `.none`:
    /// no escape at all).
    /// `wordmark`: the Ctrl-] menu's header (meta row, wordmark, hatch) on top when the terminal has its room (48 × 18).
    /// 894: each row numbered as in the Ctrl-] menu (1 for the first visible row); the filter line, while it is open or a
    /// filter is applied, above the keys at the bottom.
    static func screen(_ s: State, cols: Int, rows: Int, now: Date, depth d: Depth = .none, wordmark: Bool = false,
                       version: String? = nil) -> [String] {
        let width = Swift.max(10, cols - 1)
        let strong = NotRunningPanel.strong, muted = NotRunningPanel.muted
        func line(_ segs: [Seg]) -> String { MenuPanel.render(segs, width, d).painted }
        let v = s.visible
        let waiting = s.all.filter { $0.entry.attention?.state == .waiting }.count
        var top: [String] = []
        let header = wordmark && NotRunningPanel.showsWordmark(cols: cols, termRows: rows)
        if header {
            top += NotRunningPanel.header(width: width, version: version, d)
            top.append("")
        }
        var head = header ? [Seg(" Sessions", strong, bold: true)] : [Seg(" Dozable", strong, bold: true), Seg(" · sessions", muted)]
        if waiting > 0 { head.append(Seg("  ·  \(waiting) waiting on you", NotRunningPanel.warning, bold: true)) }
        top.append(line(head))
        top.append("")

        var bottom: [String] = []
        if s.typing {
            bottom.append(line([Seg(" /", strong, bold: true), Seg(s.filter, strong, bold: true), Seg("▏", strong),
                                Seg("  \(v.count) of \(s.all.count)", muted)]))
        } else if !s.filter.isEmpty {
            bottom.append(line([Seg(" filter: ", muted), Seg(s.filter, strong, bold: true), Seg("  \(v.count) of \(s.all.count)", muted)]))
        }
        bottom.append("")
        bottom.append(keysLine(s, width: width, d))

        // The list between them — and a "more" line when it does not all fit.
        let room = Swift.max(1, rows - top.count - bottom.count)
        var middle: [String] = []
        if v.isEmpty {
            middle.append(line([Seg(s.all.isEmpty ? "   no sessions — doz hold starts one here" : "   no session's name has \"\(s.filter)\"", muted)]))
        } else {
            let chosen = Swift.min(Swift.max(0, s.chosen), v.count - 1)
            let shown = Swift.max(1, Swift.min(v.count, v.count > room ? room - 1 : room))
            let start = v.count > shown ? Swift.min(Swift.max(0, chosen - shown + 1), v.count - shown) : 0
            let numW = String(v.count).count
            let nameW = (v.map(\.name.count).max() ?? 0) + 2
            let placeW = (v.map { placeWords($0.place).count }.max() ?? 0) + 2
            let words = v.map { stateWords($0, now: now) }
            let stateW = Swift.max(9, (words.map(\.count).max() ?? 0) + 2)
            for i in start..<(start + shown) {
                let r = v[i], picked = i == chosen
                let num = String(i + 1)
                var segs = [Seg(picked ? " ▸ " : "   ", strong, bold: true),
                            Seg(num + String(repeating: " ", count: numW - num.count) + "  ", strong, bold: true),
                            Seg(r.name.padding(toLength: nameW, withPad: " ", startingAt: 0), picked ? strong : nil, bold: picked),
                            Seg(placeWords(r.place).padding(toLength: placeW, withPad: " ", startingAt: 0), muted),
                            Seg(words[i].padding(toLength: stateW, withPad: " ", startingAt: 0), MenuPanel.entryColour(r.entry),
                                bold: r.entry.attention?.state == .waiting)]
                if let f = r.entry.folder { segs.append(Seg(f, muted)) }
                middle.append(line(segs))
            }
            if shown < v.count { middle.append(line([Seg("   (\(v.count - shown) more: ↑↓)", muted)])) }
        }
        let above = Array((top + middle).prefix(Swift.max(1, rows - bottom.count)))
        return Array((above + bottom).suffix(Swift.max(1, rows)))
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

    /// A channel that gives back the bytes read ahead (the picker's own Ctrl-P/Ctrl-N and escape sequences, before
    /// `Key.read`).
    private final class Pushback: PromptChannel {
        let base: PromptChannel
        var pending: [UInt8] = []
        init(_ base: PromptChannel) { self.base = base }
        func write(_ s: String) { base.write(s) }
        func read(timeout: Int?) -> UInt8? {
            if !pending.isEmpty { return pending.removeFirst() }
            return base.read(timeout: timeout)
        }
        func beginKeys() -> Bool { base.beginKeys() }
        func endKeys() { base.endKeys() }
    }

    /// The next key after the byte `b` already read: the picker's own (Ctrl-P/Ctrl-N, an Enter sequence `csi` knows),
    /// else `Key.read` over the same bytes. nil: the end of input.
    private static func nextInput(_ b: UInt8, _ keys: Pushback) -> Input? {
        switch b {
        case 0x10: return .up                       // Ctrl-P
        case 0x0E: return .down                     // Ctrl-N
        case 0x1B:
            // A lone Escape (nothing within 50 ms, as `Key.read`), or a CSI sequence read whole.
            guard let b1 = keys.read(timeout: 50) else { return .escape }
            var seq: [UInt8] = [b, b1]
            if b1 == 0x5B {
                var params = ""
                while let c = keys.read(timeout: 50) {
                    seq.append(c)
                    if (0x40...0x7E).contains(c) {
                        if let i = csi(params, final: Character(UnicodeScalar(c))) { return i }
                        break
                    }
                    params.append(Character(UnicodeScalar(c)))
                    if params.count > 16 { break }
                }
            }
            keys.pending = seq + keys.pending
        default:
            keys.pending = [b] + keys.pending
        }
        return Key.read(keys).map(input)
    }

    /// The picker, full screen on the alternate screen, until a row is chosen or it is left. The terminal is put back
    /// (main screen, cursor, mode) before it returns. `refresh`: a fresh list, asked every 2 s (nil: keep the last).
    /// `watchDefault`: `ui.picker_default` is `watch`.
    static func run(_ initial: [Row], depth: Depth, wordmark: Bool = false, watchDefault: Bool = false,
                    refresh: () async -> [Row]?) async -> Outcome {
        guard let tty = TTYChannel(), tty.beginKeys() else { return .leave }
        let keys = Pushback(tty)
        tty.write("\u{1B}[?1049h\u{1B}[?25l")
        defer {
            tty.write("\u{1B}[0m\u{1B}[?25h\u{1B}[?1049l")
            tty.endKeys()
        }
        var s = State(all: initial, watchDefault: watchDefault)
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
            guard let b = keys.read(timeout: 250) else {
                if Date().timeIntervalSince(lastFetch) >= 2 {
                    lastFetch = Date()
                    if let fresh = await refresh() { s.replace(fresh) }
                }
                continue
            }
            guard let i = nextInput(b, keys) else { return .leave }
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
