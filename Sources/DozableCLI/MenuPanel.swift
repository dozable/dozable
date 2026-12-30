import Foundation
import DozableHost
import DozableKit
import DozableTUI

/// 824: the Ctrl-] menu of `doz attach` as a panel that grows up from the bottom of the terminal, in the not-running
/// panel's style (its colours, `paint`, the static wordmark `header`, a rounded frame). Its rows are pure
/// (`MenuPanelTests`); `AttachClient` keeps its state (the chosen row, a confirmation, the list) and draws it.
/// nil from `rows`: nothing fits — the client keeps the one-line menu.
enum MenuPanel {
    typealias RGB = NotRunningPanel.RGB
    typealias Depth = NotRunningPanel.Depth

    /// One session in the list: what `sessions` says of it.
    struct Entry: Equatable {
        var name: String
        var program: String? = nil
        /// What its program says it is doing (`idle`, `working`, `done`, `blocked`, `error`); nil: it says nothing.
        var agent: String? = nil
        var folder: String? = nil
        var kept = false
        var fenced: Bool? = nil
        /// 828: `doz hold` made it — its quit is an unhold (ended and forgotten).
        var held = false
        /// 859: what it needs from you (the daemon's settled value; nil: none reported).
        var attention: SessionAttention? = nil
        /// 942: whether its holder is older than the running doz (nil: not judged).
        var holder: MacHolderRow? = nil
        /// 942: its program continues its conversation at a restart (an agent Dozable knows).
        var continues = false

        init(name: String, program: String? = nil, agent: String? = nil, folder: String? = nil, kept: Bool = false, fenced: Bool? = nil,
             held: Bool = false) {
            self.name = name; self.program = program; self.agent = agent; self.folder = folder; self.kept = kept; self.fenced = fenced
            self.held = held
        }

        /// A live session's row, as the list shows it (the folder with `~`).
        init(_ r: SessionRow) {
            name = r.name
            let argv = r.argv ?? r.command.split(separator: " ").map(String.init)
            program = NotRunning.programName(argv)
            agent = r.status?.state.rawValue
            folder = r.folder.map { DisplayPath.tilde($0) }
            kept = r.keep != nil
            fenced = r.fenced
            held = r.hold != nil
            attention = r.status?.attention
            holder = r.ended ? nil : r.holder
            continues = VendorAgents.adapter(argv: argv) != nil
        }

        /// 942: its holder is older than the running doz.
        var behind: Bool { holder?.behind == true }

        /// 859: the row's state word — the attention word in place of the raw state ("◆ waiting on you", "◇ your turn",
        /// "◇ stopped with an error", "working", "idle"); the program's own word from an older daemon; else "running".
        /// 859: the panel's header words: "waiting on you", "your turn", "stopped with an error", "working", "idle"; the
        /// program's own word only from an older daemon (nil: it says nothing).
        var headerWord: String? {
            if let a = attention {
                switch a.state {
                case .waiting: return "waiting on you"
                case .yourTurn: return a.error == true ? "stopped with an error" : "your turn"
                case .working, .idle: return a.words
                }
            }
            return agent
        }

        var word: String {
            if let a = attention { return FrameAttention(a)?.words ?? a.words }
            return agent ?? "running"
        }
    }

    enum Confirm: Equatable { case restart, end, quit }

    /// 855: one copy choice — its kind and the text it copies.
    struct Copy: Equatable {
        var kind: SessionReference.Kind
        var text: String
        init(_ kind: SessionReference.Kind, _ text: String) { self.kind = kind; self.text = text }
    }

    /// Everything the panel says about one moment.
    struct Model: Equatable {
        /// The attached session.
        var session: String
        /// Where it runs, for the top border: "this Mac · fenced" / "this Mac · no fence", or its sandbox.
        var place: String
        /// "Sessions on this Mac" / "Sessions in NAME".
        var listTitle: String
        var sessions: [Entry]
        /// The chosen row (an index into `sessions`).
        var chosen: Int = 0
        var watching = false
        /// Keep running is offered (a session on this Mac).
        var canKeep = false
        /// 899: the session picker is offered (`doz attach`, which has one).
        var canPick = false
        var confirm: Confirm? = nil
        /// An action under way, or the refusal it got.
        var note: String? = nil
        /// The detach key's name.
        var key = "Ctrl-]"
        /// 825: the frame theme chooser (nil: not open) — the chosen theme's index in `TerminalFrame.Theme.allCases`.
        var chooser: Int? = nil
        /// The frame theme set now (marked in the chooser), and the frame's own words for its samples.
        var theme: TerminalFrame.Theme = .neutral
        var framePlace = ""
        /// 859: the live bar's words now (the folder, what the agent needs from you, the others waiting) — each theme's sample
        /// says exactly what the bar would. nil: the session and the place alone.
        var frameWords: FrameWords? = nil
        /// 843: the border row as the chooser shows it now (`b` toggles it; Enter saves it with the theme).
        var border = true
        /// 859: the state the chooser's samples show (←/→ cycle it; the preview only — Enter saves the theme alone).
        var preview: PreviewState = .now
        /// 855: the copy choices (nil: not open) — the chosen row's index in `copies`.
        var copy: Int? = nil
        /// 855: what each kind copies for this session (`SessionReference.all`); empty until the session's row is read.
        var copies: [Copy] = []
        /// 942: the doz version running now when it is newer than this terminal's own (`AttachBehind`); nil: it is not.
        var attachBehind: String? = nil
        /// 942: this terminal's doz version (the attach client's).
        var thisVersion = ""

        var current: Entry { sessions.first { $0.name == session } ?? Entry(name: session) }
        var here: Int? { sessions.firstIndex { $0.name == session } }
    }

    /// The top border's place words: a session on this Mac says this Mac and its fence; a sandbox's, its sandbox.
    static func place(sandbox: String, current: Entry?) -> String {
        guard MacPlace.isPlace(sandbox) else { return sandbox }
        guard let c = current else { return "this Mac" }
        return "this Mac · " + (c.fenced == true ? "fenced" : "no fence")
    }

    /// 872: the list's order — what needs you first: the sessions that wait on you (longest first), then the attached one (so it
    /// is on screen beside them — the list scrolls to the chosen row), then those that are your turn, then the rest, each group
    /// in the daemon's order.
    static func ordered(_ entries: [Entry], here: String) -> [Entry] { ordered(entries, here: here, entry: { $0 }) }

    /// 879: the same order for anything that carries an `Entry` (the session picker's rows, each with its place).
    static func ordered<T>(_ items: [T], here: String, entry: (T) -> Entry) -> [T] {
        func rank(_ e: Entry) -> Int {
            switch e.attention?.state {
            case .waiting?: return 0
            case _ where e.name == here: return 1
            case .yourTurn?: return 2
            default: return 3
            }
        }
        return items.enumerated().map { ($0.offset, $0.element, entry($0.element)) }.sorted { a, b in
            let ra = rank(a.2), rb = rank(b.2)
            if ra != rb { return ra < rb }
            if ra == 0, let sa = a.2.attention?.since, let sb = b.2.attention?.since, sa != sb { return sa < sb }
            return a.0 < b.0
        }.map(\.1)
    }

    static func listTitle(sandbox: String) -> String {
        MacPlace.isPlace(sandbox) ? "Sessions on this Mac" : "Sessions in \(sandbox)"
    }

    // MARK: sizes (the mockup's thresholds)

    /// The wordmark header: at least 48 columns and 18 rows (as the not-running panel's), and only when the program keeps
    /// `programRows` rows above the panel.
    static let headerMinCols = NotRunningPanel.headerMinCols
    static let headerMinRows = NotRunningPanel.headerMinRows
    /// Each key explained on its own line: at least 60 columns and 30 rows; otherwise the keys on wrapped lines.
    static let explainMinCols = 60
    static let explainMinRows = 30
    /// The program keeps at least this many rows of its screen visible above the panel.
    static let programRows = 4
    /// Never narrower than this (the one-line menu below it).
    static let minimumCols = 30

    // MARK: painted segments

    /// A run of text in one colour.
    struct Seg {
        var text: String
        var colour: RGB?
        var bold = false
        init(_ text: String, _ colour: RGB? = nil, bold: Bool = false) { self.text = text; self.colour = colour; self.bold = bold }
    }

    /// The segments at most `m` columns wide (cut with "…"): their plain width and the painted text.
    static func render(_ segs: [Seg], _ m: Int, _ d: Depth) -> (width: Int, painted: String) {
        let total = segs.reduce(0) { $0 + $1.text.count }
        var room = total > m ? max(0, m - 1) : m
        var out = ""
        var width = 0
        for s in segs where room > 0 {
            let t = s.text.count > room ? String(s.text.prefix(room)) : s.text
            room -= t.count
            width += t.count
            out += s.colour.map { NotRunningPanel.paint($0, t, d, bold: s.bold) } ?? t
        }
        if total > m, m > 0 { out += "…"; width += 1 }
        return (width, out)
    }

    /// The colour of what a program says it is doing: working (warning), idle (success), done (strong), blocked or an
    /// error (error), nothing said (muted).
    /// 859: a row's word colour — waiting amber, your turn the frame's green, stopped with an error red; else as before.
    static func entryColour(_ e: Entry) -> RGB {
        switch e.attention?.state {
        case .waiting?: return NotRunningPanel.warning
        case .yourTurn?: return e.attention?.error == true ? NotRunningPanel.error : TerminalFrame.Graphite.turn
        case .working?: return agentColour("working")
        case .idle?: return agentColour("idle")
        case nil: return agentColour(e.agent)
        }
    }

    static func agentColour(_ a: String?) -> RGB {
        switch a {
        case "working": NotRunningPanel.warning
        case "idle": NotRunningPanel.success
        case "done": NotRunningPanel.strong
        case "blocked", "error": NotRunningPanel.error
        default: NotRunningPanel.muted
        }
    }

    // MARK: 942 — a session, or this terminal, on an older doz

    /// The `↻` lines under the state line: the attached session's holder on an older doz (how r brings it up to date), this
    /// terminal on an older doz (detach and attach again), and with several sessions behind the one command for all. Empty:
    /// nothing is behind.
    static func behindLines(_ m: Model, command: String = CommandName.current) -> [String] {
        var out: [String] = []
        let c = m.current
        if let h = c.holder, h.behind {
            let on = h.sameVersion == true ? "this one" : h.current
            out.append("↻ runs \(MacHolderAge.runsWords(h)) — r restarts it on \(on), "
                       + (c.continues ? "the conversation continues" : "it starts afresh"))
        }
        if let d = m.attachBehind {
            out.append("↻ this terminal runs doz \(m.thisVersion); doz \(d) runs now — detach (d) and attach again, or reopen the app")
        }
        if m.sessions.filter(\.behind).count >= 2 {
            out.append("all of them: \(command) sessions restart @mac --outdated")
        }
        return out
    }

    // MARK: the keys

    /// Each key with its name and what it does now (the explained form); the short form shows the key and its name.
    static func keys(_ m: Model) -> [(key: String, name: String, what: String)] {
        let c = m.current, name = c.name, program = c.program ?? "its program"
        var out: [(String, String, String)] = []
        out.append(m.watching ? ("c", "control", "type into \(name) again (your keys and size reach it)")
                              : ("w", "watch", "read only: your keys and size stop reaching \(name)"))
        out.append(("r", "restart", "stop \(program) and start it again" + (c.program == "Claude Code" ? " (the same conversation)" : "")))
        out.append(("e", "end", "stop it; it stays ended until you start it"))
        // 865: what a shell's fg would do after Ctrl-Z (nothing here can give one) — not a watcher's (it may not act).
        if !m.watching { out.append(("z", "continue", "bring \(program) back after Ctrl-Z (what fg would do)")) }
        // 859 (owner: "accept SHIFT-Q for quit a session without a yes no prompt"): Q is q answered yes.
        out.append(c.held ? ("q", "quit", "quit and release the hold session (unhold): \(name) ends and is forgotten; back to your shell · Q: no question")
                          : ("q", "quit", "end it and leave: back to your shell · Q: no question"))
        if m.canKeep {
            out.append(c.kept ? ("k", "stop keeping", "it goes on, but is not restarted when it ends")
                              : ("k", "keep running", "restart it whenever it exits, until you end it"))
        }
        out.append(("y", "copy", "a reference to \(name) for another agent: its commands, its name, its folder"))
        out.append(("t", "frame theme", "how the frame's row is drawn: each theme previewed here"))
        if m.canPick { out.append(("a", "all sessions", "the session picker (doz a): every session, everywhere; Esc comes back to \(name)")) }
        out.append(("d", "detach", "back to your shell; \(name) keeps running"))
        out.append(("esc", "back", "back to \(name)"))
        return out
    }

    // MARK: the rows

    /// The panel's rows, top to bottom, each at most `cols - 1` columns wide without its SGR (`depth` `.none`: no escape
    /// at all). The fullest layout that leaves the program `programRows` rows: the wordmark, then without it ("Dozable™ v…"
    /// moves into the border); the keys explained, then on wrapped lines; the list in full, then 5, 4, 3, 2, 1 rows.
    /// `atLeast`: blank rows are added inside the frame up to this height (a panel never shrinks while it is open: the
    /// program's rows under it are not drawn again until it closes). nil: nothing fits — the one-line menu.
    static func rows(_ m: Model, cols: Int, termRows: Int, depth: Depth = .none, version: String? = nil, atLeast: Int = 0) -> [String]? {
        layout(m, cols: cols, termRows: termRows, depth: depth, version: version, atLeast: atLeast)?.rows
    }

    /// 825: where a click acts — a row of the panel (0 = its top), and on it a range of columns (0-based, the terminal's;
    /// nil: the whole row).
    struct Hit: Equatable { var row: Int; var cols: Range<Int>?; var action: Action }
    /// The panel's rows and its hit map (`rows`' layout).
    struct Layout: Equatable { var rows: [String]; var hits: [Hit] }

    /// What clicking on a key's name does: the same as pressing it.
    static func keyAction(_ name: String, _ m: Model) -> Action {
        switch name {
        case "↑↓": return .none
        case "enter": return action(.enter, m)
        case "esc": return action(.escape, m)
        default: return name.first.map { action(.char($0), m) } ?? .none
        }
    }

    /// The column ranges of the parts of a key line ("y end it • n cancel"): each part from column 2 (after "│ "), joined
    /// by " • ".
    static func spans(_ parts: [String]) -> [Range<Int>] {
        var pos = 2
        var out: [Range<Int>] = []
        for (i, p) in parts.enumerated() {
            if i > 0 { pos += 3 }
            out.append(pos..<(pos + p.count))
            pos += p.count
        }
        return out
    }

    static func layout(_ m: Model, cols: Int, termRows: Int, depth: Depth = .none, version: String? = nil, atLeast: Int = 0) -> Layout? {
        guard cols - 1 >= minimumCols else { return nil }
        let budget = termRows - programRows
        let width = cols - 1
        let inner = width - 4                                  // "│ " … " │"
        let d = depth
        let frame: RGB = NotRunningPanel.frame, strong: RGB = NotRunningPanel.strong, muted: RGB = NotRunningPanel.muted
        let c = m.current

        func boxed(_ segs: [Seg]) -> String {
            let r = render(segs, inner, d)
            return NotRunningPanel.paint(frame, "│", d) + " " + r.painted + String(repeating: " ", count: max(0, inner - r.width)) + " "
                + NotRunningPanel.paint(frame, "│", d)
        }
        func top(brand: Bool) -> String {
            let title = String(c.name.prefix(max(1, width - 6)))
            let room = width - title.count - 5                // the rule between "╭─ title " and "╮"
            let ver = version.map { "v" + $0 }
            // "this Mac · fenced · Dozable™ v…", then the version alone, then the place alone (never meeting the title).
            let tags = brand ? ["\(m.place) · Dozable™" + (ver.map { " " + $0 } ?? ""), ver.map { "\(m.place) · \($0)" } ?? m.place, m.place]
                             : [m.place]
            guard let tag = tags.first(where: { !$0.isEmpty && $0.count + 6 <= room }) else {
                return NotRunningPanel.paint(frame, "╭─ ", d) + NotRunningPanel.paint(strong, title, d, bold: true) + " "
                    + NotRunningPanel.paint(frame, String(repeating: "─", count: max(0, room)) + "╮", d)
            }
            return NotRunningPanel.paint(frame, "╭─ ", d) + NotRunningPanel.paint(strong, title, d, bold: true) + " "
                + NotRunningPanel.paint(frame, String(repeating: "─", count: room - tag.count - 3), d) + " "
                + NotRunningPanel.paint(strong, tag, d) + " " + NotRunningPanel.paint(frame, "─╮", d)
        }
        func bottom() -> String {
            let hint = "\(m.key) again detaches"
            let n = width - 2
            guard hint.count + 6 <= n else { return NotRunningPanel.paint(frame, "╰" + String(repeating: "─", count: n) + "╯", d) }
            return NotRunningPanel.paint(frame, "╰" + String(repeating: "─", count: n - hint.count - 3) + " ", d)
                + NotRunningPanel.paint(muted, hint, d) + NotRunningPanel.paint(frame, " ─╯", d)
        }
        func stateLine() -> String {
            // 859: what the agent needs from you, in the session rows' words — never the program's raw state.
            let bits = [c.program, c.headerWord, c.kept ? "kept running" : nil].compactMap { $0 }.joined(separator: " · ")
            let mode = m.watching ? Seg("you are watching (read only)", NotRunningPanel.warning, bold: true)
                                  : Seg("you are in control", NotRunningPanel.success, bold: true)
            return boxed([Seg("● ", m.watching ? muted : NotRunningPanel.success)] + (bits.isEmpty ? [] : [Seg(bits, strong, bold: true), Seg(" · ")]) + [mode])
        }
        /// 942: the `↻` lines, each wrapped within the box, in amber (the mark bold).
        func behindRows() -> [String] {
            behindLines(m).flatMap { line in
                NotRunningPanel.wrapped(line, inner).map { piece in
                    piece.hasPrefix("↻") ? boxed([Seg("↻", NotRunningPanel.warning, bold: true), Seg(String(piece.dropFirst()), NotRunningPanel.warning)])
                                         : boxed([Seg(piece, NotRunningPanel.warning)])
                }
            }
        }
        func list(_ max: Int) -> ([String], [Hit]) {
            var hits: [Hit] = []
            let n = m.sessions.count
            let chosen = Swift.min(Swift.max(0, m.chosen), Swift.max(0, n - 1))
            let shown = Swift.min(n, max)
            let start = n > shown ? Swift.min(Swift.max(0, chosen - shown + 1), n - shown) : 0
            let hidden = n - shown
            var out = [boxed([Seg(m.listTitle, muted)] + (hidden > 0 ? [Seg("  (\(hidden) more: ↑↓)", muted)] : []))]
            let nameW = (m.sessions.map(\.name.count).max() ?? 0) + 2
            // 942: a session on an older doz has `↻` after its state word.
            let stW = Swift.max(9, (m.sessions.map { $0.word.count + ($0.behind ? 2 : 0) }.max() ?? 0) + 2)
            let numW = String(n).count
            for i in start..<(start + shown) {
                let s = m.sessions[i], picked = i == chosen
                let num = String(i + 1)
                var segs = [Seg(picked ? "▸ " : "  ", strong, bold: true), Seg(num + String(repeating: " ", count: numW - num.count), strong, bold: true),
                            Seg("  "), Seg(s.name.padding(toLength: nameW, withPad: " ", startingAt: 0), picked ? strong : nil, bold: picked),
                            Seg(s.word, entryColour(s), bold: s.attention?.state == .waiting)]
                    + (s.behind ? [Seg(" ↻", NotRunningPanel.warning, bold: true)] : [])
                    + [Seg(String(repeating: " ", count: Swift.max(0, stW - s.word.count - (s.behind ? 2 : 0))))]
                if let f = s.folder { segs.append(Seg(f, muted)) }
                if s.name == m.session { segs.append(Seg("  ← here", muted)) }
                hits.append(Hit(row: out.count, cols: nil, action: .switchTo(i)))
                out.append(boxed(segs))
            }
            if n == 0 { out.append(boxed([Seg("  none could be read", muted)])) }
            return (out, hits)
        }
        func actions(_ explain: Bool) -> ([String], [Hit]) {
            let ks = keys(m)
            if explain {
                let nameW = (ks.map(\.name.count).max() ?? 0) + 2
                return (ks.map { k in
                    boxed([Seg(k.key.padding(toLength: 4, withPad: " ", startingAt: 0), strong, bold: true),
                           Seg(k.name.padding(toLength: nameW, withPad: " ", startingAt: 0)), Seg(k.what, muted)])
                }, ks.enumerated().map { i, k in Hit(row: i, cols: nil, action: keyAction(k.key, m)) })
            }
            let parts = [("↑↓", "choose"), ("enter", "switch")] + ks.map { ($0.key, $0.name) }
            var lines: [[(String, String)]] = [[]]
            for p in parts {
                let cur = lines[lines.count - 1]
                let t = (cur + [p]).map { "\($0.0) \($0.1)" }.joined(separator: " • ")
                if !cur.isEmpty, t.count > inner { lines.append([p]) } else { lines[lines.count - 1].append(p) }
            }
            var hits: [Hit] = []
            for (r, l) in lines.enumerated() {
                for (span, p) in zip(spans(l.map { "\($0.0) \($0.1)" }), l) where span.upperBound <= inner + 2 {
                    hits.append(Hit(row: r, cols: span, action: keyAction(p.0, m)))
                }
            }
            return (lines.map { l in
                boxed(l.enumerated().flatMap { i, p in
                    (i > 0 ? [Seg(" • ", muted)] : []) + [Seg(p.0, strong, bold: true), Seg(" " + p.1, muted)]
                })
            }, hits)
        }
        func confirm(_ kind: Confirm) -> ([String], [Hit]) {
            let program = c.program ?? "Its program"
            let claude = c.program == "Claude Code"
            var lines: [String]
            let head: Seg
            switch kind {
            case .end:
                head = Seg("End \(c.name)?", NotRunningPanel.error, bold: true)
                lines = ["\(program) stops now and stays ended until you start it."]
                if c.kept { lines.append("It is kept running, but an end you choose is never restarted.") }
            case .quit:
                head = Seg(c.held ? "Quit and release the hold session \(c.name)?" : "Quit \(c.name)?", NotRunningPanel.error, bold: true)
                lines = c.held ? ["\(program) stops now, the hold session is released (unhold) and this terminal goes back to your shell.",
                                  "doz hold starts it afresh next time."]
                               : ["\(program) stops now and this terminal goes back to your shell.", "It stays ended until you start it."]
                if c.kept { lines.append("It is kept running, but an end you choose is never restarted.") }
            case .restart:
                head = Seg("Restart \(c.name)?", NotRunningPanel.warning, bold: true)
                lines = claude ? ["\(program) is stopped and started again in this terminal,", "with the same conversation."]
                               : ["\(program) is stopped and started again in this terminal."]
                // 942: a holder on an older doz comes back on the running one.
                if let h = c.holder, h.behind { lines.append("It comes back on doz \(h.current).") }
            }
            if c.agent == "working" { lines.append("It is working right now: what it is doing is interrupted.") }
            var out = [boxed([head])]
            for l in lines { for piece in NotRunningPanel.wrapped(l, inner) { out.append(boxed([Seg(piece)])) } }
            out.append(boxed([]))
            out.append(boxed([Seg("y", strong, bold: true), Seg(kind == .end ? " end it" : kind == .quit ? " quit" : " restart it", muted), Seg(" • ", muted),
                              Seg("n", strong, bold: true), Seg(" cancel", muted), Seg(" • ", muted),
                              Seg("esc", strong, bold: true), Seg(" cancel", muted)]))
            let sp = spans([kind == .end ? "y end it" : kind == .quit ? "y quit" : "y restart it", "n cancel", "esc cancel"])
            let last = out.count - 1
            return (out, [Hit(row: last, cols: sp[0], action: .confirm(kind)), Hit(row: last, cols: sp[1], action: .cancel),
                          Hit(row: last, cols: sp[2], action: .cancel)])
        }
        /// 825: one row per theme — the marker, its name (✓ the one set now) and a sample of that theme's real row with this
        /// session's words, inside the box. 840: before each sample, the theme's three colour chips (in control, watching, a key
        /// ignored — `TerminalFrame.chips`) and, under the list, the line that says so; with colour off no chips (every theme is
        /// plain there). 843: with the border on (`m.border`, toggled by `b`), each sample has its border row above it — when the
        /// panel has the rows (`borderRows`); the title says which.
        func chooserRows(_ at: Int, borderRows: Bool) -> ([String], [Hit]) {
            var hits: [Hit] = []
            let themes = TerminalFrame.Theme.allCases
            let nameW = (themes.map(\.rawValue.count).max() ?? 0) + 1
            let chipsShown = d != .none
            let chipsW = chipsShown ? 9 : 0                    // "██ ██ ██ "
            let lead = 2 + nameW + 2 + chipsW                  // "▸ " name "✓ " chips
            let sampleCols = inner - lead + 1                  // a row is at most cols − 1 wide
            var out = [boxed([Seg("Frame theme", muted), Seg(" · border " + (m.border ? "on" : "off"), muted)])]
            for (i, t) in themes.enumerated() {
                let picked = i == at
                var segs = [Seg(picked ? "▸ " : "  ", strong, bold: true),
                            Seg(t.rawValue.padding(toLength: nameW, withPad: " ", startingAt: 0), picked ? strong : nil, bold: picked),
                            Seg(t == m.theme ? "✓ " : "  ", NotRunningPanel.success, bold: true)]
                if chipsShown {
                    for (a, b) in TerminalFrame.chips(t) { segs += [Seg("█", a), Seg("█", b), Seg(" ")] }
                }
                let prefix = render(segs, lead, d)
                // The samples are still: the waiting word shown lit (the live bar flashes it).
                let sampleWords = m.preview.words(m.frameWords ?? FrameWords(session: m.session, place: m.framePlace))
                let sample = sampleCols >= 2
                    ? TerminalFrame.line(sampleWords, mode: m.watching ? .watch : .control, cols: sampleCols,
                                         depth: d, key: m.key, theme: t, fill: false)
                    : ""
                let sw = Style.visibleWidth(sample)
                if m.border, borderRows, sampleCols >= 2, d != .none {
                    let line = TerminalFrame.borderLine(sampleWords, mode: m.watching ? .watch : .control,
                                                        cols: sampleCols, depth: d, key: m.key, theme: t)
                    hits.append(Hit(row: out.count, cols: nil, action: .saveTheme(t)))
                    out.append(NotRunningPanel.paint(frame, "│", d) + " " + String(repeating: " ", count: lead) + line
                        + String(repeating: " ", count: max(0, inner - lead - Style.visibleWidth(line))) + " " + NotRunningPanel.paint(frame, "│", d))
                }
                hits.append(Hit(row: out.count, cols: nil, action: .saveTheme(t)))
                out.append(NotRunningPanel.paint(frame, "│", d) + " " + prefix.painted + sample
                    + String(repeating: " ", count: max(0, inner - prefix.width - sw)) + " " + NotRunningPanel.paint(frame, "│", d))
            }
            out.append(boxed(chipsShown ? [Seg(TerminalFrame.chipsLegend, muted)] : []))
            // 859: the state the samples show, and how to change it.
            out.append(boxed([Seg("state: ", muted), Seg(m.preview.label, strong, bold: true), Seg(" · ", muted),
                              Seg("←/→", strong, bold: true), Seg(" change", muted)]))
            out.append(boxed([Seg("↑↓", strong, bold: true), Seg(" choose", muted), Seg(" • ", muted), Seg("b", strong, bold: true),
                              Seg(" border", muted), Seg(" • ", muted), Seg("enter", strong, bold: true),
                              Seg(" save", muted), Seg(" • ", muted), Seg("esc", strong, bold: true), Seg(" back", muted)]))
            let sp = spans(["↑↓ choose", "b border", "enter save", "esc back"])
            let all = TerminalFrame.Theme.allCases
            hits.append(Hit(row: out.count - 1, cols: sp[1], action: .toggleBorder))
            hits.append(Hit(row: out.count - 1, cols: sp[2], action: all.indices.contains(at) ? .saveTheme(all[at]) : .none))
            hits.append(Hit(row: out.count - 1, cols: sp[3], action: .closeThemes))
            return (out, hits)
        }
        /// 855: one row per copy choice — its number, its label and its text cut to the row (a line break shown as " · ");
        /// a click on a row copies it.
        func copyRows(_ at: Int) -> ([String], [Hit]) {
            var hits: [Hit] = []
            var out = [boxed([Seg("Copy a reference to \(c.name)", muted)])]
            let labelW = (SessionReference.Kind.allCases.map(\.label.count).max() ?? 0) + 2
            for (i, cp) in m.copies.enumerated() {
                let picked = i == at
                let flat = cp.text.replacingOccurrences(of: "\n", with: " · ")
                hits.append(Hit(row: out.count, cols: nil, action: .copyOut(i)))
                out.append(boxed([Seg(picked ? "▸ " : "  ", strong, bold: true), Seg(String(i + 1), strong, bold: true), Seg("  "),
                                  Seg(cp.kind.label.padding(toLength: labelW, withPad: " ", startingAt: 0), picked ? strong : nil, bold: picked),
                                  Seg(flat, muted)]))
            }
            if m.copies.isEmpty { out.append(boxed([Seg("  reading the session…", muted)])) }
            out.append(boxed([]))
            let n = max(1, m.copies.count)
            let first = "1–\(n) copy"
            out.append(boxed([Seg("1–\(n)", strong, bold: true), Seg(" copy", muted), Seg(" • ", muted), Seg("↑↓", strong, bold: true),
                              Seg(" choose", muted), Seg(" • ", muted), Seg("enter", strong, bold: true), Seg(" copy", muted),
                              Seg(" • ", muted), Seg("esc", strong, bold: true), Seg(" back", muted)]))
            let sp = spans([first, "↑↓ choose", "enter copy", "esc back"])
            if m.copies.indices.contains(at) { hits.append(Hit(row: out.count - 1, cols: sp[2], action: .copyOut(at))) }
            hits.append(Hit(row: out.count - 1, cols: sp[3], action: .closeCopies))
            return (out, hits)
        }
        func build(header: Bool, explain: Bool, listMax: Int, borderRows: Bool = true) -> Layout {
            var out: [String] = []
            var hits: [Hit] = []
            func add(_ part: ([String], [Hit])) {
                hits += part.1.map { var h = $0; h.row += out.count; return h }
                out += part.0
            }
            if header { out += NotRunningPanel.header(width: width, version: version, d) }
            out.append(top(brand: !header))
            out.append(stateLine())
            out += behindRows()                                // 942
            out.append(boxed([]))
            if let at = m.chooser {
                add(chooserRows(at, borderRows: borderRows))
            } else if let at = m.copy {
                add(copyRows(at))
            } else if let k = m.confirm {
                add(confirm(k))
            } else {
                add(list(listMax))
                out.append(boxed([]))
                add(actions(explain))
            }
            if let note = m.note, !note.isEmpty {
                for piece in NotRunningPanel.wrapped(note, inner) { out.append(boxed([Seg(piece, muted)])) }
            }
            out.append(bottom())
            return Layout(rows: out, hits: hits.filter { $0.action != .none })
        }

        let canHeader = cols >= headerMinCols && termRows >= headerMinRows
        let canExplain = cols >= explainMinCols && termRows >= explainMinRows
        let listSizes = [max(1, m.sessions.count), 5, 4, 3, 2, 1].filter { $0 <= max(1, m.sessions.count) }
        // 843: the chooser's samples with their border rows when the panel has the rows (then without the wordmark first).
        for b in m.chooser != nil && m.border ? [true, false] : [false] {
            for h in canHeader ? [true, false] : [false] {
                for e in canExplain ? [true, false] : [false] {
                    for l in listSizes {
                        var p = build(header: h, explain: e, listMax: l, borderRows: b)
                        guard p.rows.count <= budget else { continue }
                        // Never shorter than it was drawn (blank rows inside the frame, above its bottom border).
                        while p.rows.count < min(atLeast, budget) { p.rows.insert(boxed([]), at: p.rows.count - 1) }
                        return p
                    }
                }
            }
        }
        return nil
    }

    /// What draws `rows` over the bottom of a `termRows`-high screen — cursor and attributes saved and restored around
    /// it — and the top row it starts at. Only the panel's own rows are written: the program's screen above it stays.
    /// `clearFrom`: rows from there down to the panel's top are cleared too — what a taller panel, or the same panel before
    /// a resize moved the screen's lines up, left above it.
    static func frame(_ rows: [String], termRows: Int, clearFrom: Int? = nil) -> (String, Int) {
        let top = max(1, termRows - rows.count + 1)
        var out = "\u{1B}7\u{1B}[0m"
        if let from = clearFrom, from < top {
            for r in max(1, from)..<top { out += "\u{1B}[\(r);1H\u{1B}[2K" }
        }
        for (i, r) in rows.enumerated() where top + i <= termRows {
            out += "\u{1B}[\(top + i);1H\u{1B}[2K" + r + "\u{1B}[0m"
        }
        return (out + "\u{1B}8", top)
    }

    // MARK: opening (it grows up from the bottom)

    /// The opening's steps: how many of the panel's TOP rows each step shows at the bottom of the screen — a quarter,
    /// half, three quarters, all (a drawer sliding up). Four steps over about 120 ms.
    static func revealSteps(_ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var out: [Int] = []
        for f in [0.25, 0.5, 0.75, 1.0] {
            let k = max(1, Int((Double(count) * f).rounded()))
            if out.last != k { out.append(k) }
        }
        return out
    }
    static let revealInterval: TimeInterval = 0.04

    /// Whether the panel slides up as it opens: with colour (not NO_COLOR, `--color never` or a dumb terminal), motion
    /// not `reduced`, and no countdown running.
    static func reveals(depth: Depth, motion: String, countingDown: Bool) -> Bool {
        depth != .none && motion != "reduced" && !countingDown
    }

    // MARK: keys

    /// 825: what a click at a panel row (0 = its top) and a 0-based column does.
    static func click(_ l: Layout, row: Int, col: Int) -> Action {
        l.hits.first { $0.row == row && ($0.cols?.contains(col) ?? true) }?.action ?? .none
    }

    /// A key at the panel, decoded: the menu's letters (any encoding `MenuKey` reads), the arrows and Enter.
    enum Key: Equatable { case char(Character), up, down, left, right, enter, escape, release, other }

    static func decode(_ bytes: [UInt8]) -> Key {
        switch bytes {
        case [0x1B, 0x5B, 0x41], [0x1B, 0x4F, 0x41]: return .up
        case [0x1B, 0x5B, 0x42], [0x1B, 0x4F, 0x42]: return .down
        case [0x1B, 0x5B, 0x44], [0x1B, 0x4F, 0x44]: return .left
        case [0x1B, 0x5B, 0x43], [0x1B, 0x4F, 0x43]: return .right
        case [0x0D], [0x0A], [0x0D, 0x0A]: return .enter
        default: break
        }
        switch MenuKey.decode(bytes) {
        case .char(let c): return .char(c)
        case .escape: return .escape
        case .release: return .release
        case .other:
            // kitty CSI-u Enter (13u, with or without modifiers)
            if bytes.first == 0x1B, bytes.last == UInt8(ascii: "u"), bytes.count >= 4,
               String(decoding: bytes[2..<(bytes.count - 1)], as: UTF8.self).split(separator: ";").first?.split(separator: ":").first == "13" {
                return .enter
            }
            return .other
        }
    }

    /// What a key does.
    enum Action: Equatable {
        case none, move(Int), switchTo(Int), next, previous, watch, control, ask(Confirm), confirm(Confirm), cancel,
             /// 825: the frame theme chooser — open it, choose a theme (its index), save the chosen one, back without saving.
             themes, chooseTheme(Int), saveTheme(TerminalFrame.Theme), closeThemes,
             /// 843: the chooser's `b` — the border row on or off (saved with the theme).
             toggleBorder,
             /// 859: the chooser's ←/→ — the state its samples show (the preview only).
             previewState(PreviewState),
             /// 855: the copy choices — open them, choose a row, copy one (its index in `copies`), back without copying.
             copies, chooseCopy(Int), copyOut(Int), closeCopies,
             keep(Bool), detach, close,
             /// 865: SIGCONT to the session's program (`session-fg`).
             continueProgram,
             /// 899: leave for the session picker (`doz a`); its Esc comes back.
             picker
    }

    /// The key's action for the panel's state. Unknown keys do nothing (the panel stays). ↑/↓ choose a row (j/k are not
    /// read: k is Keep running); Enter switches to it, 1–9 to that row; at a confirmation only y, n and Esc answer.
    static func action(_ key: Key, _ m: Model) -> Action {
        if let at = m.chooser {
            let all = TerminalFrame.Theme.allCases
            switch key {
            case .up: return at > 0 ? .chooseTheme(at - 1) : .none
            case .down: return at + 1 < all.count ? .chooseTheme(at + 1) : .none
            case .enter: return all.indices.contains(at) ? .saveTheme(all[at]) : .none
            case .escape: return .closeThemes
            case .char("b"), .char("B"): return .toggleBorder
            case .left: return .previewState(m.preview.step(-1))
            case .right: return .previewState(m.preview.step(1))
            default: return .none
            }
        }
        if let at = m.copy {
            switch key {
            case .up: return at > 0 ? .chooseCopy(at - 1) : .none
            case .down: return at + 1 < m.copies.count ? .chooseCopy(at + 1) : .none
            case .enter: return m.copies.indices.contains(at) ? .copyOut(at) : .none
            case .escape: return .closeCopies
            case .char(let c) where ("1"..."9").contains(c):
                let i = (c.wholeNumberValue ?? 0) - 1
                return m.copies.indices.contains(i) ? .copyOut(i) : .none
            default: return .none
            }
        }
        if let k = m.confirm {
            switch key {
            case .char("y"), .char("Y"): return .confirm(k)
            case .char("n"), .char("N"), .escape: return .cancel
            default: return .none
            }
        }
        switch key {
        case .up: return m.chosen > 0 ? .move(m.chosen - 1) : .none
        case .down: return m.chosen + 1 < m.sessions.count ? .move(m.chosen + 1) : .none
        case .enter: return m.sessions.indices.contains(m.chosen) ? .switchTo(m.chosen) : .none
        case .escape: return .close
        case .char(let c):
            switch c {
            case "1"..."9":
                let i = (c.wholeNumberValue ?? 0) - 1
                return m.sessions.indices.contains(i) ? .switchTo(i) : .none
            case "n": return .next
            case "p": return .previous
            case "w": return m.watching ? .none : .watch
            case "c": return m.watching ? .control : .none
            case "r": return .ask(.restart)
            case "e": return .ask(.end)
            case "q": return .ask(.quit)
            case "Q": return .confirm(.quit)          // 859: q with its question answered yes — wherever q is offered
            case "k": return m.canKeep ? .keep(!m.current.kept) : .none
            case "z": return m.watching ? .none : .continueProgram          // 865
            case "t": return .themes
            case "y": return .copies
            case "a": return m.canPick ? .picker : .none
            case "d", "D": return .detach
            default: return .none
            }
        default:
            return .none
        }
    }
}

// MARK: 859 — the theme chooser's preview states

extension MenuPanel {
    /// What the chooser's samples show (←/→ cycle it): the live state, then each look the bar has. Still samples: the
    /// waiting word lit. Each keeps the session's own name, place and folder.
    enum PreviewState: CaseIterable, Equatable, Sendable {
        case now, working, waiting, yourTurn, error, idle, others

        var label: String {
            switch self {
            case .now: return "now"
            case .working: return "working"
            case .waiting: return "waiting on you"
            case .yourTurn: return "your turn"
            case .error: return "stopped with an error"
            case .idle: return "idle"
            case .others: return "+2 waiting"
            }
        }

        /// The next (`by` 1) or previous (−1) state, wrapping.
        func step(_ by: Int) -> PreviewState {
            let all = Self.allCases
            let i = all.firstIndex(of: self) ?? 0
            return all[((i + by) % all.count + all.count) % all.count]
        }

        /// The live words in this state (lit: a sample is still).
        func words(_ live: FrameWords) -> FrameWords {
            var w = live
            w.lit = true
            w.spinner = w.spinner.map { _ in Spinner.frames[0] }       // still: the first frame
            switch self {
            case .now: break
            case .working: w.attention = .working; w.others = 0
            case .idle: w.attention = nil; w.others = 0
            case .waiting: w.attention = .waiting; w.others = 0
            case .yourTurn: w.attention = .yourTurn; w.others = 0
            case .error: w.attention = .error; w.others = 0
            case .others: w.attention = nil; w.others = 2
            }
            return w
        }
    }
}
